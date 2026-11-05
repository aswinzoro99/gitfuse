import AppKit
import GitFuseCore
import SwiftUI

/// History (Phase 5b): the commits of the repository selected in the sidebar (the root for "All repos"), with a
/// branch graph, and the selected commit's message, submodule pointer moves and diffs. Read-only.
struct HistoryWorkspace: View {
    let session: ProjectSession
    @State private var commits: [HistoryCommit] = []
    @State private var rows: [GraphRow] = []
    @State private var allBranches = false
    @State private var filter = ""
    @State private var selection: HistoryCommit.ID?
    @State private var isLoading = false
    @State private var hasMore = false
    @State private var error: String?
    @SceneStorage("historyListWidth") private var listWidth = 460.0

    private var repository: String {
        if case .repository(let path) = session.selection, session.graph?[path]?.isInitialized == true { return path }
        return ""
    }

    /// Reload when the repository, the scope, HEAD or the remote refs (a fetch) change.
    private var reloadKey: String {
        let status = session.status?.statuses[repository]
        let fetched = session.status?.lastFetched[repository]?.timeIntervalSince1970 ?? 0
        return "\(repository)|\(allBranches)|\(status?.headCommit ?? "")|\(status?.branch ?? "")|\(fetched)"
    }

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                list
                    .frame(width: min(max(listWidth, 320), max(320, geometry.size.width - 360)))
                Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 1)
                    .padding(.horizontal, 3)
                    .contentShape(Rectangle())
                    .pointerStyle(.frameResize(position: .trailing))
                    .gesture(DragGesture(minimumDistance: 1).onChanged { listWidth = max(320, listWidth + $0.translation.width) })
                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: reloadKey) { await load(reset: true) }
    }

    // MARK: List

    private var filtered: [(offset: Int, element: HistoryCommit)] {
        let query = filter.trimmingCharacters(in: .whitespaces).lowercased()
        let all = Array(commits.enumerated())
        guard !query.isEmpty else { return all }
        return all.filter {
            $0.element.subject.lowercased().contains(query) || $0.element.author.lowercased().contains(query)
                || $0.element.hash.hasPrefix(query)
        }
    }

    private var list: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Text("History").font(.headline)
                    Text(repository.isEmpty ? session.name : repository)
                        .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Toggle("All branches", isOn: $allBranches)
                        .toggleStyle(.checkbox)
                        .controlSize(.small)
                        .help("Show every local and remote branch and tag, not just the current branch")
                }
                SearchField(text: $filter, prompt: "Filter by message, author or hash").controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            Divider()
            if let error {
                Text(error).foregroundStyle(.red).padding().frame(maxHeight: .infinity)
            } else if commits.isEmpty {
                Group {
                    if isLoading { ProgressView() } else { Text("No commits yet").foregroundStyle(.secondary) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: $selection) {
                    ForEach(filtered, id: \.element.id) { index, commit in
                        HistoryRow(commit: commit, row: filter.isEmpty ? rows[index] : nil,
                                   previous: filter.isEmpty && index > 0 ? rows[index - 1] : nil)
                            .tag(commit.id)
                            .contextMenu {
                                Button("Copy Hash") { Pasteboard.copy(commit.hash) }
                                Button("Copy Subject") { Pasteboard.copy(commit.subject) }
                            }
                    }
                    if hasMore {
                        Button(isLoading ? "Loading…" : "Load \(HistoryLoader.pageSize) more") { Task { await load(reset: false) } }
                            .buttonStyle(.link)
                            .disabled(isLoading)
                            .frame(maxWidth: .infinity)
                            .onAppear { Task { await load(reset: false) } }
                    }
                }
                .listStyle(.inset)
                .environment(\.defaultMinListRowHeight, 40)
            }
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }

    @ViewBuilder
    private var detail: some View {
        if let id = selection, let commit = commits.first(where: { $0.id == id }) {
            CommitDetailView(session: session, repository: repository, commit: commit)
                .id(commit.id)
        } else {
            ContentUnavailableView("Select a commit", systemImage: "clock.arrow.circlepath",
                                   description: Text("Its message, the submodule pointers it moved and its changes appear here."))
        }
    }

    private func load(reset: Bool) async {
        guard let runner = session.appModelRunner, !isLoading || reset else { return }
        isLoading = true
        defer { isLoading = false }
        let skip = reset ? 0 : commits.count
        let result = await HistoryLoader.load(
            repository: repository, root: session.root, runner: runner, allBranches: allBranches, skip: skip,
            action: ActionContext(.background("Load history of \(repository.isEmpty ? session.name : repository)"), recorder: session.log)
        )
        guard !Task.isCancelled else { return }
        switch result {
        case .success(let page):
            commits = reset ? page : commits + page
            rows = HistoryGraph.layout(commits)
            hasMore = page.count == HistoryLoader.pageSize
            error = nil
            if reset, let selected = selection, !commits.contains(where: { $0.id == selected }) { selection = nil }
            #if DEBUG
            // GITFUSE_DEBUG_HISTORY_SELECT=<n>: selects the n-th commit once loaded.
            if reset, selection == nil, let index = ProcessInfo.processInfo.environment["GITFUSE_DEBUG_HISTORY_SELECT"].flatMap(Int.init),
               index < commits.count {
                selection = commits[index].id
            }
            #endif
        case .failure(let failure):
            error = failure.message
        }
    }
}

