import AppKit
import GitFuseCore
import SwiftUI

/// The right-hand pane: the diff of the selected file, the selected pointer's commits, a summary for several
/// selected rows, or (nothing selected) the project overview / repository details.
struct ChangeDetailView: View {
    let session: ProjectSession
    let selection: Set<ChangeID>

    var body: some View {
        let rows = selectedRows
        if rows.count == 1, let row = rows.first {
            switch row.kind {
            case .file(let change):
                if change.isConflicted {
                    ConflictEditorView(session: session, repository: row.id.repository, change: change)
                        .id(row.id)
                } else {
                    FileDiffView(session: session, row: row, change: change)
                        .id(row.id)
                }
            case .pointer(let submodule, let report):
                PointerChangeView(session: session, row: row, submodule: submodule, report: report)
            }
        } else if rows.count > 1 {
            MultipleSelectionView(session: session, rows: rows)
        } else {
            ProjectDetail(session: session)
        }
    }

    private var selectedRows: [ChangeRow] {
        guard let snapshot = session.status, !selection.isEmpty else { return [] }
        return ChangeSections.build(snapshot, rootName: session.name, selection: nil, filter: "")
            .flatMap(\.rows).filter { selection.contains($0.id) }
    }
}

// MARK: - One file

/// What identifies a loaded diff: the file, its staging state and the repository's status revision (so the diff
/// reloads after any change to the repository).
private struct DiffKey: Hashable {
    var id: ChangeID
    var staging: FileChange.Staging
    var kind: FileChange.Kind
    var revision: Int
}

private struct LoadedDiff {
    var key: DiffKey
    var staged: DiffLoader.Outcome?
    var unstaged: DiffLoader.Outcome?
}

private struct FileDiffView: View {
    let session: ProjectSession
    let row: ChangeRow
    let change: FileChange
    @State private var loaded: LoadedDiff?
    @State private var error: GitCommandError?
    /// Selected diff rows (unified view), for staging just those lines.
    @State private var selectedRows = IndexSet()
    @AppStorage("diffSideBySide") private var sideBySide = false

    /// Which hunk and line each diff row is, so selected rows can become a patch.
    private struct LineLocation {
        var side: DiffLoader.Side
        var hunk: Int
        var line: Int
        var isChange: Bool
    }

    var body: some View {
        let key = DiffKey(id: row.id, staging: change.staging, kind: change.kind,
                          revision: session.status?.revisions[row.id.repository] ?? 0)
        VStack(spacing: 0) {
            header
            Divider()
            content(key: key)
        }
        .task(id: key) { await load(key) }
    }

