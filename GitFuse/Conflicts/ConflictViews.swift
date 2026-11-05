import AppKit
import GitFuseCore
import SwiftUI

/// A banner per repository with a merge, rebase, cherry-pick or revert in progress: how many conflicts are left,
/// Continue (once they're resolved) and Abort.
struct OperationBanner: View {
    let session: ProjectSession

    var body: some View {
        let operations = (session.status?.operations ?? [:]).sorted { $0.key < $1.key }
        if !operations.isEmpty {
            VStack(spacing: 0) {
                ForEach(operations, id: \.key) { path, operation in
                    row(path: path, operation: operation)
                    Divider()
                }
            }
        }
    }

    private func row(path: String, operation: RepoOperation) -> some View {
        let name = path.isEmpty ? session.name : path
        let conflicts = session.status?.statuses[path]?.conflicted ?? 0
        return HStack(spacing: 10) {
            Image(systemName: conflicts > 0 ? "exclamationmark.triangle.fill" : "arrow.triangle.merge")
                .foregroundStyle(conflicts > 0 ? .orange : .accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text("A \(operation.noun) is in progress in \(name)").fontWeight(.semibold)
                Text(conflicts > 0
                     ? "\(conflicts == 1 ? "1 file has" : "\(conflicts) files have") conflicts. Select \(conflicts == 1 ? "it" : "each one") to resolve it, then Continue."
                     : "Every conflict is resolved and staged. Continue to finish it.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Abort…") {
                session.actionPlan = ActionPlan(plan: operation.abortPlan(repository: path, root: session.root, name: name),
                                                summary: "Goes back to how \(name) was before the \(operation.noun).", session: session)
            }
            Button("Continue…") {
                session.actionPlan = ActionPlan(plan: operation.continuePlan(repository: path, root: session.root, name: name),
                                                summary: "Finishes the \(operation.noun) with what you resolved.", session: session)
            }
            .buttonStyle(.borderedProminent)
            .disabled(conflicts > 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.orange.opacity(0.1))
    }
}

/// Resolve a conflicted file: pick yours, theirs or both for each conflict, then save and stage it.
struct ConflictEditorView: View {
    let session: ProjectSession
    let repository: String
    let change: FileChange
    @State private var file: ConflictFile?
    @State private var choices: [Int: ConflictFile.Choice] = [:]
    @State private var message: String?

    private var url: URL {
        (session.graph?.url(for: repository) ?? session.root).appending(path: change.path)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let file {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(Array(numberedSegments(file).enumerated()), id: \.offset) { _, item in
                            switch item {
                            case .text(let text): context(text)
                            case .conflict(let index, let conflict): block(index, conflict)
                            }
                        }
                    }
                    .padding(14)
                }
            } else {
                Text(message ?? "Reading…").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .task(id: change.path) { load() }
    }

    private var header: some View {
        HStack(spacing: 10) {
            StatusBadge(kind: .conflicted)
            VStack(alignment: .leading, spacing: 2) {
                Text(change.fileName).fontWeight(.semibold)
                Text("\(repository.isEmpty ? session.name : repository) · \(file?.conflicts.count ?? 0) conflict\((file?.conflicts.count ?? 0) == 1 ? "" : "s")")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Open in Editor") { NSWorkspace.shared.open(url) }
            Button("Mark Resolved") { save() }
                .buttonStyle(.borderedProminent)
                .disabled(file.map { $0.resolved(choices) == nil } ?? true)
                .help("Write your choices to the file and stage it (git add)")
        }
        .controlSize(.small)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private enum Item {
        case text(String)
        case conflict(Int, ConflictFile.Conflict)
    }

    private func numberedSegments(_ file: ConflictFile) -> [Item] {
        var index = 0
        return file.segments.map { segment in
            switch segment {
            case .text(let text): return .text(text)
            case .conflict(let conflict):
                defer { index += 1 }
                return .conflict(index, conflict)
            }
        }
    }

    private func context(_ text: String) -> some View {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let shown = lines.count > 8 ? Array(lines.prefix(3)) + ["…"] + Array(lines.suffix(4)) : lines
        return Text(shown.joined(separator: "\n"))
            .font(.callout.monospaced())
            .foregroundStyle(.secondary)
            .textSelection(.enabled)
    }

    private func block(_ index: Int, _ conflict: ConflictFile.Conflict) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Conflict \(index + 1)").font(.subheadline.weight(.semibold))
                Spacer()
                Picker("", selection: Binding(get: { choices[index] }, set: { choices[index] = $0 })) {
                    Text("Yours").tag(ConflictFile.Choice?.some(.ours))
                    Text("Theirs").tag(ConflictFile.Choice?.some(.theirs))
                    Text("Both").tag(ConflictFile.Choice?.some(.both))
                }
                .pickerStyle(.segmented)
                .frame(width: 220)
            }
            HStack(alignment: .top, spacing: 10) {
                side("Yours (\(conflict.oursLabel.isEmpty ? "HEAD" : conflict.oursLabel))", conflict.ours, .blue,
                     chosen: choices[index] == .ours || choices[index] == .both)
                side("Theirs (\(conflict.theirsLabel))", conflict.theirs, .purple,
                     chosen: choices[index] == .theirs || choices[index] == .both)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).strokeBorder(choices[index] == nil ? Color.orange : Color.green.opacity(0.6)))
    }

