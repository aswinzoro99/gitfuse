import AppKit
import GitFuseCore
import SwiftUI

/// History's branch and filters. The branch (`.ref`) and paths belong to `repository`; History for another repository
/// ignores them.
struct HistoryFilter: Equatable {
    enum Since: String, CaseIterable, Identifiable {
        case any, day, week, month, year

        var id: Self { self }

        var title: String {
            switch self {
            case .any: "Any time"
            case .day: "Last 24 hours"
            case .week: "Last 7 days"
            case .month: "Last 30 days"
            case .year: "Last 12 months"
            }
        }

        var date: Date? {
            let day: TimeInterval = 24 * 60 * 60
            switch self {
            case .any: return nil
            case .day: return .now - day
            case .week: return .now - 7 * day
            case .month: return .now - 30 * day
            case .year: return .now - 365 * day
            }
        }
    }

    var repository: String?
    var revisions: HistoryQuery.Revisions = .head
    var author: String?
    var since = Since.any
    var paths: [String] = []

    var hasFilters: Bool { author != nil || since != .any || !paths.isEmpty }
}

/// History: the commits of the repository selected in the sidebar (the root for "All repos"), with a branch graph,
/// the branches and tags at the left, filters (git does the filtering, so it finds commits that aren't loaded yet),
/// and the selected commit's message, submodule pointer moves and diffs. Right-click a commit for what you can do
/// with it (cherry-pick, revert, reset, new branch or tag…); each action opens a plan card first.
struct HistoryWorkspace: View {
    @Bindable var session: ProjectSession
    @State private var commits: [HistoryCommit] = []
    /// "All repos" in a project with submodules: every repository's commits in one timeline, newest first.
    @State private var combined: [HistoryEntry] = []
    @State private var combinedMarks: [String: HistoryMarks] = [:]
    @State private var combinedDepth = 40
    @State private var rows: [GraphRow] = []
    @State private var search = ""
    /// `search` once the owner paused typing.
    @State private var searchText = ""
    @State private var selection: HistoryCommit.ID?
    @State private var isLoading = false
    @State private var hasMore = false
    @State private var error: String?
    @State private var marks = HistoryMarks()
    @State private var branches: [BranchInfo] = []
    @State private var tags: [TagInfo] = []
    @State private var userName: String?
    @State private var tagsExpanded = false
    @SceneStorage("historyListWidth") private var listWidth = 460.0
    @SceneStorage("historyShowsBranches") private var showsBranches = true

    /// The sidebar's "All repos" in a project with submodules: one timeline across every repository.
    private var isCombined: Bool {
        if case .all? = session.selection, !(session.graph?.submodules.isEmpty ?? true) { return true }
        return false
    }

    private var repository: String {
        if case .repository(let path) = session.selection, session.graph?[path]?.isInitialized == true { return path }
        return ""
    }

    /// The owner's filter, without the branch and paths when they belong to another repository.
    private var filter: HistoryFilter {
        var filter = session.historyFilter
        if filter.repository != repository {
            if case .ref = filter.revisions { filter.revisions = .head }
            filter.paths = []
        }
        return filter
    }

    private var query: HistoryQuery {
        HistoryQuery(revisions: filter.revisions, author: filter.author, since: filter.since.date,
                     text: searchText.isEmpty ? nil : searchText, paths: filter.paths)
    }

    private struct ReloadKey: Equatable {
        var repository: String
        var filter: HistoryFilter
        var search: String
        var head: String
        var branch: String
        var fetched: Double
        var refs: Int
        /// The combined timeline: any repository's commits or refs changing reloads it.
        var combined: Bool
        var allRefs: Int
    }