    /// File name in full on the first line, where it lives on the second; actions on the right.
    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            StatusBadge(kind: change.kind)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(change.fileName)
                        .fontWeight(.semibold)
                        .lineLimit(1)
                        .textSelection(.enabled)
                    if let counts = totals {
                        HStack(spacing: 4) {
                            Text("+\(counts.additions)").foregroundStyle(.green)
                            Text("−\(counts.deletions)").foregroundStyle(.red)
                        }
                        .font(.callout.monospacedDigit())
                        .fixedSize()
                    }
                }
                Text(location)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .help(location)
            }
            .layoutPriority(1)
            Spacer(minLength: 8)
            if let selection = lineSelection {
                Button(selection.side == .staged ? "Unstage Selected Lines" : "Stage Selected Lines") { stageSelectedLines(selection) }
                    .help("Only the selected + and − lines go \(selection.side == .staged ? "out of" : "into") the next commit (git apply --cached --recount)")
            }
            Toggle(isOn: $sideBySide) {
                Image(systemName: "rectangle.split.2x1")
            }
            .toggleStyle(.button)
            .help(sideBySide ? "Show as one column (select lines to stage them)" : "Show side by side: old on the left, new on the right")
            .accessibilityLabel("Side by side")
            Button(row.checkState == .checked ? "Unstage File" : "Stage File") {
                session.setStaged([row], staged: row.checkState != .checked)
            }
            .disabled(!row.canToggle)
            .help(row.checkState == .checked ? "Take it out of the next commit" : "Put the whole file in the next commit")
            Button {
                if let (plan, items) = session.discardPlan(for: [row]) {
                    session.discardRequest = DiscardRequest(plan: plan, items: items)
                }
            } label: {
                Image(systemName: "arrow.uturn.backward")
            }
            .help("Discard changes to this file (a copy goes to the Trash first)")
            .accessibilityLabel("Discard changes")
            Button {
                let folder = session.graph?.url(for: row.id.repository) ?? session.root
                NSWorkspace.shared.activateFileViewerSelecting([folder.appending(path: change.path)])
            } label: {
                Image(systemName: "folder")
            }
            .help("Show in Finder")
            .accessibilityLabel("Show in Finder")
        }
        .controlSize(.small)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    /// "libs/core › src/auth/", "renamed from old.kt", or the project name for root files.
    private var location: String {
        let repository = row.id.repository.isEmpty ? session.name : row.id.repository
        let place = change.directory.isEmpty ? repository : "\(repository) › \(change.directory)"
        return change.originalPath.map { "\(place) · renamed from \($0)" } ?? place
    }

    private var totals: (additions: Int, deletions: Int)? {
        guard let loaded else { return nil }
        let diffs = [loaded.staged, loaded.unstaged].compactMap { outcome -> FileDiff? in
            if case .diff(let diff)? = outcome { diff } else { nil }
        }
        guard !diffs.isEmpty else { return nil }
        return (diffs.map(\.additions).reduce(0, +), diffs.map(\.deletions).reduce(0, +))
    }

    @ViewBuilder
    private func content(key: DiffKey) -> some View {
        if change.isConflicted {
            message("This file has merge conflicts.", symbol: "exclamationmark.triangle", tint: .red)
        } else if let error {
            message("git couldn't show this diff.\n\ngit said: \(error.message)", symbol: "xmark.octagon", tint: .red)
        } else if let loaded {
            DiffTableView(rows: rows(loaded), documentID: "\(row.id.repository)/\(row.id.path)", fileName: change.fileName,
                          sideBySide: sideBySide, onSelectLines: { selectedRows = $0 }) { side, index in
                toggleHunk(side: side, index: index, loaded: loaded)
            }
        } else {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func message(_ text: String, symbol: String, tint: Color) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.title2).foregroundStyle(tint)
            Text(text).multilineTextAlignment(.center).foregroundStyle(.secondary).textSelection(.enabled)
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func load(_ key: DiffKey) async {
        guard !change.isConflicted, let runner = session.appModelRunner else { return }
        let loader = DiffLoader(runner: runner, root: session.root)
        let context = ActionContext(.background("Show diff of \(change.fileName)"), recorder: session.log)
        var result = LoadedDiff(key: key)
        do {
            if change.hasStagedChanges {
                result.staged = try await loader.load(change, in: row.id.repository, side: .staged, action: context).get()
            }
            if change.hasUnstagedChanges {
                result.unstaged = try await loader.load(change, in: row.id.repository, side: .unstaged, action: context).get()
            }
            guard !Task.isCancelled else { return }
            loaded = result
            error = nil
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error
        }
    }

    private func rows(_ loaded: LoadedDiff) -> [DiffTableRow] {
        let sides: [(DiffLoader.Side, DiffLoader.Outcome?)] = [(.staged, loaded.staged), (.unstaged, loaded.unstaged)]
        let present = sides.filter { side in
            if case .diff? = side.1 { return true }
            if case .tooLarge? = side.1 { return true }
            return false
        }
        var rows: [DiffTableRow] = []
        for (side, outcome) in present {
            if present.count > 1 {
                rows.append(.section(side == .staged ? "Staged: in the next commit" : "Not staged"))
            }
            switch outcome {
            case .tooLarge(let bytes)?:
                rows.append(.message("This diff is too large to show (\(Format.bytes(bytes))). Open the file in your editor to see it."))
            case .diff(let diff)?:
                if diff.isBinary { rows.append(.message("Binary file: there's no text diff to show.")) }
                if diff.modeChanged, let old = diff.oldMode, let new = diff.newMode {
                    rows.append(.message("File mode changed from \(old) to \(new)\(new == "100755" ? " (now executable)" : "")."))
                }
                if diff.isRename, diff.hunks.isEmpty, let old = diff.oldPath {
                    rows.append(.message("Renamed from \(old), with no changes to its content."))
                }
                for hunk in diff.hunks {
                    let title = "Hunk \(hunk.index + 1) of \(diff.hunks.count)   \(hunk.header)\(hunk.context.isEmpty ? "" : "  \(hunk.context)")"
                    rows.append(.hunk(side: side, index: hunk.index, title: title, checked: side == .staged, enabled: true))
                    rows.append(contentsOf: hunk.lines.map(DiffTableRow.line))
                }
            default:
                break
            }
        }
        if rows.isEmpty { rows.append(.message("No changes to show.")) }
        return rows
    }

    /// Every row's place in the diff (nil for headers and messages), in the same order `rows(_:)` builds them.
    private func locations(_ loaded: LoadedDiff) -> [LineLocation?] {
        let sides: [(DiffLoader.Side, DiffLoader.Outcome?)] = [(.staged, loaded.staged), (.unstaged, loaded.unstaged)]
        let present = sides.filter { side in
            if case .diff? = side.1 { return true }
            if case .tooLarge? = side.1 { return true }
            return false
        }
        var result: [LineLocation?] = []
        for (side, outcome) in present {
            if present.count > 1 { result.append(nil) }
            switch outcome {
            case .tooLarge?: result.append(nil)
            case .diff(let diff)?:
                if diff.isBinary { result.append(nil) }
                if diff.modeChanged, diff.oldMode != nil, diff.newMode != nil { result.append(nil) }
                if diff.isRename, diff.hunks.isEmpty, diff.oldPath != nil { result.append(nil) }
                for hunk in diff.hunks {
                    result.append(nil)
                    result += hunk.lines.indices.map { LineLocation(side: side, hunk: hunk.index, line: $0,
                                                                    isChange: hunk.lines[$0].kind == .added || hunk.lines[$0].kind == .removed) }
                }
            default: break
            }
        }
        return result
    }

    /// The selected changed lines, when they're all on one side (staged or not) and side by side is off.
    private var lineSelection: (side: DiffLoader.Side, lines: [Int: Set<Int>])? {
        guard !sideBySide, let loaded, !selectedRows.isEmpty else { return nil }
        let all = locations(loaded)
        let picked = selectedRows.compactMap { $0 < all.count ? all[$0] : nil }.filter(\.isChange)
        guard let side = picked.first?.side, picked.allSatisfy({ $0.side == side }) else { return nil }
        var lines: [Int: Set<Int>] = [:]
        for location in picked { lines[location.hunk, default: []].insert(location.line) }
        return (side, lines)
    }

    private func stageSelectedLines(_ selection: (side: DiffLoader.Side, lines: [Int: Set<Int>])) {
        let outcome = selection.side == .staged ? loaded?.staged : loaded?.unstaged
        guard case .diff(let diff)? = outcome else { return }
        // One patch per hunk, applied in order (the last hunk first, so earlier line numbers stay valid).
        let patches = selection.lines.keys.sorted(by: >).compactMap { index -> Data? in
            guard index < diff.hunks.count else { return nil }
            return diff.patch(for: diff.hunks[index], selecting: selection.lines[index] ?? [], reverse: selection.side == .staged)
        }
        guard !patches.isEmpty else { return }
        selectedRows = []
        session.applyLines(patches, file: change, in: row.id.repository, stage: selection.side == .unstaged)
    }

    private func toggleHunk(side: DiffLoader.Side, index: Int, loaded: LoadedDiff) {
        let outcome = side == .staged ? loaded.staged : loaded.unstaged
        guard case .diff(let diff)? = outcome, index < diff.hunks.count else { return }
        session.apply(diff.hunks[index], of: diff, file: change, in: row.id.repository, stage: side == .unstaged)
    }
}