    private func side(_ title: String, _ text: String, _ tint: Color, chosen: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(tint)
            Text(text.isEmpty ? "(nothing)" : text)
                .font(.callout.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 6).fill(tint.opacity(chosen ? 0.16 : 0.05)))
        }
        .frame(maxWidth: .infinity)
    }

    private func load() {
        guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) else {
            message = "GitFuse can't read this file as text. Resolve it in your editor."
            return
        }
        guard let parsed = ConflictFile.parse(text), !parsed.conflicts.isEmpty else {
            message = "No conflict markers left. If it looks right, stage it from the list."
            return
        }
        file = parsed
        choices = [:]
    }

    private func save() {
        guard let file, let text = file.resolved(choices) else { return }
        do {
            try Data(text.utf8).write(to: url, options: .atomic)
        } catch {
            message = "Couldn't write the file: \(error.localizedDescription)"
            return
        }
        session.markResolved(change.path, in: repository)
    }
}

extension ProjectSession {
    /// Stages a file whose conflicts were resolved (`git add`), which tells git it's resolved.
    func markResolved(_ path: String, in repository: String) {
        guard let runner = appModelRunner else { return }
        let stager = Stager(runner: runner, root: root, patchDirectory: paths.patchDirectory)
        Task {
            let result = await stager.stage([path], in: repository,
                                            action: ActionContext(ActionInfo(title: "Mark \((path as NSString).lastPathComponent) resolved"), recorder: log))
            if case .failure(let error) = result { await Alerts.showGitError(title: "Couldn't mark it resolved", error: error) }
            await refresh(repositories: [repository])
        }
    }
}

// MARK: - Stash

struct StashSheet: View {
    let session: ProjectSession
    let close: () -> Void
    @State private var message = ""
    @State private var includeUntracked = true
    @State private var selected: Set<String> = []
    @State private var stashes: [String: [StashEntry]] = [:]

    private var dirty: [String] {
        session.graph?.initialized.map(\.path).filter { session.status?.statuses[$0]?.isClean == false } ?? []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Stash").font(.title3.weight(.semibold))
            VStack(alignment: .leading, spacing: 8) {
                Text("Put changes aside").font(.subheadline.weight(.semibold))
                if dirty.isEmpty {
                    Text("Nothing to stash: every repository is clean.").foregroundStyle(.secondary)
                } else {
                    TextField("What were you doing? (e.g. WIP login)", text: $message).textFieldStyle(.roundedBorder)
                    Toggle("Include new (untracked) files", isOn: $includeUntracked).toggleStyle(.checkbox)
                    ForEach(dirty, id: \.self) { path in
                        Toggle("\(path.isEmpty ? session.name : path) · \(session.status?.statuses[path]?.changedPaths ?? 0) changed",
                               isOn: Binding(get: { selected.contains(path) },
                                             set: { if $0 { selected.insert(path) } else { selected.remove(path) } }))
                            .toggleStyle(.checkbox)
                    }
                    HStack {
                        Spacer()
                        Button(selected.count <= 1 ? "Stash…" : "Stash \(selected.count) Repos…") {
                            let plan = Stasher.stashPlan(dirty.filter(selected.contains), message: message.isEmpty ? "GitFuse stash" : message,
                                                         includeUntracked: includeUntracked, root: session.root, rootName: session.name)
                            open(plan, "Saves the changes in each repo's own stash and leaves the working files clean.")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(selected.isEmpty)
                    }
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                Text("Stashes").font(.subheadline.weight(.semibold))
                let all = stashes.sorted { $0.key < $1.key }.filter { !$0.value.isEmpty }
                if all.isEmpty { Text("No stashes.").foregroundStyle(.secondary) }
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(all, id: \.key) { path, entries in
                            Text(path.isEmpty ? session.name : path).font(.callout.weight(.semibold))
                            ForEach(entries) { entry in
                                HStack {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(entry.title).lineLimit(1)
                                        Text("\(entry.reference) · \(entry.date.formatted(.relative(presentation: .named)))")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Button("Apply") { open(Stasher.plan(.apply, entry, repository: path, root: session.root, name: name(path)), "Keeps the stash.") }
                                    Button("Pop") { open(Stasher.plan(.pop, entry, repository: path, root: session.root, name: name(path)), "Removes the stash once applied.") }
                                    Button("Drop…") { open(Stasher.plan(.drop, entry, repository: path, root: session.root, name: name(path)), "Deletes the stash.") }
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                }
                .frame(maxHeight: 220)
            }
            HStack {
                Spacer()
                Button("Close", action: close).keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 560)
        .onAppear { selected = Set(dirty) }
        .task { await loadStashes() }
    }

    private func name(_ path: String) -> String { path.isEmpty ? session.name : path }

    private func open(_ plan: Plan, _ summary: String) {
        close()
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            session.actionPlan = ActionPlan(plan: plan, summary: summary, session: session)
        }
    }

    private func loadStashes() async {
        guard let runner = session.appModelRunner, let graph = session.graph else { return }
        var result: [String: [StashEntry]] = [:]
        for node in graph.initialized {
            result[node.path] = await Stasher.list(repository: node.path, root: session.root, runner: runner,
                                                   action: ActionContext(.background("List stashes"), recorder: session.log))
        }
        stashes = result
    }
}