// MARK: - Row

private struct HistoryRow: View {
    let commit: HistoryCommit
    let row: GraphRow?
    let previous: GraphRow?

    var body: some View {
        HStack(spacing: 8) {
            if let row {
                GraphCell(row: row, previous: previous)
                    .frame(width: CGFloat(max(row.width, 1)) * GraphCell.laneWidth + 6)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    ForEach(commit.refs, id: \.self) { ref in RefChip(ref: ref) }
                    Text(commit.subject).lineLimit(1)
                }
                HStack(spacing: 6) {
                    Text(commit.author)
                    Text(commit.date.formatted(.relative(presentation: .named)))
                    Spacer()
                    Text(commit.shortHash).font(.caption.monospaced())
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 1)
    }
}

struct RefChip: View {
    let ref: HistoryRef

    var body: some View {
        Text(ref.name)
            .font(.caption2.weight(.semibold))
            .lineLimit(1)
            .foregroundStyle(tint)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(tint.opacity(0.15)))
            .help(help)
    }

    private var tint: Color {
        switch ref.kind {
        case .head: .accentColor
        case .branch: .green
        case .remote: .purple
        case .tag: .orange
        }
    }

    private var help: String {
        switch ref.kind {
        case .head: "Current branch"
        case .branch: "Local branch"
        case .remote: "Remote-tracking branch"
        case .tag: "Tag"
        }
    }
}

/// Draws one row of the branch graph: lanes passing through, merging in, and the commit's dot.
private struct GraphCell: View {
    static let laneWidth: CGFloat = 14
    static let palette: [Color] = [.blue, .green, .orange, .purple, .pink, .teal, .red, .indigo]
    let row: GraphRow
    let previous: GraphRow?

    var body: some View {
        Canvas { context, size in
            let mid = size.height / 2
            func x(_ lane: Int) -> CGFloat { CGFloat(lane) * Self.laneWidth + Self.laneWidth / 2 + 3 }
            func color(_ lane: Int) -> Color { Self.palette[lane % Self.palette.count] }
            func stroke(_ path: Path, _ lane: Int) { context.stroke(path, with: .color(color(lane)), lineWidth: 1.6) }
            for lane in row.through {
                stroke(Path { $0.move(to: CGPoint(x: x(lane), y: 0)); $0.addLine(to: CGPoint(x: x(lane), y: size.height)) }, lane)
            }
            let hadLane = previous.map { $0.out.contains(row.lane) || $0.through.contains(row.lane) } ?? false
            if hadLane {
                stroke(Path { $0.move(to: CGPoint(x: x(row.lane), y: 0)); $0.addLine(to: CGPoint(x: x(row.lane), y: mid)) }, row.lane)
            }
            for lane in row.into {
                stroke(Path {
                    $0.move(to: CGPoint(x: x(lane), y: 0))
                    $0.addCurve(to: CGPoint(x: x(row.lane), y: mid), control1: CGPoint(x: x(lane), y: mid * 0.6),
                                control2: CGPoint(x: x(row.lane), y: mid * 0.5))
                }, lane)
            }
            for lane in row.out {
                stroke(Path {
                    $0.move(to: CGPoint(x: x(row.lane), y: mid))
                    $0.addCurve(to: CGPoint(x: x(lane), y: size.height), control1: CGPoint(x: x(row.lane), y: mid + mid * 0.5),
                                control2: CGPoint(x: x(lane), y: mid + mid * 0.4))
                }, lane)
            }
            let dot = CGRect(x: x(row.lane) - 4, y: mid - 4, width: 8, height: 8)
            context.fill(Path(ellipseIn: dot), with: .color(color(row.lane)))
            context.stroke(Path(ellipseIn: dot.insetBy(dx: -1, dy: -1)), with: .color(Color(nsColor: .controlBackgroundColor)), lineWidth: 1)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Detail

private struct CommitDetailView: View {
    let session: ProjectSession
    let repository: String
    let commit: HistoryCommit
    @State private var details: CommitDetails?
    @State private var error: String?
    @State private var selectedFile: Int?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let details {
                HStack(spacing: 0) {
                    fileList(details)
                        .frame(width: 260)
                    Divider()
                    fileDiff(details)
                }
            } else if let error {
                Text(error).foregroundStyle(.red).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .task {
            guard let runner = session.appModelRunner else { return }
            let result = await HistoryLoader.details(of: commit, repository: repository, root: session.root, runner: runner,
                                                     action: ActionContext(.background("Show commit \(commit.shortHash)"), recorder: session.log))
            switch result {
            case .success(let loaded):
                details = loaded
                selectedFile = loaded.files.isEmpty ? nil : 0
            case .failure(let failure):
                error = failure.message
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(commit.subject).font(.title3.weight(.semibold)).textSelection(.enabled).lineLimit(2)
                Spacer()
                Button {
                    Pasteboard.copy(commit.hash)
                } label: {
                    Label(commit.shortHash, systemImage: "doc.on.doc").font(.callout.monospaced())
                }
                .buttonStyle(.borderless)
                .help("Copy the full hash")
            }
            HStack(spacing: 6) {
                Text("\(commit.author) <\(commit.email)>")
                Text("·")
                Text(commit.date.formatted(date: .abbreviated, time: .shortened))
                if commit.isMerge { Text("· merge of \(commit.parents.count) parents") }
                ForEach(commit.refs, id: \.self) { RefChip(ref: $0) }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            if let body = details?.message.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).dropFirst().first?
                .trimmingCharacters(in: .whitespacesAndNewlines), !body.isEmpty {
                Text(body).font(.callout).textSelection(.enabled).lineLimit(6).padding(.top, 2)
            }
            if let bumps = details?.pointerBumps, !bumps.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(bumps) { bump in pointerBump(bump) }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.blue.opacity(0.08)))
            }
        }
        .padding(14)
    }