    /// Reload when the repository, the filters, HEAD, any ref (commit, branch, tag) or the remote refs change.
    private var reloadKey: ReloadKey {
        let status = session.status?.statuses[repository]
        return ReloadKey(repository: repository, filter: filter, search: searchText, head: status?.headCommit ?? "", branch: status?.branch ?? "",
                         fetched: session.status?.lastFetched[repository]?.timeIntervalSince1970 ?? 0,
                         refs: session.status?.revisions[repository] ?? 0, combined: isCombined,
                         allRefs: isCombined ? (session.status?.revisions.values.reduce(0, +) ?? 0) : 0)
    }

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                if showsBranches {
                    branchTree.frame(width: 220)
                    Divider()
                }
                let available = geometry.size.width - (showsBranches ? 221 : 0)
                list
                    .frame(width: min(max(listWidth, 320), max(320, available - 360)))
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
        .task(id: search) {
            let trimmed = search.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty { try? await Task.sleep(for: .milliseconds(400)) }
            guard !Task.isCancelled else { return }
            searchText = trimmed
        }
        .task(id: "\(repository)|\(reloadKey.refs)|\(reloadKey.fetched)|\(reloadKey.head)") { await loadRefs() }
    }

    private func setFilter(_ change: (inout HistoryFilter) -> Void) {
        var updated = filter
        updated.repository = repository
        change(&updated)
        session.historyFilter = updated
    }

    // MARK: Branches and tags

    private var branchTree: some View {
        let local = branches.filter { $0.kind == .local }
        let remote = branches.filter { $0.kind == .remote }
        let remoteName = ProjectSession.defaultRemote(branches)
        return List(selection: Binding<HistoryQuery.Revisions?>(get: { filter.revisions },
                                                                 set: { value in setFilter { $0.revisions = value ?? .head } })) {
            Section {
                Label("Current branch\(session.status?.statuses[repository]?.branch.map { " (\($0))" } ?? " (detached)")", systemImage: "scope")
                    .lineLimit(1)
                    .tag(HistoryQuery.Revisions.head)
                Label("All branches and tags", systemImage: "square.stack.3d.up")
                    .tag(HistoryQuery.Revisions.all)
            }
            Section("Local · \(local.count)") {
                ForEach(local) { branch in
                    treeRow(branch.name, symbol: branch.isHead ? "checkmark.circle.fill" : "arrow.triangle.branch",
                            tint: branch.isHead ? .accentColor : .secondary, detail: branch.syncLabel)
                        .help(branch.syncHelp)
                        .tag(HistoryQuery.Revisions.ref(branch.name))
                        .contextMenu { BranchMenuItems(branch: branch, branches: branches, repository: repository, session: session, showsHistoryItem: false) }
                }
            }
            if !remote.isEmpty {
                Section("Remote · \(remote.count)") {
                    ForEach(remote) { branch in
                        treeRow(branch.name, symbol: "cloud", tint: .purple, detail: nil)
                            .tag(HistoryQuery.Revisions.ref(branch.name))
                            .contextMenu { BranchMenuItems(branch: branch, branches: branches, repository: repository, session: session, showsHistoryItem: false) }
                    }
                }
            }
            Section("Tags · \(tags.count)", isExpanded: $tagsExpanded) {
                ForEach(tags) { tag in
                    treeRow(tag.name, symbol: "tag", tint: .orange, detail: nil)
                        .tag(HistoryQuery.Revisions.ref(tag.name))
                        .contextMenu { TagMenuItems(tag: tag, remote: remoteName, repository: repository, session: session, showsHistoryItem: false) }
                }
            }
        }
        .listStyle(.sidebar)
    }

    private func treeRow(_ name: String, symbol: String, tint: Color, detail: String?) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).foregroundStyle(tint).frame(width: 16)
            Text(name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 2)
            if let detail { Text(detail).font(.caption2.monospacedDigit()).foregroundStyle(.secondary) }
        }
        .help(name)
    }

    // MARK: List

    private var list: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        showsBranches.toggle()
                    } label: {
                        Image(systemName: "sidebar.left")
                    }
                    .buttonStyle(.borderless)
                    .help(showsBranches ? "Hide branches and tags" : "Show branches and tags")
                    .accessibilityLabel(showsBranches ? "Hide branches and tags" : "Show branches and tags")
                    Text("History").font(.headline)
                    Text(isCombined ? "All repositories" : session.repositoryName(repository))
                        .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if isLoading { ProgressView().controlSize(.small) }
                }
                SearchField(text: $search, prompt: "Search messages, or paste a hash").controlSize(.small)
                filterBar
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            Divider()
            if let error {
                Text(error).foregroundStyle(.red).padding().frame(maxHeight: .infinity)
            } else if isCombined, !combined.isEmpty {
                List(selection: $selection) {
                    ForEach(combined) { entry in
                        HistoryRow(commit: entry.commit, row: nil, previous: nil,
                                   isUnpushed: combinedMarks[entry.repository]?.unpushed.contains(entry.commit.hash) == true,
                                   repositoryName: session.repositoryName(entry.repository))
                            .tag(entry.id)
                            .contextMenu {
                                CommitMenuItems(commit: entry.commit, repository: entry.repository,
                                                marks: combinedMarks[entry.repository] ?? HistoryMarks(), session: session)
                            }
                    }
                    Button(isLoading ? "Loading…" : "Load older commits") {
                        combinedDepth += 40
                        Task { await load(reset: true) }
                    }
                    .buttonStyle(.link)
                    .disabled(isLoading)
                    .frame(maxWidth: .infinity)
                }
                .listStyle(.inset)
                .environment(\.defaultMinListRowHeight, 40)
            } else if commits.isEmpty || isCombined {
                VStack(spacing: 10) {
                    if isLoading {
                        ProgressView()
                    } else if filter.hasFilters || !searchText.isEmpty {
                        Text("No commits match").foregroundStyle(.secondary)
                        Button("Clear Filters") { clearFilters() }
                    } else {
                        Text("No commits yet").foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let showsGraph = !query.hidesCommits
                List(selection: $selection) {
                    ForEach(Array(commits.enumerated()), id: \.element.id) { index, commit in
                        HistoryRow(commit: commit, row: showsGraph ? rows[index] : nil,
                                   previous: showsGraph && index > 0 ? rows[index - 1] : nil,
                                   isUnpushed: marks.unpushed.contains(commit.hash))
                            .tag(commit.id)
                            .contextMenu { CommitMenuItems(commit: commit, repository: repository, marks: marks, session: session) }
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

    // MARK: Filters

    private var filterBar: some View {
        FlowLayout(spacing: 4, lineSpacing: 4) {
            Menu {
                Button("Current branch") { setFilter { $0.revisions = .head } }
                Button("All branches and tags") { setFilter { $0.revisions = .all } }
                let local = branches.filter { $0.kind == .local }
                if !local.isEmpty {
                    Divider()
                    ForEach(local) { branch in Button(branch.name) { setFilter { $0.revisions = .ref(branch.name) } } }
                }
                let remote = branches.filter { $0.kind == .remote }
                if !remote.isEmpty {
                    Menu("Remote") {
                        ForEach(remote) { branch in Button(branch.name) { setFilter { $0.revisions = .ref(branch.name) } } }
                    }
                }
                if !tags.isEmpty {
                    Menu("Tags") {
                        ForEach(tags) { tag in Button(tag.name) { setFilter { $0.revisions = .ref(tag.name) } } }
                    }
                }
            } label: {
                filterLabel("Branch", "arrow.triangle.branch", revisionsTitle, isActive: filter.revisions != .head)
            }
            Menu {
                Button("Anyone") { setFilter { $0.author = nil } }
                if let userName { Button("Me (\(userName))") { setFilter { $0.author = userName } } }
                let authors = frequentAuthors
                if !authors.isEmpty {
                    Divider()
                    ForEach(authors, id: \.self) { author in Button(author) { setFilter { $0.author = author } } }
                }
            } label: {
                filterLabel("Author", "person", filter.author ?? "Anyone", isActive: filter.author != nil)
            }
            Menu {
                ForEach(HistoryFilter.Since.allCases) { since in Button(since.title) { setFilter { $0.since = since } } }
            } label: {
                filterLabel("Date", "calendar", filter.since.title, isActive: filter.since != .any)
            }
            Menu {
                Button("All files") { setFilter { $0.paths = [] } }
                Button("Choose File or Folder…") { choosePath() }
            } label: {
                filterLabel("Path", "doc", filter.paths.first.map { ($0 as NSString).lastPathComponent } ?? "All files", isActive: !filter.paths.isEmpty)
            }
            .help(filter.paths.first ?? "Only commits that changed a file or folder")
            if filter.hasFilters || filter.revisions != .head || !search.isEmpty {
                Button("Clear") { clearFilters() }
                    .buttonStyle(.link)
                    .font(.subheadline)
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// A filter chip: an icon for what it filters (named in the tooltip), the value, and a chevron. Never wraps; a long
    /// value (a branch name) is shortened in the middle.
    private func filterLabel(_ title: String, _ symbol: String, _ value: String, isActive: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).foregroundStyle(isActive ? Color.accentColor : .secondary)
            Text(value)
                .foregroundStyle(isActive ? Color.accentColor : .primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 150, alignment: .leading)
                .fixedSize(horizontal: true, vertical: false)
            Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(.secondary)
        }
        .font(.subheadline)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Capsule().fill(isActive ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.05)))
        .fixedSize()
        .help(title)
        .accessibilityLabel("\(title): \(value)")
    }

    private var revisionsTitle: String {
        switch filter.revisions {
        case .head: session.status?.statuses[repository]?.branch ?? "HEAD"
        case .all: "All"
        case .ref(let name): name
        }
    }

    /// Authors of the loaded commits, most commits first.
    private var frequentAuthors: [String] {
        var counts: [String: Int] = [:]
        for commit in commits { counts[commit.author, default: 0] += 1 }
        return counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(15).map(\.key)
    }

    private func clearFilters() {
        search = ""
        searchText = ""
        setFilter { $0 = HistoryFilter(repository: repository) }
    }

    private func choosePath() {
        let folder = session.graph?.url(for: repository) ?? session.root
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.directoryURL = folder
        panel.prompt = "Show History"
        panel.message = "Only commits that changed this file or folder (in \(session.repositoryName(repository)))."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let base = FilePaths.canonical(folder).path
        let chosen = FilePaths.canonical(url).path
        guard chosen == base || chosen.hasPrefix(base + "/") else {
            NSSound.beep()
            return
        }
        let relative = chosen == base ? "" : String(chosen.dropFirst(base.count + 1))
        setFilter { $0.paths = relative.isEmpty ? [] : [relative] }
    }

    @ViewBuilder
    private var detail: some View {
        if isCombined, let id = selection, let entry = combined.first(where: { $0.id == id }) {
            CommitDetailView(session: session, repository: entry.repository, commit: entry.commit)
                .id(entry.id)
        } else if let id = selection, let commit = commits.first(where: { $0.id == id }) {
            CommitDetailView(session: session, repository: repository, commit: commit)
                .id(commit.id)
        } else {
            ContentUnavailableView("Select a commit", systemImage: "clock.arrow.circlepath",
                                   description: Text("Right-click a commit for its actions."))
        }
    }

    // MARK: Loading

    private func load(reset: Bool) async {
        guard let runner = session.appModelRunner, !isLoading || reset else { return }
        if isCombined {
            await loadCombined(runner: runner)
            return
        }
        isLoading = true
        defer { isLoading = false }
        let skip = reset ? 0 : commits.count
        let context = ActionContext(.background("Load history of \(session.repositoryName(repository))"), recorder: session.log)
        let result = await HistoryLoader.load(repository: repository, root: session.root, runner: runner, query: query, skip: skip,
                                              action: context)
        guard !Task.isCancelled else { return }
        switch result {
        case .success(let page):
            commits = reset ? page : commits + page
            rows = HistoryGraph.layout(commits)
            hasMore = page.count == HistoryLoader.pageSize
            error = nil
            if reset {
                marks = await HistoryLoader.marks(repository: repository, root: session.root, runner: runner, action: context)
            }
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

    /// Every initialized repository's newest commits (read-only, a few repositories at a time), merged newest first.
    private func loadCombined(runner: GitRunner) async {
        isLoading = true
        defer { isLoading = false }
        let paths = session.graph?.depthFirst.filter(\.isInitialized).map(\.path) ?? [""]
        var adjusted = query
        if case .ref = adjusted.revisions { adjusted.revisions = .head }  // a branch name belongs to one repository
        let combinedQuery = adjusted
        let depth = combinedDepth
        let root = session.root
        let contexts = paths.map { path in
            (path, ActionContext(.background("Load history of \(session.repositoryName(path))"), recorder: session.log))
        }
        let results = await withTaskGroup(of: (String, [HistoryCommit], HistoryMarks).self) { group in
            var collected: [(String, [HistoryCommit], HistoryMarks)] = []
            var started = 0
            for (path, context) in contexts {
                if started >= 8, let next = await group.next() { collected.append(next) }
                started += 1
                group.addTask {
                    let page = (try? await HistoryLoader.load(repository: path, root: root, runner: runner, query: combinedQuery,
                                                              limit: depth, action: context).get()) ?? []
                    let marks = await HistoryLoader.marks(repository: path, root: root, runner: runner, depth: 400, action: context)
                    return (path, page, marks)
                }
            }
            for await result in group { collected.append(result) }
            return collected
        }
        guard !Task.isCancelled else { return }
        combined = results.flatMap { path, commits, _ in commits.map { HistoryEntry(repository: path, commit: $0) } }
            .sorted { $0.commit.date > $1.commit.date }
        combinedMarks = Dictionary(uniqueKeysWithValues: results.map { ($0.0, $0.2) })
        error = nil
        if let selected = selection, !combined.contains(where: { $0.id == selected }) { selection = nil }
    }

    private func loadRefs() async {
        guard let runner = session.appModelRunner else { return }
        let context = ActionContext(.background("Load branches and tags of \(session.repositoryName(repository))"), recorder: session.log)
        branches = await BranchLoader.load(repository: repository, root: session.root, runner: runner, action: context)
        tags = await TagLoader.load(repository: repository, root: session.root, runner: runner, action: context)
        if userName == nil {
            userName = await HistoryLoader.userName(repository: repository, root: session.root, runner: runner, action: context)
        }
    }
}

// MARK: - Row

/// A commit in the combined timeline, with the repository it belongs to.
struct HistoryEntry: Identifiable, Hashable {
    var repository: String
    var commit: HistoryCommit
    var id: String { repository + "|" + commit.hash }
}

private struct HistoryRow: View {
    let commit: HistoryCommit
    let row: GraphRow?
    let previous: GraphRow?
    var isUnpushed = false
    /// Shown in the combined timeline.
    var repositoryName: String? = nil

    var body: some View {
        HStack(spacing: 8) {
            if let row {
                GraphCell(row: row, previous: previous)
                    .frame(width: CGFloat(max(row.width, 1)) * GraphCell.laneWidth + 6)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    if let repositoryName {
                        Text(repositoryName)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.teal)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Capsule().fill(Color.teal.opacity(0.14)))
                    }
                    ForEach(commit.refs, id: \.self) { ref in RefChip(ref: ref) }
                    Text(commit.subject).lineLimit(1)
                }
                HStack(spacing: 6) {
                    Text(commit.author)
                    Text(commit.date.formatted(.relative(presentation: .named)))
                    Spacer()
                    if isUnpushed {
                        Image(systemName: "arrow.up.circle")
                            .help("Not pushed yet: only on this Mac")
                            .accessibilityLabel("Not pushed")
                    }
                    Text(commit.shortHash).font(.subheadline.monospaced())
                }
                .font(.subheadline)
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
    nonisolated static let laneWidth: CGFloat = 14
    nonisolated static let palette: [Color] = [.blue, .green, .orange, .purple, .pink, .teal, .red, .indigo]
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

struct CommitDetailView: View {
    let session: ProjectSession
    let repository: String
    let commit: HistoryCommit
    @AppStorage("diffSideBySide") private var sideBySide = false
    @State private var details: CommitDetails?
    @State private var error: String?
    @State private var selectedFile: Int?
    /// A moved submodule opened from the header: its commits, files and diffs.
    @State private var shownBump: PointerBump?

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
        .sheet(item: $shownBump) { bump in
            PointerMoveSheet(session: session, bump: bump, parentName: repository.isEmpty ? session.name : repository)
        }
        .task {
            guard let runner = session.appModelRunner else { return }
            let result = await HistoryLoader.details(of: commit, repository: repository, root: session.root, runner: runner,
                                                     action: ActionContext(.background("Show commit \(commit.shortHash)"), recorder: session.log))
            switch result {
            case .success(let loaded):
                details = loaded
                selectedFile = loaded.files.isEmpty ? nil : 0
                #if DEBUG
                // GITFUSE_DEBUG_HISTORY_POINTER=1: opens the first moved submodule's commits.
                if ProcessInfo.processInfo.environment["GITFUSE_DEBUG_HISTORY_POINTER"] != nil { shownBump = loaded.pointerBumps.first }
                #endif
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
                Text(commit.email.isEmpty ? commit.author : "\(commit.author) <\(commit.email)>")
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

    /// "packages/payments  1 new commit · Retry failed UPI payments once  ›": opens the commits and their changes.
    private func pointerBump(_ bump: PointerBump) -> some View {
        Button {
            shownBump = bump
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "point.topleft.down.to.point.bottomright.curvepath").foregroundStyle(.blue)
                Text(bump.path).fontWeight(.semibold)
                Text(bump.move.summary).foregroundStyle(bump.move.tint).fixedSize()
                if let subject = (bump.added.first ?? bump.removed.first)?.subject {
                    Text("· \(subject)").foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .font(.callout)
        .help("Show \(bump.path)'s commits and their changes")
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
                        Text("binary").font(.subheadline).foregroundStyle(.secondary)
                    } else {
                        Text("+\(file.additions)").font(.subheadline.monospacedDigit()).foregroundStyle(.green)
                        Text("−\(file.deletions)").font(.subheadline.monospacedDigit()).foregroundStyle(.red)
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
            DiffTableView(rows: Self.rows(file), documentID: "\(commit.hash)/\(index)", fileName: file.newPath ?? file.oldPath,
                          sideBySide: sideBySide) { _, _ in }
        } else {
            Text(details.files.isEmpty ? "No file changes (only submodule commits)." : "Select a file")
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
