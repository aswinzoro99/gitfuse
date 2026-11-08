import GitFuseCore
import SwiftUI

/// What the History menu item asked for, applied when the editor opens.
enum RebasePreset: Hashable {
    /// Squash, fix up or drop this commit.
    case action(hash: String, InteractiveRebase.Action)
    /// Give this (older) commit a new message.
    case reword(hash: String)
}

/// Android Studio's interactive rebase dialog: the unpushed commits from one commit up to HEAD, newest at the top like
/// History. Pick what happens to each (keep, squash or fix up into the commit below it, drop), drag to reorder, and
/// edit messages. Continue shows the plan card: one `git rebase --interactive` step and the exact todo list git gets.
struct InteractiveRebaseSheet: View {
    let session: ProjectSession
    let repository: String
    let range: InteractiveRebase.Range
    let preset: RebasePreset?
    let close: () -> Void
    /// Oldest first, as git applies them; shown reversed.
    @State private var items: [InteractiveRebase.Item] = []
    @State private var selection: InteractiveRebase.Item.ID?
    @State private var error: String?

    private var branch: String { session.status?.statuses[repository]?.branch ?? "HEAD" }
    private var display: [InteractiveRebase.Item] { items.reversed() }
    private var blockingChanges: Int { session.status?.statuses[repository]?.changes.filter { !$0.isUntracked }.count ?? 0 }

    var body: some View {
        let problems = InteractiveRebase.problems(items)
        let changes = InteractiveRebase.changesSomething(items, original: range.items)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Edit \(range.items.count) commit\(range.items.count == 1 ? "" : "s") on \(branch) · \(session.repositoryName(repository))")
                    .font(.headline)
                Text("None of these is pushed, so they can be changed. Newest at the top; squash and fixup combine a commit into the one below it. Drag to reorder. GitFuse saves an undo point first.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            Divider()
            List(selection: $selection) {
                ForEach(display) { item in
                    row(item).tag(item.id)
                }
                .onMove { source, destination in
                    var reordered = display
                    reordered.move(fromOffsets: source, toOffset: destination)
                    items = reordered.reversed()
                }
            }
            .listStyle(.inset)
            .frame(minHeight: 180, maxHeight: 300)
            Divider()
            messageEditor
                .padding(16)
            Divider()
            footer(problems: problems, changes: changes)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
        }
        .frame(width: 720)
        .onAppear(perform: setUp)
        #if DEBUG
        .task {
            // GITFUSE_DEBUG_REF_SHEET=…:continue (or :run): press Continue after a moment (for a snapshot of the editor first).
            let hook = ProcessInfo.processInfo.environment["GITFUSE_DEBUG_REF_SHEET"] ?? ""
            guard hook.hasSuffix(":run") || hook.hasSuffix(":continue") else { return }
            try? await Task.sleep(for: .seconds(3))
            proceed()
        }
        #endif
    }

    // MARK: Rows