    private func pointerBump(_ bump: PointerBump) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: "point.topleft.down.to.point.bottomright.curvepath").foregroundStyle(.blue)
                Text(bump.path).fontWeight(.semibold)
                if !bump.added.isEmpty { Text("+\(bump.added.count) commit\(bump.added.count == 1 ? "" : "s")").foregroundStyle(.green) }
                if !bump.removed.isEmpty {
                    Text("−\(bump.removed.count) commit\(bump.removed.count == 1 ? "" : "s") (moved backwards)").foregroundStyle(.red)
                }
                if bump.added.isEmpty, bump.removed.isEmpty {
                    Text("\(bump.from.map { String($0.prefix(7)) } ?? "new") → \(bump.to.map { String($0.prefix(7)) } ?? "removed")")
                        .font(.callout.monospaced()).foregroundStyle(.secondary)
                }
            }
            ForEach(bump.added.prefix(5)) { commit in
                Text("· \(commit.subject)").font(.caption).foregroundStyle(.secondary).padding(.leading, 22)
            }
        }
        .font(.callout)
    }

    private func fileList(_ details: CommitDetails) -> some View {
        List(selection: $selectedFile) {
            if details.isTooLarge {
                Text("This commit is too large to show.").foregroundStyle(.secondary)
            }
            ForEach(Array(details.files.enumerated()), id: \.offset) { index, file in
                HStack(spacing: 6) {
                    StatusBadge(kind: file.isNewFile ? .added : file.isDeletedFile ? .deleted : file.isRename ? .renamed : .modified)
                    Text((file.newPath ?? file.oldPath ?? "").split(separator: "/").last.map(String.init) ?? "")
                        .lineLimit(1)
                        .help(file.newPath ?? file.oldPath ?? "")
                    Spacer()
                    if file.isBinary {
                        Text("binary").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("+\(file.additions)").font(.caption.monospacedDigit()).foregroundStyle(.green)
                        Text("−\(file.deletions)").font(.caption.monospacedDigit()).foregroundStyle(.red)
                    }
                }
                .tag(index)
            }
        }
        .listStyle(.inset)
    }

    @ViewBuilder
    private func fileDiff(_ details: CommitDetails) -> some View {
        if let index = selectedFile, index < details.files.count {
            let file = details.files[index]
            DiffTableView(rows: Self.rows(file), documentID: "\(commit.hash)/\(index)") { _, _ in }
        } else {
            Text(details.files.isEmpty ? "No file changes (only submodule pointers)." : "Select a file")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    static func rows(_ diff: FileDiff) -> [DiffTableRow] {
        var rows: [DiffTableRow] = []
        if diff.isBinary { rows.append(.message("Binary file: there's no text diff to show.")) }
        if diff.isRename, let old = diff.oldPath { rows.append(.message("Renamed from \(old).")) }
        for hunk in diff.hunks {
            rows.append(.section("Hunk \(hunk.index + 1) of \(diff.hunks.count)   \(hunk.header)\(hunk.context.isEmpty ? "" : "  \(hunk.context)")"))
            rows.append(contentsOf: hunk.lines.map(DiffTableRow.line))
        }
        if rows.isEmpty { rows.append(.message("No content changes.")) }
        return rows
    }
}
