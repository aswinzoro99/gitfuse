import GitFuseCore
import SwiftUI

/// The small sheets that ask for a name or a choice before an action's plan card: new branch, new tag, rename,
/// tracked branch, check out a tag or revision, edit the last message, reset to a commit.

/// Title, content and Cancel / Continue, the same for every sheet here.
private struct RefSheetFrame<Content: View>: View {
    let title: String
    var subtitle: String?
    var continueTitle = "Continue…"
    var canContinue = true
    var tint: Color = .accentColor
    let close: () -> Void
    let proceed: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                if let subtitle { Text(subtitle).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            content
            HStack {
                Text("Next: a plan card with the exact commands. Nothing runs yet.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                Button(continueTitle, action: proceed)
                    .buttonStyle(.borderedProminent)
                    .tint(tint)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canContinue)
            }
        }
        .padding(20)
        .frame(width: 500)
    }
}

/// git's rules for a branch or tag name, roughly (git has the final say and refuses a bad one).
private func isValidRefName(_ name: String) -> Bool {
    let trimmed = name.trimmingCharacters(in: .whitespaces)
    guard !trimmed.isEmpty, !trimmed.hasPrefix("-"), !trimmed.hasPrefix("/"), !trimmed.hasSuffix("/"), !trimmed.hasSuffix(".lock"),
          !trimmed.hasSuffix("."), !trimmed.contains(".."), !trimmed.contains("@{"), !trimmed.contains("//")
    else { return false }
    return !trimmed.contains { $0.isWhitespace || "~^:?*[\\".contains($0) || $0.asciiValue.map { $0 < 32 || $0 == 127 } == true }
}

@MainActor
private func loadBranches(_ session: ProjectSession, _ repository: String) async -> [BranchInfo] {
    guard let runner = session.appModelRunner else { return [] }
    return await BranchLoader.load(repository: repository, root: session.root, runner: runner,
                                   action: ActionContext(.background("Load branches of \(session.repositoryName(repository))"), recorder: session.log))
}

// MARK: - New branch

/// New branch: name, start point, switch to it, and optionally the same branch in submodules.
struct NewBranchSheet: View {
    let session: ProjectSession
    let repository: String
    let startPoint: String?
    let close: () -> Void
    @State private var branches: [BranchInfo] = []
    @State private var name = ""
    @State private var start = ""
    @State private var switchToIt = true
    @State private var alsoIn: Set<String> = []
    /// Android Studio's "Set tracking branch": only offered for a remote start point, off by default (VS Code never tracks).
    @State private var track = false

    var body: some View {
        let submodules = session.graph?.depthFirst.filter { $0.isInitialized && $0.path != repository
            && (repository.isEmpty || $0.path.hasPrefix(repository + "/")) }.map(\.path) ?? []
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let exists = branches.contains { $0.kind == .local && $0.name == trimmed }
        RefSheetFrame(title: "New branch in \(session.repositoryName(repository))", canContinue: isValidRefName(name) && !exists,
                      close: close, proceed: {
            let action = BranchAction.create(name: trimmed, startPoint: start.isEmpty ? nil : start, switchToIt: switchToIt,
                                             alsoIn: submodules.filter(alsoIn.contains), track: startsFromRemote && track)
            session.present(action, in: repository)
        }) {
            TextField("Name", text: $name, prompt: Text("feature/name"))
                .textFieldStyle(.roundedBorder)
            if exists { Label("\(trimmed) already exists.", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange) }
            Picker("Start from", selection: $start) {
                Text("Current commit (HEAD)").tag("")
                if let startPoint, !branches.contains(where: { $0.name == startPoint }) {
                    Text(BranchAction.short(startPoint)).tag(startPoint)
                }
                ForEach(branches) { branch in Text(branch.name).tag(branch.name) }
            }
            Toggle("Switch to it", isOn: $switchToIt)
            if startsFromRemote {
                Toggle("Track \(start)", isOn: $track)
                Text(track ? "Pull and push of \(trimmed.isEmpty ? "the new branch" : trimmed) will go to \(start), and GitFuse counts commits ahead and behind against it."
                     : "Off (like VS Code): the branch gets its own remote branch the first time you push it.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !submodules.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Also create it (at their current commit) in:").font(.callout).foregroundStyle(.secondary)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(submodules, id: \.self) { path in
                                Toggle(path, isOn: Binding(get: { alsoIn.contains(path) },
                                                           set: { if $0 { alsoIn.insert(path) } else { alsoIn.remove(path) } }))
                                    .toggleStyle(.checkbox)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 180)
                }
            }
        }
        .onAppear { start = startPoint ?? "" }
        .task { branches = await loadBranches(session, repository) }
    }

    private var startsFromRemote: Bool {
        branches.contains { $0.kind == .remote && $0.name == start }
    }
}

// MARK: - New tag

struct NewTagSheet: View {
    let session: ProjectSession
    let repository: String
    let commit: String
    let label: String
    let close: () -> Void
    @State private var name = ""
    @State private var message = ""
    @State private var push = false
    @State private var remote: String?
    @State private var existing: Set<String> = []