    private func row(_ item: InteractiveRebase.Item) -> some View {
        let index = items.firstIndex { $0.id == item.id } ?? 0
        let head = InteractiveRebase.groupHead(of: item, in: items)
        return HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
            Picker("Action for \(item.subject)", selection: actionBinding(item.id)) {
                Text("Keep").tag(InteractiveRebase.Action.pick)
                Text("Squash ↓").tag(InteractiveRebase.Action.squash)
                Text("Fixup ↓").tag(InteractiveRebase.Action.fixup)
                Text("Drop").tag(InteractiveRebase.Action.drop)
            }
            .labelsHidden()
            .frame(width: 110)
            .help("Keep: as it is · Squash ↓: combine into the commit below, keeping both messages · Fixup ↓: combine into the commit below, dropping this message · Drop: remove the commit and its changes")
            Text(item.shortHash).font(.callout.monospaced()).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.newMessage.map { firstLine($0) } ?? item.subject)
                    .strikethrough(item.action == .drop)
                    .foregroundStyle(item.action == .drop ? .secondary : .primary)
                    .lineLimit(1)
                Group {
                    switch item.action {
                    case .squash, .fixup:
                        Text("into \(head.map { "\($0.shortHash) “\(firstLine(InteractiveRebase.resultingMessage(of: $0, in: items)))”" } ?? "nothing: no older commit kept")")
                            .foregroundStyle(head == nil ? .red : .secondary)
                    case .drop:
                        Text("removed with its changes").foregroundStyle(.red)
                    case .pick:
                        Text(item.newMessage != nil ? "new message" : "\(item.author) · \(item.date.formatted(.relative(presentation: .named)))")
                            .foregroundStyle(item.newMessage != nil ? Color.accentColor : .secondary)
                    }
                }
                .font(.caption)
                .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button {
                move(index, by: 1)
            } label: {
                Image(systemName: "chevron.up")
            }
            .buttonStyle(.borderless)
            .disabled(index == items.count - 1)
            .help("Move up (newer)")
            .accessibilityLabel("Move \(item.subject) up")
            Button {
                move(index, by: -1)
            } label: {
                Image(systemName: "chevron.down")
            }
            .buttonStyle(.borderless)
            .disabled(index == 0)
            .help("Move down (older)")
            .accessibilityLabel("Move \(item.subject) down")
        }
        .padding(.vertical, 2)
    }

    private func actionBinding(_ id: String) -> Binding<InteractiveRebase.Action> {
        Binding(get: { items.first { $0.id == id }?.action ?? .pick },
                set: { action in
                    guard let index = items.firstIndex(where: { $0.id == id }) else { return }
                    items[index].action = action
                    selection = id
                })
    }

    /// `offset` +1 = newer (up in the list), -1 = older.
    private func move(_ index: Int, by offset: Int) {
        let target = index + offset
        guard items.indices.contains(index), items.indices.contains(target) else { return }
        items.swapAt(index, target)
    }

    // MARK: Message

    @ViewBuilder
    private var messageEditor: some View {
        if let id = selection, let item = items.first(where: { $0.id == id }) {
            if item.action == .drop {
                Label("“\(item.subject)” and its changes will be removed.", systemImage: "trash").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 110, alignment: .topLeading)
            } else if let head = InteractiveRebase.groupHead(of: item, in: items) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(head.id == item.id && InteractiveRebase.followers(of: head, in: items).isEmpty
                             ? "Message of \(head.shortHash)" : "Message of the combined commit (\(head.shortHash) + \(InteractiveRebase.followers(of: head, in: items).count))")
                            .font(.callout.weight(.semibold))
                        Spacer()
                        if head.newMessage != nil {
                            Button("Use the Original") { setMessage(nil, for: head.id) }
                                .buttonStyle(.link)
                                .font(.caption)
                        }
                    }
                    TextEditor(text: Binding(get: { InteractiveRebase.resultingMessage(of: head, in: items) },
                                             set: { setMessage($0, for: head.id) }))
                        .font(.body)
                        .frame(height: 90)
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)))
                }
            } else {
                Text("Nothing older is kept to combine this into.").foregroundStyle(.red)
                    .frame(maxWidth: .infinity, minHeight: 110, alignment: .topLeading)
            }
        } else {
            Text("Select a commit to see or edit its message.").foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 110, alignment: .topLeading)
        }
    }

    /// Editing back to what git would make by itself clears the new message.
    private func setMessage(_ message: String?, for id: String) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        var original = items[index]
        original.newMessage = nil
        let unchanged = InteractiveRebase.resultingMessage(of: original, in: items.map { $0.id == id ? original : $0 })
        items[index].newMessage = message.flatMap { $0 == unchanged ? nil : $0 }
    }

    // MARK: Footer

    private func footer(problems: [String], changes: Bool) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                if blockingChanges > 0 {
                    HStack(spacing: 6) {
                        Label("\(session.repositoryName(repository)) has uncommitted changes: git won't rebase until they're committed or stashed.",
                              systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                        Button("Stash…") {
                            session.refSheet = nil
                            Task {
                                try? await Task.sleep(for: .milliseconds(300))
                                session.showsStash = true
                            }
                        }
                    }
                }
                ForEach(problems, id: \.self) { problem in
                    Label(problem, systemImage: "nosign").foregroundStyle(.red)
                }
                if problems.isEmpty, blockingChanges == 0 {
                    Text(changes ? InteractiveRebase.summary(items, original: range.items) : "No changes yet")
                        .foregroundStyle(.secondary)
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .font(.caption)
            .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("Reset List") { setUp(applyPreset: false) }
                .disabled(!changes)
            Button("Cancel", action: close).keyboardShortcut(.cancelAction)
            Button("Continue…", action: proceed)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!problems.isEmpty || !changes || blockingChanges > 0)
        }
    }

    private func setUp() { setUp(applyPreset: true) }

    private func setUp(applyPreset: Bool) {
        items = range.items
        selection = items.last?.id
        guard applyPreset, let preset else { return }
        switch preset {
        case .action(let hash, let action):
            if let index = items.firstIndex(where: { $0.hash == hash }) { items[index].action = action }
            selection = (action == .drop ? hash : items.firstIndex { $0.hash == hash }
                .flatMap { InteractiveRebase.groupHead(of: items[$0], in: items)?.id }) ?? hash
        case .reword(let hash):
            selection = hash
        }
    }

    private func proceed() {
        let folder = ProjectSession.rebaseDirectory.appending(path: "\(UndoPlanner.makeID())-\(UUID().uuidString.prefix(6))",
                                                              directoryHint: .isDirectory)
        ProjectSession.removeOldRebaseFolders(in: ProjectSession.rebaseDirectory)
        do {
            let (plan, todo) = try InteractiveRebase.plan(items, base: range.base, original: range.items, repository: repository,
                                                          root: session.root, repositoryName: session.repositoryName(repository),
                                                          branch: session.status?.statuses[repository]?.branch, folder: folder)
            var notes = ["If git stops on a conflict, resolve it in Changes, then Continue the rebase there (or Abort to go back to how it was)."]
            if !(session.graph?[repository]?.children.isEmpty ?? true) {
                notes.append("Submodules stay where they are. If this changes the commits they're recorded at, use Sync Submodules (⌃⌘J) afterwards.")
            }
            let model = ActionPlan(plan: plan, summary: InteractiveRebase.summary(items, original: range.items)
                                       + ". The commits get new hashes; none of them is pushed, so nobody else has them.",
                                   notes: notes, session: session)
            model.attachment = ("The list git follows (git-rebase-todo, oldest first):", todo)
            model.onFinish = { result in
                if result.succeeded { try? FileManager.default.removeItem(at: folder) }
            }
            session.show(model)
        } catch {
            self.error = "Couldn't prepare the rebase: \(error.localizedDescription)"
        }
    }

    private func firstLine(_ message: String) -> String {
        message.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? message
    }
}