// MARK: - A pointer

private struct PointerChangeView: View {
    let session: ProjectSession
    let row: ChangeRow
    let submodule: String
    let report: PointerReport

    var body: some View {
        let parentName = row.id.repository.isEmpty ? session.name : row.id.repository
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(row.id.path) · submodule")
                            .font(.title3.weight(.semibold))
                        Text("in \(parentName): which commit of \(submodule) the parent records")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(row.checkState == .checked ? "Unstage Submodule" : "Stage Submodule") {
                        session.setStaged([row], staged: row.checkState != .checked)
                    }
                    .disabled(!row.canToggle)
                    Button("Open \(row.id.path)") { session.selection = .repository(submodule) }
                }
                PointerHealthLabel(health: report.health).font(.headline)
                if let explanation = session.status?.explanation(for: submodule, rootName: session.name) {
                    ForEach(Array(explanation.sentences.enumerated()), id: \.offset) { _, sentence in
                        Text(sentence).fixedSize(horizontal: false, vertical: true)
                    }
                }
                stagingLine(parentName: parentName)
                if !report.aheadCommits.isEmpty {
                    commitList(report.commitsAhead == 1 ? "Recording it adds 1 commit" : "Recording it adds \(report.commitsAhead) commits",
                               report.aheadCommits, total: report.commitsAhead, tint: .green)
                }
                if !report.behindCommits.isEmpty {
                    commitList(report.commitsBehind == 1 ? "Recording it would drop 1 commit"
                               : "Recording it would drop \(report.commitsBehind) commits",
                               report.behindCommits, total: report.commitsBehind, tint: .red)
                }
            }
            .padding(22)
            .frame(maxWidth: 680, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    private func stagingLine(parentName: String) -> some View {
        let short = { (commit: String?) in commit.map { String($0.prefix(7)) } ?? "–" }
        return Text(row.checkState == .checked
                    ? "Staged: the next commit of \(parentName) records \(short(report.checkedOut)) (now \(short(report.recorded)))."
                    : "Recorded: \(short(report.recorded)) · checked out: \(short(report.checkedOut)).")
            .font(.callout.monospaced())
            .foregroundStyle(.secondary)
            .textSelection(.enabled)
    }

    private func commitList(_ title: String, _ commits: [CommitSummary], total: Int, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(commits) { commit in
                    HStack(spacing: 10) {
                        Text(commit.shortHash).font(.callout.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                        Text(commit.subject).lineLimit(1)
                        Spacer(minLength: 8)
                        Text("\(commit.author) · \(commit.date.formatted(.relative(presentation: .named)))")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .padding(.vertical, 6)
                    .padding(.horizontal, 10)
                    Divider()
                }
                if total > commits.count {
                    Text("and \(total - commits.count) more").font(.subheadline).foregroundStyle(.secondary).padding(10)
                }
            }
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.035)))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.separator))
        }
    }
}