    var body: some View {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        RefSheetFrame(title: "New tag on \(label)", subtitle: "A tag is a permanent name for a commit, usually a release (v1.4.0).",
                      canContinue: isValidRefName(name) && !existing.contains(trimmed), close: close, proceed: {
            session.present(.createTag(name: trimmed, commit: commit, label: label, message: message.isEmpty ? nil : message,
                                       pushTo: push ? remote : nil), in: repository)
        }) {
            TextField("Name", text: $name, prompt: Text("v1.0.0")).textFieldStyle(.roundedBorder)
            if existing.contains(trimmed) {
                Label("A tag named \(trimmed) already exists.", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            }
            TextField("Message (optional)", text: $message, prompt: Text("Message (optional): makes an annotated tag with your name and the date"),
                      axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(2...5)
            if let remote {
                Toggle("Push the tag to \(remote) too", isOn: $push)
            }
        }
        .task {
            guard let runner = session.appModelRunner else { return }
            let context = ActionContext(.background("Load tags of \(session.repositoryName(repository))"), recorder: session.log)
            existing = Set(await TagLoader.load(repository: repository, root: session.root, runner: runner, action: context).map(\.name))
            remote = ProjectSession.defaultRemote(await loadBranches(session, repository))
        }
    }
}

// MARK: - Rename

struct RenameBranchSheet: View {
    let session: ProjectSession
    let repository: String
    let branch: String
    let close: () -> Void
    @State private var name = ""
    @State private var existing: Set<String> = []

    var body: some View {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        RefSheetFrame(title: "Rename \(branch)", subtitle: "Only the local branch is renamed. A branch on the remote keeps its name.",
                      canContinue: isValidRefName(name) && trimmed != branch && !existing.contains(trimmed), close: close, proceed: {
            session.present(.rename(branch: branch, to: trimmed), in: repository)
        }) {
            TextField("New name", text: $name).textFieldStyle(.roundedBorder)
            if existing.contains(trimmed), trimmed != branch {
                Label("\(trimmed) already exists.", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            }
        }
        .onAppear { name = branch }
        .task { existing = Set(await loadBranches(session, repository).filter { $0.kind == .local }.map(\.name)) }
    }
}

// MARK: - Tracked branch

struct TrackingSheet: View {
    let session: ProjectSession
    let repository: String
    let branch: BranchInfo
    let close: () -> Void
    @State private var remotes: [BranchInfo] = []
    @State private var choice = ""

    var body: some View {
        RefSheetFrame(title: "Tracked branch for \(branch.name)",
                      subtitle: "The remote branch \(branch.name) pulls from and pushes to. GitFuse counts commits ahead and behind against it.",
                      canContinue: choice != (branch.upstream ?? ""), close: close, proceed: {
            session.present(.setUpstream(branch: branch.name, upstream: choice.isEmpty ? nil : choice), in: repository)
        }) {
            Picker("Tracks", selection: $choice) {
                Text("Nothing (stop tracking)").tag("")
                ForEach(remotes) { remote in Text(remote.name).tag(remote.name) }
            }
            if remotes.isEmpty {
                Text("No remote branches yet: fetch, or push \(branch.name) as a new branch first.").font(.callout).foregroundStyle(.secondary)
            }
        }
        .onAppear { choice = branch.upstream ?? "" }
        .task { remotes = await loadBranches(session, repository).filter { $0.kind == .remote } }
    }
}

// MARK: - Check out a tag or revision

/// Android Studio's "Checkout Tag or Revision": anything git understands (hash, tag, branch, HEAD~2). Defaults to a new
/// branch there, so commits made afterwards are safe; looking around on a detached HEAD is the other choice.
struct CheckoutRevisionSheet: View {
    let session: ProjectSession
    let repository: String
    let initialRevision: String
    let close: () -> Void
    @State private var revision = ""
    @State private var resolved: RevisionResolver.Resolved?
    @State private var isResolving = false
    @State private var detached = false
    @State private var branchName = ""
    @State private var existing: Set<String> = []

    var body: some View {
        let typed = revision.trimmingCharacters(in: .whitespaces)
        let branch = branchName.trimmingCharacters(in: .whitespaces)
        let branchOK = detached || (isValidRefName(branchName) && !existing.contains(branch))
        RefSheetFrame(title: "Check out a tag or revision in \(session.repositoryName(repository))",
                      continueTitle: detached ? "Check Out…" : "Create Branch…", canContinue: resolved != nil && branchOK,
                      close: close, proceed: {
            guard let resolved else { return }
            let label = typed.count == 40 ? "\(BranchAction.short(typed)) “\(resolved.subject)”" : typed
            if detached {
                session.present(.checkoutRevision(revision: typed, label: label), in: repository)
            } else {
                session.present(.create(name: branch, startPoint: typed, switchToIt: true, alsoIn: []), in: repository)
            }
        }) {
            TextField("Revision", text: $revision, prompt: Text("a hash, tag or branch, e.g. v1.2.0 or HEAD~2"))
                .textFieldStyle(.roundedBorder)
                .font(.body.monospaced())
            HStack(spacing: 6) {
                if isResolving {
                    ProgressView().controlSize(.small)
                } else if let resolved {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text(BranchAction.short(resolved.hash)).font(.caption.monospaced())
                    Text(resolved.subject).lineLimit(1)
                } else if !typed.isEmpty {
                    Image(systemName: "questionmark.circle").foregroundStyle(.orange)
                    Text("git doesn't know “\(typed)” in \(session.repositoryName(repository)). Fetch first if it's new.")
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(minHeight: 18)
            Picker("", selection: $detached) {
                Text("Create a branch there (recommended)").tag(false)
                Text("Just look around (detached HEAD)").tag(true)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            if detached {
                Text("You won't be on a branch. Commits made like that belong to no branch and are easy to lose; GitFuse warns you before committing. Switch back to a branch when you're done.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                TextField("Branch name", text: $branchName, prompt: Text("new branch name"))
                    .textFieldStyle(.roundedBorder)
                if existing.contains(branch) {
                    Label("\(branch) already exists.", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                }
            }
        }
        .onAppear { revision = initialRevision }
        .task { existing = Set(await loadBranches(session, repository).filter { $0.kind == .local }.map(\.name)) }
        .task(id: typed) {
            resolved = nil
            guard !typed.isEmpty, let runner = session.appModelRunner else { return }
            isResolving = true
            defer { isResolving = false }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            resolved = await RevisionResolver.resolve(typed, repository: repository, root: session.root, runner: runner,
                                                      action: ActionContext(.background("Look up \(typed)"), recorder: session.log))
        }
    }
}

// MARK: - Edit the last commit's message

struct EditMessageSheet: View {
    let session: ProjectSession
    let repository: String
    let original: String
    let close: () -> Void
    @State private var message = ""

    var body: some View {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        RefSheetFrame(title: "Edit the last commit's message",
                      subtitle: "In \(session.repositoryName(repository)). Only the message changes; staged changes stay staged. The commit isn't pushed yet, so this is safe.",
                      canContinue: !trimmed.isEmpty && trimmed != original.trimmingCharacters(in: .whitespacesAndNewlines),
                      close: close, proceed: { session.present(.editMessage(message: trimmed), in: repository) }) {
            TextEditor(text: $message)
                .font(.body)
                .frame(height: 140)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)))
        }
        .onAppear { message = original.trimmingCharacters(in: .whitespacesAndNewlines) }
    }
}

// MARK: - Reset to a commit

struct ResetSheet: View {
    let session: ProjectSession
    let repository: String
    let commit: String
    let label: String
    let close: () -> Void
    @State private var mode = ResetMode.mixed
    @State private var removed: [CommitSummary] = []
    @State private var hasMore = false

    var body: some View {
        let branch = session.status?.statuses[repository]?.branch ?? "HEAD"
        RefSheetFrame(title: "Reset \(branch) to \(label)",
                      subtitle: removed.isEmpty ? nil
                          : "Takes \(removed.count)\(hasMore ? "+" : "") commit\(removed.count == 1 ? "" : "s") off \(branch). None of them is pushed. GitFuse saves an undo point first.",
                      tint: mode == .hard ? .red : .accentColor, close: close, proceed: {
            session.present(.reset(commit: commit, label: label, mode: mode), in: repository)
        }) {
            if !removed.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(removed.prefix(6)) { commit in
                        HStack(spacing: 6) {
                            Text(commit.shortHash).font(.caption.monospaced()).foregroundStyle(.secondary)
                            Text(commit.subject).lineLimit(1)
                        }
                        .font(.callout)
                    }
                    if removed.count > 6 || hasMore { Text("…and more").font(.caption).foregroundStyle(.secondary) }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05)))
            }
            Text("What happens to those commits' changes?").font(.callout.weight(.semibold))
            Picker("", selection: $mode) {
                ForEach(ResetMode.allCases, id: \.self) { mode in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(Self.title(mode))
                        Text(Self.detail(mode)).font(.caption).foregroundStyle(mode == .hard ? .red : .secondary)
                    }
                    .tag(mode)
                }
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
        }
        .task {
            guard let runner = session.appModelRunner else { return }
            if case .success(let loaded) = await CommitSummaryLoader.load("\(commit)..HEAD", in: repository, root: session.root, runner: runner,
                                                                          limit: 50, action: ActionContext(.background("Commits after \(BranchAction.short(commit))"), recorder: session.log)) {
                removed = loaded.commits
                hasMore = loaded.hasMore
            }
        }
    }

    static func title(_ mode: ResetMode) -> String {
        switch mode {
        case .soft: "Keep them, staged (--soft)"
        case .mixed: "Keep them in my files, unstaged (--mixed)"
        case .keep: "Throw them away, keep my uncommitted edits (--keep)"
        case .hard: "Throw everything away (--hard)"
        }
    }

    static func detail(_ mode: ResetMode) -> String {
        switch mode {
        case .soft: "Ready to commit again, e.g. as one commit."
        case .mixed: "Nothing is lost; review and stage again. git's default."
        case .keep: "git refuses if your edits touch the same files."
        case .hard: "Also discards every uncommitted change in this repository. Needs an extra confirmation."
        }
    }
}
