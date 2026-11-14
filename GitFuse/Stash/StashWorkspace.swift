import AppKit
import GitFuseCore
import SwiftUI

/// Changes put aside, like Android Studio's Stash and Shelf tabs in one place: every repository's stashes and the
/// project's shelves on the left; the selected one's files and diffs on the right, with Apply / Pop / Drop (stash) or
/// Unshelve / Apply and Keep / Delete (shelf).
struct StashWorkspace: View {
    @Bindable var session: ProjectSession
    @State private var stashes: [RepoStashes] = []
    @State private var shelves: [Shelf] = []
    @State private var selection: SavedItem?
    @State private var isLoaded = false
    @State private var lastReload = Date.distantPast
    @State private var shelfToDelete: Shelf?

    struct RepoStashes: Identifiable {
        var repository: String
        var entries: [StashEntry]
        var id: String { repository }
    }

    enum SavedItem: Hashable {
        case stash(repository: String, commit: String)
        case shelf(String)
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                header
                Divider()
                if isLoaded, shelves.isEmpty, stashes.isEmpty {
                    emptyState
                } else {
                    list
                }
            }
            .frame(width: 330)
            .background(Color(nsColor: .controlBackgroundColor))
            Divider()
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .textBackgroundColor))
        }
        .task(id: session.savedRevision) { await reload() }
        // A stash made in the Terminal changes refs/stash, which refreshes status: follow it, but not on every event.
        .onChange(of: session.status?.refreshedAt) {
            guard Date.now.timeIntervalSince(lastReload) > 3 else { return }
            Task { await reload() }
        }
        .confirmationDialog("Delete the shelf “\(shelfToDelete?.name ?? "")”?", isPresented: Binding(
            get: { shelfToDelete != nil }, set: { if !$0 { shelfToDelete = nil } })) {
            Button("Move to Trash", role: .destructive) {
                if let shelf = shelfToDelete { session.deleteShelf(shelf) }
                shelfToDelete = nil
            }
        } message: {
            Text("Its patch files move to the Trash, so you can still get them back from there.")
        }
    }

    // MARK: Left

    private var header: some View {
        HStack(spacing: 8) {
            Text("Put Aside").font(.headline)
            Spacer()
            Button("Stash…") { session.showsStash = true }
                .help("git stash: put a repository's changes aside in git's own stash list (⌥⌘S)")
            Button("Shelve…") { session.requestShelve(session.visibleChangeRows) }
                .disabled(!session.hasFileChanges)
                .help("Shelve: save changes as patch files GitFuse keeps (any files, across repositories), and take them out of your working files. To shelve only some files, right-click them in Changes.")
            Button {
                Task { await reload() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .help("Read the stashes and shelves again")
            .accessibilityLabel("Reload")
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "tray").font(.title).foregroundStyle(.secondary)
            Text("Nothing put aside").font(.headline)
            Text("**Stash** puts a repository's changes aside in git's own stash list (`git stash`).\n\n**Shelve** saves any files, across repositories, as patches GitFuse keeps. A shelf stays when you switch branches.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var list: some View {
        List(selection: $selection) {
            if !shelves.isEmpty {
                Section("Shelves") {
                    ForEach(shelves) { shelf in
                        row(title: shelf.name, detail: "\(Self.count(shelf)) · \(shelf.date.formatted(.relative(presentation: .named)))",
                            symbol: "books.vertical")
                            .tag(SavedItem.shelf(shelf.id))
                            .contextMenu {
                                Button("Unshelve…") { session.unshelve(shelf, removeAfterwards: true) }
                                Button("Apply and Keep…") { session.unshelve(shelf, removeAfterwards: false) }
                                Divider()
                                Button("Show Patch Files in Finder") { NSWorkspace.shared.activateFileViewerSelecting([session.shelfStore.folder(shelf.id)]) }
                                Button("Delete…") { shelfToDelete = shelf }
                            }
                    }
                }
            }
            ForEach(stashes) { repo in
                Section("Stashes · \(session.displayName(repo.repository))") {
                    ForEach(repo.entries) { entry in
                        row(title: Self.title(entry), detail: "\(entry.reference) · \(entry.date.formatted(.relative(presentation: .named)))",
                            symbol: "tray.full")
                            .tag(SavedItem.stash(repository: repo.repository, commit: entry.commit))
                            .contextMenu {
                                Button("Apply…") { session.runStash(.apply, entry, in: repo.repository) }
                                Button("Pop…") { session.runStash(.pop, entry, in: repo.repository) }
                                Divider()
                                Button("Drop…") { session.runStash(.drop, entry, in: repo.repository) }
                            }
                    }
                }
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
    }

    private func row(title: String, detail: String, symbol: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).lineLimit(1)
                Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.vertical, 1)
    }

    /// git's "On main: message" → "message"; "WIP on main: abc123 subject" stays as it is.
    static func title(_ entry: StashEntry) -> String {
        guard entry.title.hasPrefix("On "), let colon = entry.title.range(of: ": ") else { return entry.title }
        return String(entry.title[colon.upperBound...])
    }

    static func count(_ shelf: Shelf) -> String {
        let files = shelf.fileCount == 1 ? "1 file" : "\(shelf.fileCount) files"
        return shelf.parts.count > 1 ? "\(files) in \(shelf.parts.count) repos" : files
    }

    // MARK: Right

    @ViewBuilder
    private var detail: some View {
        switch selection {
        case .shelf(let id):
            if let shelf = shelves.first(where: { $0.id == id }) {
                ShelfDetail(session: session, shelf: shelf) { shelfToDelete = shelf }
                    .id(id)
            } else {
                placeholder
            }
        case .stash(let repository, let commit):
            if let entry = stashes.first(where: { $0.repository == repository })?.entries.first(where: { $0.commit == commit }) {
                StashDetail(session: session, repository: repository, entry: entry)
                    .id(commit)
            } else {
                placeholder
            }
        case nil:
            placeholder
        }
    }

    private var placeholder: some View {
        Text(isLoaded && shelves.isEmpty && stashes.isEmpty ? "" : "Select a stash or a shelf to see what it holds.")
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Loading

    private func reload() async {
        guard let runner = session.appModelRunner, let graph = session.graph else { return }
        lastReload = .now
        let store = session.shelfStore
        // Folders of shelves that never finished (cancelled cards); not while a card might still be writing one.
        if session.actionPlan == nil { store.pruneUnfinished() }
        shelves = store.list()
        let root = session.root, log = session.log
        let loaded = await withTaskGroup(of: RepoStashes.self) { group in
            for node in graph.initialized {
                group.addTask {
                    RepoStashes(repository: node.path,
                                entries: await Stasher.list(repository: node.path, root: root, runner: runner,
                                                            action: ActionContext(.background("List stashes"), recorder: log)))
                }
            }
            var all: [RepoStashes] = []
            for await item in group where !item.entries.isEmpty { all.append(item) }
            return all
        }
        let order = Dictionary(uniqueKeysWithValues: graph.initialized.enumerated().map { ($1.path, $0) })
        stashes = loaded.sorted { (order[$0.repository] ?? 0) < (order[$1.repository] ?? 0) }
        isLoaded = true
        // Keep the selection if it still exists; otherwise show the newest thing.
        let all: [SavedItem] = shelves.map { .shelf($0.id) }
            + stashes.flatMap { repo in repo.entries.map { .stash(repository: repo.repository, commit: $0.commit) } }
        if selection.map({ !all.contains($0) }) ?? true { selection = all.first }
    }
}

// MARK: - Detail

private struct StashDetail: View {
    let session: ProjectSession
    let repository: String
    let entry: StashEntry
    @State private var files: [FileDiff]?
    @State private var failed = false

    var body: some View {
        VStack(spacing: 0) {
            SavedHeader(symbol: "tray.full", title: StashWorkspace.title(entry),
                        detail: "\(entry.reference) in \(session.displayName(repository)) · \(entry.date.formatted(date: .abbreviated, time: .shortened))") {
                Button("Apply…") { session.runStash(.apply, entry, in: repository) }
                    .help("git stash apply: bring the changes back and keep the stash")
                Button("Pop…") { session.runStash(.pop, entry, in: repository) }
                    .buttonStyle(.borderedProminent)
                    .help("git stash pop: bring the changes back and remove the stash")
                Button("Drop…") { session.runStash(.drop, entry, in: repository) }
                    .help("git stash drop: delete the stash")
            }
            Divider()
            if let files {
                PatchFilesView(sections: [PatchFilesView.Section(title: nil, files: files)], documentID: entry.commit)
            } else if failed {
                Text("GitFuse couldn't read this stash (or it's too large to show).").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task {
            guard let runner = session.appModelRunner else { return }
            files = await Stasher.files(of: entry, repository: repository, root: session.root, runner: runner,
                                        action: ActionContext(.background("Show \(entry.reference)"), recorder: session.log))
            failed = files == nil
        }
    }
}

private struct ShelfDetail: View {
    let session: ProjectSession
    let shelf: Shelf
    let delete: () -> Void

    var body: some View {
        let store = session.shelfStore
        VStack(spacing: 0) {
            SavedHeader(symbol: "books.vertical", title: shelf.name,
                        detail: "\(StashWorkspace.count(shelf)) · shelved \(shelf.date.formatted(date: .abbreviated, time: .shortened))") {
                Button("Apply and Keep…") { session.unshelve(shelf, removeAfterwards: false) }
                    .help("Bring the changes back and keep the shelf")
                Button("Unshelve…") { session.unshelve(shelf, removeAfterwards: true) }
                    .buttonStyle(.borderedProminent)
                    .help("Bring the changes back with git apply, then move the shelf to the Trash")
                Button("Delete…", action: delete)
                    .help("Move the shelf's patch files to the Trash")
            }
            Divider()
            PatchFilesView(sections: shelf.parts.map { part in
                PatchFilesView.Section(title: shelf.parts.count > 1 ? session.displayName(part.repository) : nil,
                                       files: store.files(shelf, part) ?? [])
            }, documentID: shelf.id)
        }
    }
}

private struct SavedHeader<Actions: View>: View {
    let symbol: String
    let title: String
    let detail: String
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.title3).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).lineLimit(1).textSelection(.enabled)
                Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 12)
            actions
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

/// The files of one or more patches (a stash, a shelf), with the selected file's diff. Read-only.
struct PatchFilesView: View {
    struct Section {
        /// The repository's name when there are several.
        var title: String?
        var files: [FileDiff]
    }

    let sections: [Section]
    let documentID: String
    @State private var selected: Int? = 0
    @AppStorage("diffSideBySide") private var sideBySide = false

    private var files: [FileDiff] { sections.flatMap(\.files) }

    var body: some View {
        HStack(spacing: 0) {
            List(selection: $selected) {
                ForEach(Array(sections.enumerated()), id: \.offset) { sectionIndex, section in
                    let offset = sections[..<sectionIndex].map(\.files.count).reduce(0, +)
                    SwiftUI.Section {
                        // Identified by position in the whole list: per-section offsets would repeat across sections.
                        ForEach(Array(offset..<(offset + section.files.count)), id: \.self) { index in
                            row(section.files[index - offset]).tag(index)
                        }
                    } header: {
                        if let title = section.title { Text(title) }
                    }
                }
            }
            .listStyle(.inset)
            .frame(width: 270)
            Divider()
            VStack(spacing: 0) {
                if let index = selected, index < files.count {
                    let file = files[index]
                    HStack {
                        Text(file.newPath ?? file.oldPath ?? "").font(.callout.monospaced()).lineLimit(1).truncationMode(.head)
                            .textSelection(.enabled)
                        Spacer()
                        Toggle("Side by Side", isOn: $sideBySide).toggleStyle(.checkbox).controlSize(.small)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    Divider()
                    DiffTableView(rows: CommitDetailView.rows(file), documentID: "\(documentID)/\(index)",
                                  fileName: file.newPath ?? file.oldPath, sideBySide: sideBySide) { _, _ in }
                } else {
                    Text(files.isEmpty ? "No files." : "Select a file").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    private func row(_ file: FileDiff) -> some View {
        let path = file.newPath ?? file.oldPath ?? ""
        return HStack(spacing: 6) {
            StatusBadge(kind: file.isNewFile ? .added : file.isDeletedFile ? .deleted : file.isRename ? .renamed : .modified)
            Text((path as NSString).lastPathComponent).lineLimit(1).help(path)
            Spacer(minLength: 4)
            if file.isBinary {
                Text("binary").font(.subheadline).foregroundStyle(.secondary)
            } else {
                Text("+\(file.additions)").font(.subheadline.monospacedDigit()).foregroundStyle(.green)
                Text("−\(file.deletions)").font(.subheadline.monospacedDigit()).foregroundStyle(.red)
            }
        }
    }
}

// MARK: - Shelve sheet

/// What Shelve… will put aside, waiting for a name.
struct ShelveRequest: Identifiable {
    let id = UUID()
    var items: [Shelver.Item]
    /// Rows that can't be shelved (submodule commits, conflicted files), mentioned on the sheet.
    var skipped: Int

    var files: Int { items.map(\.files).reduce(0, +) }
}

struct ShelveSheet: View {
    let session: ProjectSession
    let request: ShelveRequest
    let close: () -> Void
    @State private var name = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Shelve Changes").font(.title3.weight(.semibold))
            Text(summary).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("Name (e.g. WIP login)", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($isFocused)
                .onSubmit(shelve)
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(request.items, id: \.repository) { item in
                        Text("\(session.displayName(item.repository)) · \(item.files == 1 ? "1 file" : "\(item.files) files")")
                            .font(.callout)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 140)
            HStack {
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                Button("Shelve…", action: shelve)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onAppear {
            name = CommitMessageParts(session.commitMessage).subject
            isFocused = true
        }
    }

    private var summary: String {
        var text = "Saves \(request.files == 1 ? "1 file's changes" : "the changes in \(request.files) files") as patch files GitFuse keeps, "
            + "and takes them out of your working files. Unshelve brings them back, on any branch."
        if request.skipped > 0 { text += " Submodule commits and conflicted files stay where they are." }
        return text
    }

    private func shelve() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        close()
        Task {
            try? await Task.sleep(for: .milliseconds(300))  // let this sheet close before the plan card opens
            session.shelve(request, name: trimmed.isEmpty ? "Changes" : trimmed)
        }
    }
}

// MARK: - Actions

extension ProjectSession {
    var shelfStore: ShelfStore { ShelfStore(paths: paths, project: id) }

    /// Opens the Shelve sheet for these rows' files (submodule commits and conflicted files can't be shelved).
    func requestShelve(_ rows: [ChangeRow]) {
        let files = rows.compactMap { row in row.file.map { (row.id.repository, $0) } }
            .filter { !$0.1.isConflicted && !$0.1.path.hasSuffix("/") }
        guard !files.isEmpty, let graph else {
            NSSound.beep()
            return
        }
        let byRepository = Dictionary(grouping: files, by: \.0)
        let items = graph.initialized.map(\.path).compactMap { repository -> Shelver.Item? in
            guard let changes = byRepository[repository]?.map(\.1) else { return nil }
            return Shelver.Item(repository: repository, paths: changes.flatMap(Stager.paths), files: changes.count)
        }
        shelveRequest = ShelveRequest(items: items, skipped: rows.count - files.count)
    }

    /// The Shelve plan card. The shelf is recorded once its patches are written and taken out (also for the
    /// repositories that finished when a later one stops).
    func shelve(_ request: ShelveRequest, name: String) {
        let store = shelfStore
        let (shelf, plan) = Shelver.shelve(request.items, name: name, store: store, root: root, rootName: self.name)
        do {
            try store.prepare(shelf.id)
        } catch {
            Task { await Alerts.showGitError(title: "Couldn't create the shelf",
                                             error: GitCommandError(commandLine: "", message: error.localizedDescription)) }
            return
        }
        let model = ActionPlan(plan: plan, summary: "git writes the changes to patch files, then takes exactly those patches back out of your files.",
                               notes: ["Find it under Stashes (⌃⌘5); Unshelve brings it back."], session: self)
        model.onFinish = { [weak self] summary in
            if let done = Shelver.completed(shelf, plan: plan, summary: summary) { try? store.save(done) }
            self?.savedRevision += 1
        }
        actionPlan = model
    }

    /// Unshelve (bring back, then move the shelf to the Trash) or Apply and Keep. When the plain `git apply` doesn't
    /// fit, the card offers the 3-way merge.
    func unshelve(_ shelf: Shelf, removeAfterwards: Bool, threeWay: Bool = false) {
        let store = shelfStore
        let plan = Shelver.unshelve(shelf, threeWay: threeWay, store: store, root: root, rootName: name)
        let model = ActionPlan(plan: plan,
                               summary: removeAfterwards ? "Brings the shelved changes back (not staged), then moves the shelf to the Trash."
                                   : "Brings the shelved changes back (not staged) and keeps the shelf.",
                               notes: threeWay ? ["Files that merge cleanly end up staged; conflicts are yours to resolve in Changes."] : [],
                               session: self)
        model.onFinish = { [weak self] summary in
            if summary.succeeded, removeAfterwards { try? store.delete(shelf) }
            self?.savedRevision += 1
        }
        if !threeWay {
            model.alternative = (title: "Merge Instead…", action: { [weak self] in
                self?.actionPlan = nil
                Task {
                    try? await Task.sleep(for: .milliseconds(300))
                    self?.unshelve(shelf, removeAfterwards: removeAfterwards, threeWay: true)
                }
            })
        }
        actionPlan = model
    }

    func deleteShelf(_ shelf: Shelf) {
        try? shelfStore.delete(shelf)
        savedRevision += 1
    }

    /// Apply, Pop or Drop a stash, as a plan card.
    func runStash(_ operation: Stasher.Operation, _ entry: StashEntry, in repository: String) {
        let summary = switch operation {
        case .apply: "Brings the stashed changes back and keeps the stash."
        case .pop: "Brings the stashed changes back and removes the stash."
        case .drop: "Deletes the stash."
        }
        let model = ActionPlan(plan: Stasher.plan(operation, entry, repository: repository, root: root, name: displayName(repository)),
                               summary: summary, session: self)
        model.onFinish = { [weak self] _ in self?.savedRevision += 1 }
        actionPlan = model
    }
}