// MARK: - Several rows

private struct MultipleSelectionView: View {
    let session: ProjectSession
    let rows: [ChangeRow]

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "doc.on.doc").font(.largeTitle).foregroundStyle(.secondary)
            Text("\(rows.count) changes selected").font(.title3.weight(.semibold))
            Text(Set(rows.map(\.id.repository)).count > 1 ? "in \(Set(rows.map(\.id.repository)).count) repositories" : "")
                .foregroundStyle(.secondary)
            HStack {
                Button("Stage All") { session.setStaged(rows, staged: true) }
                Button("Unstage All") { session.setStaged(rows, staged: false) }
                Button("Discard…") {
                    if let (plan, items) = session.discardPlan(for: rows) {
                        session.discardRequest = DiscardRequest(plan: plan, items: items)
                    }
                }
                .disabled(!rows.contains { $0.file != nil })
            }
            Text("Tip: Space checks or unchecks the selected rows.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
    }
}

// MARK: - Discard confirmation

/// Shows exactly what discarding will do, and runs it only after the owner confirms.
struct DiscardSheet: View {
    let session: ProjectSession
    let request: DiscardRequest
    let dismiss: () -> Void
    @State private var isRunning = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "arrow.uturn.backward.circle.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 4) {
                    Text(request.items.count == 1
                         ? "Discard changes to \(request.items[0].change.fileName)?"
                         : "Discard changes to \(request.items.count) files?")
                        .font(.headline)
                    Text("A copy of each file goes to the Trash first, so you can get it back.")
                        .foregroundStyle(.secondary)
                    if let note = request.note {
                        Text(note)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                ForEach(request.items.prefix(8), id: \.self) { item in
                    HStack(spacing: 6) {
                        StatusBadge(kind: item.change.kind)
                        Text((item.repository.isEmpty ? "" : item.repository + " › ") + item.change.path)
                            .font(.callout)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                if request.items.count > 8 {
                    Text("and \(request.items.count - 8) more").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("These commands will run:").font(.subheadline.weight(.semibold))
                // Every path is shown: a long list scrolls instead of being cut off.
                if request.plan.steps.reduce(0, { $0 + $1.gitArguments.joined().count }) > 600 {
                    ScrollView { commands }
                        .frame(height: 200)
                } else {
                    commands
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))
            HStack {
                if isRunning {
                    ProgressView().controlSize(.small)
                    Text("Copying to the Trash and discarding…").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel", role: .cancel, action: dismiss)
                    .keyboardShortcut(.cancelAction)
                Button("Discard", role: .destructive) {
                    isRunning = true
                    Task {
                        _ = await session.discard(request.plan, items: request.items)
                        dismiss()
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(isRunning)
            }
        }
        .padding(20)
        .frame(width: 520)
    }

    private var commands: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(request.plan.steps) { step in
                VStack(alignment: .leading, spacing: 2) {
                    Text(step.explanation).font(.callout)
                    Text("$ " + step.commandLine)
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