extension ProjectSession {
    /// Loads the commits from `commit` up to HEAD and opens the editor, or explains why they can't be changed.
    func beginInteractiveRebase(from commit: String, in repository: String, preset: RebasePreset? = nil) {
        guard let runner = appModelRunner else { return }
        showsBranchPopover = false
        Task {
            let result = await InteractiveRebase.load(from: commit, repository: repository, root: root, runner: runner,
                                                      action: ActionContext(.background("Read the commits to edit"), recorder: log))
            switch result {
            case .success(let range):
                show(.rebase(repository: repository, range: range, preset: preset))
            case .failure(let failure):
                let text: String = switch failure {
                case .pushed(let count):
                    "\(count == 1 ? "One of these commits is" : "\(count) of these commits are") already pushed. Changing them would rewrite history teammates may already have. To undo a pushed commit, use Revert Commit."
                case .containsMerge:
                    "There's a merge commit among them. An interactive rebase would flatten it, so GitFuse doesn't offer it here."
                case .notOnCurrentBranch:
                    "That commit isn't on the current branch."
                case .tooMany(let count):
                    "That's more than \(InteractiveRebase.maximumCommits) commits (\(count)). Start from a newer commit."
                case .git(let message):
                    message
                }
                showAlert("These commits can't be changed", text)
            }
        }
    }

    /// An alert attached to the project's window.
    func showAlert(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: "OK")
        if let window = AppModel.shared.router.window(for: id) {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    /// The todo lists and messages handed to `git rebase -i`, one folder per rebase, kept until it succeeds. In Caches
    /// (`~/Library/Caches/com.aswinranjith.GitFuse/rebase`): its path has no spaces, so the command line stays readable.
    nonisolated static var rebaseDirectory: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        return caches.appending(path: Bundle.main.bundleIdentifier ?? "GitFuse", directoryHint: .isDirectory)
            .appending(path: "rebase", directoryHint: .isDirectory)
    }

    /// Rebase folders from finished (or abandoned) rebases, older than a week.
    nonisolated static func removeOldRebaseFolders(in directory: URL) {
        let manager = FileManager.default
        guard let folders = try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let cutoff = Date.now.addingTimeInterval(-7 * 24 * 60 * 60)
        for folder in folders {
            let modified = (try? folder.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .now
            if modified < cutoff { try? manager.removeItem(at: folder) }
        }
    }
}
