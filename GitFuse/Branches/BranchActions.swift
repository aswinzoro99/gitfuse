import AppKit
import GitFuseCore
import SwiftUI

/// Branch, tag and commit actions shared by the Branches view, History and the toolbar's branch popup: the same
/// menu items everywhere, and each one opens a plan card (or first a small sheet asking for a name or a mode).

// MARK: - Texts

extension BranchAction {
    /// One sentence under the plan card's title.
    var summary: String {
        switch self {
        case .merge: "Keeps both histories; adds a merge commit unless it's a fast-forward."
        case .rebase(let onto): "Puts your commits on top of \(onto), rewriting them. Only for commits you haven't pushed."
        case .fastForward(let to): "Moves the current branch to \(to). Only possible if it's strictly behind."
        case .switchAndMerge(_, let target): "Switches to \(target), then merges."
        case .push(let branch, let remote, _, let setUpstream): "Sends \(branch) to \(remote)\(setUpstream ? " and tracks it" : ""). Never forced."
        case .update(let branch, let from, _): "Fast-forwards \(branch) to \(from). Refuses if they've diverged."
        case .cherryPick(_, let subject, _): "Copies “\(subject)” onto the current branch as a new commit."
        case .switchTo(let branch): "Makes \(branch) the current branch."
        case .checkoutRemote(let remoteBranch, let localName): "Creates \(localName) from \(remoteBranch) and switches to it."
        case .create(let name, let start, _, let alsoIn, _):
            alsoIn.isEmpty ? "Creates \(name)\(start.map { " at \(Self.short($0))" } ?? "")."
                : "Creates \(name) here and in \(alsoIn.count) submodule\(alsoIn.count == 1 ? "" : "s")."
        case .delete(let branch, _): "Removes the local branch \(branch). Its remote branch (if any) stays."
        case .bumpSubmodule(let submodule, _, let parent): "Moves \(submodule) to the newest commit on its remote and stages it in \(parent.isEmpty ? "the parent" : parent)."
        case .revert(_, let subject, _): "Adds a new commit that undoes “\(subject)”. Nothing is rewritten, so this is the safe way to undo a pushed commit."
        case .checkoutRevision(_, let label): "Shows the project as it was at \(label). You're not on a branch until you switch back or create one."
        case .reset(_, let label, let mode):
            switch mode {
            case .soft: "Moves the branch back to \(label). The changes of the commits taken off come back staged."
            case .mixed: "Moves the branch back to \(label). The changes of the commits taken off stay in your files, so nothing is lost."
            case .keep: "Moves the branch back to \(label) and throws away the commits' changes. Your uncommitted edits stay."
            case .hard: "Moves the branch back to \(label) and throws away the commits' changes and every uncommitted change."
            }
        case .undoCommit: "Takes the last commit off the branch. Its changes come back staged, so you can fix them and commit again."
        case .editMessage: "Replaces the last commit's message. The files don't change; the commit gets a new hash."
        case .amend: "Folds what's staged into the last commit and gives it this message. It isn't pushed yet, so this is safe."
        case .pushUpTo(let commit, let remote, let remoteBranch): "Sends \(remoteBranch)'s commits up to \(Self.short(commit)) to \(remote). Newer commits stay on your Mac."
        case .savePatch: "Writes the commit as a .patch file you can send to someone."
        case .rename(let branch, let to): "Renames \(branch) to \(to). The remote branch, if any, keeps its old name."
        case .setUpstream(let branch, let upstream):
            upstream.map { "\(branch) will pull from and push to \($0)." } ?? "\(branch) won't track a remote branch anymore."
        case .checkoutAndRebase(let branch, let onto): "Switches to \(branch), then puts its commits on top of \(onto), rewriting them. Only for commits you haven't pushed."
        case .deleteRemoteBranch(let remote, let branch): "Deletes \(branch) on \(remote) for everyone. Your local branch (if any) stays."
        case .createTag(let name, _, let label, let message, let pushTo):
            "Names \(label) “\(name)”\((message ?? "").isEmpty ? "" : " with your message")\(pushTo.map { " and sends the tag to \($0)" } ?? "")."
        case .deleteTag(let name): "Removes the local tag \(name). The commit isn't touched."
        case .pushTag(let name, let remote): "Sends the tag \(name) to \(remote) so teammates get it."
        case .deleteRemoteTag(let name, let remote): "Deletes the tag \(name) on \(remote) for everyone. Your local tag stays."
        }
    }

    /// The short title in a drop menu.
    var menuTitle: String {
        switch self {
        case .merge(let source): "Merge \(source) into the current branch"
        case .rebase(let onto): "Rebase the current branch onto \(onto)"
        case .fastForward(let to): "Fast-forward to \(to)"
        case .switchAndMerge(let source, let target): "Checkout \(target) and merge \(source)"
        case .push(let branch, let remote, let remoteBranch, _): "Push \(branch) to \(remote)/\(remoteBranch)"
        case .update(let branch, let from, _): "Update \(branch) from \(from)"
        case .cherryPick(let commit, _, _): "Cherry-pick \(Self.short(commit))"
        default: BranchPlanner.plan(self, repository: "", root: URL(filePath: "/"), repositoryName: "").title
            .replacingOccurrences(of: " · ", with: "")
        }
    }

    /// Commit hashes shortened; branch and tag names as they are.
    static func short(_ revision: String) -> String {
        revision.count == 40 && revision.allSatisfy(\.isHexDigit) ? String(revision.prefix(7)) : revision
    }
}

// MARK: - Ahead / behind

extension BranchInfo {
    /// Whether it tracks a remote branch with another name (feat/change tracking origin/main).
    var tracksDifferentName: Bool {
        guard let upstream, let slash = upstream.firstIndex(of: "/") else { return false }
        return upstream[upstream.index(after: slash)...] != name
    }

    /// What to push and pull, only the non-zero parts (like git's "[origin/main: ahead 2, behind 7]"), with the
    /// tracked branch when its name differs: "↓7 vs origin/main". nil when in step, untracked or unknown.
    var syncLabel: String? {
        guard kind == .local, let upstream, let ahead, let behind, ahead + behind > 0 else { return nil }
        let counts = [ahead > 0 ? "↑\(ahead)" : nil, behind > 0 ? "↓\(behind)" : nil].compactMap { $0 }.joined(separator: " ")
        return tracksDifferentName ? "\(counts) vs \(upstream)" : counts
    }

    /// The tooltip: what the arrows are compared with, in words.
    var syncHelp: String {
        guard kind == .local else { return name }
        guard let upstream else { return "\(name) doesn't track a remote branch (it isn't pushed, or was pushed without -u)." }
        guard let ahead, let behind else { return "\(name) tracks \(upstream), which no longer exists on the remote." }
        return "\(name) tracks \(upstream): \(ahead) commit\(ahead == 1 ? "" : "s") to push (↑), \(behind) to pull (↓). Same as git branch -vv."
            + (tracksDifferentName ? " It tracks a branch with another name: Tracked Branch… changes that." : "")
    }
}

// MARK: - Sheets

/// The small sheets some actions need before their plan card.
enum RefSheet: Identifiable {
    case newBranch(repository: String, startPoint: String?)
    case newTag(repository: String, commit: String, label: String)
    case rename(repository: String, branch: String)
    case tracking(repository: String, branch: BranchInfo)
    case checkoutRevision(repository: String, revision: String)
    case editMessage(repository: String, message: String)
    case reset(repository: String, commit: String, label: String)
    case compare(repository: String, target: RefComparison.Target, title: String)
    case rebase(repository: String, range: InteractiveRebase.Range, preset: RebasePreset?)

    var id: String {
        switch self {
        case .newBranch(let repository, let start): "newBranch|\(repository)|\(start ?? "")"
        case .newTag(let repository, let commit, _): "newTag|\(repository)|\(commit)"
        case .rename(let repository, let branch): "rename|\(repository)|\(branch)"
        case .tracking(let repository, let branch): "tracking|\(repository)|\(branch.id)"
        case .checkoutRevision(let repository, let revision): "checkout|\(repository)|\(revision)"
        case .editMessage(let repository, _): "edit|\(repository)"
        case .reset(let repository, let commit, _): "reset|\(repository)|\(commit)"
        case .compare(let repository, let target, _): "compare|\(repository)|\(target)"
        case .rebase(let repository, let range, _): "rebase|\(repository)|\(range.items.first?.hash ?? "")"
        }
    }
}

struct RefSheetView: View {
    let sheet: RefSheet
    let session: ProjectSession
    let close: () -> Void

    var body: some View {
        switch sheet {
        case .newBranch(let repository, let startPoint):
            NewBranchSheet(session: session, repository: repository, startPoint: startPoint, close: close)
        case .newTag(let repository, let commit, let label):
            NewTagSheet(session: session, repository: repository, commit: commit, label: label, close: close)
        case .rename(let repository, let branch):
            RenameBranchSheet(session: session, repository: repository, branch: branch, close: close)
        case .tracking(let repository, let branch):
            TrackingSheet(session: session, repository: repository, branch: branch, close: close)
        case .checkoutRevision(let repository, let revision):
            CheckoutRevisionSheet(session: session, repository: repository, initialRevision: revision, close: close)
        case .editMessage(let repository, let message):
            EditMessageSheet(session: session, repository: repository, original: message, close: close)
        case .reset(let repository, let commit, let label):
            ResetSheet(session: session, repository: repository, commit: commit, label: label, close: close)
        case .compare(let repository, let target, let title):
            ComparisonSheet(session: session, repository: repository, target: target, title: title, close: close)
        case .rebase(let repository, let range, let preset):
            InteractiveRebaseSheet(session: session, repository: repository, range: range, preset: preset, close: close)
        }
    }
}

// MARK: - Presenting

extension ProjectSession {
    func repositoryName(_ repository: String) -> String { repository.isEmpty ? name : repository }

    /// Opens the action's plan card (with GitFuse's prediction once it's known). Nothing runs until Run.
    func present(_ action: BranchAction, in repository: String, notes extra: [String] = [],
                 onFinish: (@MainActor (PlanRunSummary) -> Void)? = nil) {
        // Simple local actions run straight away with a toast (the command and Undo), like other git clients.
        if onFinish == nil, extra.isEmpty, isQuick(action) {
            if refSheet != nil { refSheet = nil }
            showsBranchPopover = false
            runQuick(action, in: repository)
            return
        }
        let plan = BranchPlanner.plan(action, repository: repository, root: root, repositoryName: repositoryName(repository))
        let model = ActionPlan(plan: plan, summary: action.summary, notes: extra + notes(for: action, in: repository), session: self)
        model.onFinish = onFinish
        if case .delete(let branch, false) = action {
            model.alternative = ("Delete Anyway…", { [weak self] in
                guard let self else { return }
                let force = BranchPlanner.plan(.delete(branch: branch, force: true), repository: repository, root: root,
                                               repositoryName: repositoryName(repository))
                show(ActionPlan(plan: force, summary: "git refused because \(branch) has commits that aren't merged anywhere. "
                                    + "Deleting it anyway can lose them.", session: self))
            })
        }
        show(model)
        Task {
            guard let runner = appModelRunner else { return }
            model.prediction = await BranchPlanner.predict(action, repository: repository, root: root, runner: runner,
                                                           context: ActionContext(.background("Predict \(plan.title)"), recorder: log))
        }
    }

    /// Shows a plan card, closing whatever sheet is open first (two sheets can't be open at once).
    func show(_ model: ActionPlan) {
        guard refSheet != nil || actionPlan != nil else {
            actionPlan = model
            return
        }
        refSheet = nil
        actionPlan = nil
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            actionPlan = model
        }
    }

    /// Opens a sheet (closing the branch popup or another sheet first).
    func show(_ sheet: RefSheet) {
        showsBranchPopover = false
        guard refSheet != nil || actionPlan != nil else {
            refSheet = sheet
            return
        }
        refSheet = nil
        actionPlan = nil
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            refSheet = sheet
        }
    }

    private func notes(for action: BranchAction, in repository: String) -> [String] {
        var notes: [String] = []
        let status = status?.statuses[repository]
        let name = repositoryName(repository)
        if status?.isClean == false {
            switch action {
            case .reset(_, _, .hard):
                notes.append("\(name) has uncommitted changes: they'll be thrown away too.")
            case .switchTo, .switchAndMerge, .checkoutRemote, .merge, .rebase, .cherryPick, .revert, .checkoutRevision,
                 .checkoutAndRebase, .reset(_, _, .keep):
                notes.append("You have uncommitted changes. git keeps them if they don't clash, and refuses otherwise (nothing is lost).")
            default:
                break
            }
        }
        if status?.isDetached == true {
            switch action {
            case .cherryPick, .revert, .merge:
                notes.append("\(name) is on a detached HEAD: the new commit won't be on any branch. Create a branch first to keep it safe.")
            default:
                break
            }
        }
        let hasSubmodules = !(graph?[repository]?.children.isEmpty ?? true)
        if hasSubmodules {
            switch action {
            case .switchTo, .switchAndMerge, .checkoutRemote, .merge, .rebase, .cherryPick, .revert, .checkoutRevision,
                 .checkoutAndRebase, .reset(_, _, .keep), .reset(_, _, .hard), .update(_, _, true), .fastForward:
                notes.append("Submodules stay where they are. If this changes the commits they're recorded at, use Update Submodules (⌃⌘J) afterwards.")
            default:
                break
            }
        }
        return notes
    }

    // MARK: Rewriting (only unpushed commits)

    /// Runs `then` when none of the commits after `base` (up to HEAD) is on a remote. Otherwise explains why GitFuse
    /// won't rewrite them, and offers `revert` (a new commit that undoes the change) where that makes sense.
    func ifNotPushed(after base: String?, in repository: String, what: String, revert: BranchAction? = nil,
                     then proceed: @escaping @MainActor () -> Void) {
        guard let runner = appModelRunner else { return }
        showsBranchPopover = false
        Task {
            let pushed = await HistoryRewriteCheck.pushedCommits(
                after: base, repository: repository, root: root, runner: runner,
                action: ActionContext(.background("Check whether the commits are pushed"), recorder: log))
            guard let pushed, pushed > 0 else {
                proceed()
                return
            }
            let alert = NSAlert()
            alert.messageText = pushed == 1 ? "That commit is already pushed" : "\(pushed) of those commits are already pushed"
            alert.informativeText = "\(what) would rewrite history that teammates may already have, and the next push would need force. "
                + "GitFuse only rewrites commits that are still only on your Mac."
                + (revert == nil ? "\n\nTo undo a pushed commit, right-click it in History and choose Revert Commit: that adds a new commit and is safe to push." :
                    "\n\nRevert adds a new commit that undoes the changes instead. That's safe to push.")
            if revert != nil {
                alert.addButton(withTitle: "Revert Instead…")
                alert.addButton(withTitle: "Cancel")
            } else {
                alert.addButton(withTitle: "OK")
            }
            // Attached to the project's window, like other questions about it.
            if let window = AppModel.shared.router.window(for: id) {
                alert.beginSheetModal(for: window) { response in
                    if response == .alertFirstButtonReturn, let revert { self.present(revert, in: repository) }
                }
            } else if alert.runModal() == .alertFirstButtonReturn, let revert {
                present(revert, in: repository)
            }
        }
    }

    func beginReset(to commit: String, label: String, in repository: String) {
        ifNotPushed(after: commit, in: repository, what: "Resetting to \(label)") { [weak self] in
            self?.show(.reset(repository: repository, commit: commit, label: label))
        }
    }

    func beginUndoCommit(_ commit: HistoryCommit, in repository: String) {
        ifNotPushed(after: commit.parents.first, in: repository, what: "Undoing “\(commit.subject)”",
                    revert: .revert(commit: commit.hash, subject: commit.subject, isMerge: commit.isMerge)) { [weak self] in
            self?.present(.undoCommit(subject: commit.subject), in: repository)
        }
    }

    func beginEditMessage(in repository: String, parent: String?) {
        guard let runner = appModelRunner else { return }
        ifNotPushed(after: parent, in: repository, what: "Changing the message") { [weak self] in
            guard let self else { return }
            Task {
                let message = await HistoryLoader.message(of: "HEAD", repository: repository, root: self.root, runner: runner,
                                                          action: ActionContext(.background("Read the last commit's message"), recorder: self.log))
                self.show(.editMessage(repository: repository, message: message ?? ""))
            }
        }
    }

    /// Picks a folder, then shows the plan that saves the patch there (and reveals it when done).
    func beginSavePatch(_ commit: HistoryCommit, in repository: String) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Save Patch Here"
        panel.message = "Choose where to save “\(commit.subject)” as a .patch file."
        panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        present(.savePatch(commit: commit.hash, folder: folder.path), in: repository) { result in
            if result.succeeded { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
        }
    }

    /// History for a branch, tag or file, in its repository.
    func showHistory(of revisions: HistoryQuery.Revisions? = nil, path: String? = nil, in repository: String) {
        showsBranchPopover = false
        selection = repository.isEmpty && actionScope == nil ? selection : .repository(repository)
        var filter = HistoryFilter()
        filter.repository = repository
        if let revisions { filter.revisions = revisions }
        if let path { filter.paths = [path] }
        historyFilter = filter
        requestedMode = .history
    }

    /// The remote to push tags to: origin when there is one.
    static func defaultRemote(_ branches: [BranchInfo]) -> String? {
        let remotes = Set(branches.compactMap(\.remoteName))
        return remotes.contains("origin") ? "origin" : remotes.sorted().first
    }
}

// MARK: - Menus

/// Everything you can do with a branch (right-click in Branches and History, the branch popup).
struct BranchMenuItems: View {
    let branch: BranchInfo
    let branches: [BranchInfo]
    let repository: String
    let session: ProjectSession
    /// Hidden where it would show what's already shown (History filtered to this branch).
    var showsHistoryItem = true

    var body: some View {
        let head = branches.first(where: \.isHead)
        let headName = head?.name ?? "HEAD"
        if branch.kind == .local, !branch.isHead {
            Button("Checkout") { act(.switchTo(branch: branch.name)) }
        }
        if branch.kind == .remote, let local = branch.nameOnRemote {
            if branches.contains(where: { $0.kind == .local && $0.name == local }) {
                Button("Update \(local) from \(branch.name)") {
                    act(.update(branch: local, from: branch.name, isCurrent: head?.name == local))
                }
            } else {
                Button("Checkout as \(local)") { act(.checkoutRemote(remoteBranch: branch.name, localName: local)) }
            }
        }
        Button("New Branch from \(branch.name)…") { session.show(.newBranch(repository: repository, startPoint: branch.name)) }
        if let head, branch.kind == .local, !branch.isHead {
            Button("Checkout and Rebase onto \(head.name)") { act(.checkoutAndRebase(branch: branch.name, onto: head.name)) }
        }
        if !branch.isHead {
            Divider()
            Button("Compare with \(headName)") {
                session.show(.compare(repository: repository, target: .revisions(base: "HEAD", other: branch.name),
                                      title: "\(branch.name) compared with \(headName)"))
            }
            Button("Show Diff with Working Tree") {
                session.show(.compare(repository: repository, target: .workingTree(revision: branch.name),
                                      title: "Your files compared with \(branch.name)"))
            }
        }
        if let head, !branch.isHead {
            Divider()
            Button("Merge \(branch.name) into \(head.name)") { act(.merge(source: branch.name)) }
            Button("Rebase \(head.name) onto \(branch.name)") { act(.rebase(onto: branch.name)) }
        }
        if branch.kind == .local {
            Divider()
            if let upstream = branch.upstream, (branch.ahead ?? 0) > 0 || branch.isHead {
                Button("Push to \(upstream)") {
                    let remote = upstream.split(separator: "/").first.map(String.init) ?? "origin"
                    act(.push(branch: branch.name, remote: remote, remoteBranch: String(upstream.dropFirst(remote.count + 1)), setUpstream: false))
                }
            } else if branch.upstream == nil, let remote = ProjectSession.defaultRemote(branches) {
                Button("Push as New Branch to \(remote)") { act(.push(branch: branch.name, remote: remote, remoteBranch: branch.name, setUpstream: true)) }
            }
            if let upstream = branch.upstream, (branch.behind ?? 0) > 0 {
                Button("Update from \(upstream)") { act(.update(branch: branch.name, from: upstream, isCurrent: branch.isHead)) }
            }
            Button("Rename…") { session.show(.rename(repository: repository, branch: branch.name)) }
            Button(branch.upstream.map { "Tracked Branch: \($0)…" } ?? "Track a Remote Branch…") {
                session.show(.tracking(repository: repository, branch: branch))
            }
        }
        if showsHistoryItem {
            Button("Show History of \(branch.name)") { session.showHistory(of: .ref(branch.name), in: repository) }
        }
        Divider()
        if branch.kind == .local, !branch.isHead {
            Button("Delete \(branch.name)…", role: .destructive) { act(.delete(branch: branch.name, force: false)) }
        }
        if branch.kind == .remote, let remote = branch.remoteName, let name = branch.nameOnRemote {
            Button("Delete \(name) on \(remote)…", role: .destructive) { act(.deleteRemoteBranch(remote: remote, branch: name)) }
        }
        Button("Copy Name") { Pasteboard.copy(branch.name) }
    }

    private func act(_ action: BranchAction) {
        session.showsBranchPopover = false
        session.present(action, in: repository)
    }
}

/// Everything you can do with a tag.
struct TagMenuItems: View {
    let tag: TagInfo
    let remote: String?
    let repository: String
    let session: ProjectSession
    var showsHistoryItem = true

    var body: some View {
        Button("Checkout \(tag.name)…") { session.show(.checkoutRevision(repository: repository, revision: tag.name)) }
        Button("New Branch from \(tag.name)…") { session.show(.newBranch(repository: repository, startPoint: tag.name)) }
        Divider()
        Button("Compare with HEAD") {
            session.show(.compare(repository: repository, target: .revisions(base: "HEAD", other: tag.name),
                                  title: "\(tag.name) compared with HEAD"))
        }
        Button("Show Diff with Working Tree") {
            session.show(.compare(repository: repository, target: .workingTree(revision: tag.name), title: "Your files compared with \(tag.name)"))
        }
        if showsHistoryItem {
            Button("Show History of \(tag.name)") { session.showHistory(of: .ref(tag.name), in: repository) }
        }
        Divider()
        if let remote {
            Button("Push \(tag.name) to \(remote)") { act(.pushTag(name: tag.name, remote: remote)) }
        }
        Button("Delete Tag \(tag.name)…", role: .destructive) { act(.deleteTag(name: tag.name)) }
        if let remote {
            Button("Delete \(tag.name) on \(remote)…", role: .destructive) { act(.deleteRemoteTag(name: tag.name, remote: remote)) }
        }
        Button("Copy Name") { Pasteboard.copy(tag.name) }
    }

    private func act(_ action: BranchAction) {
        session.showsBranchPopover = false
        session.present(action, in: repository)
    }
}

/// Everything you can do with a commit in History (Android Studio's Git Log menu, minus interactive rebase).
struct CommitMenuItems: View {
    let commit: HistoryCommit
    let repository: String
    let marks: HistoryMarks
    let session: ProjectSession

    var body: some View {
        let status = session.status?.statuses[repository]
        let branch = status?.branch
        let onHead = marks.onHead.contains(commit.hash)
        let isHead = marks.head == commit.hash
        Button("Copy Hash") { Pasteboard.copy(commit.hash) }
        Button("Copy Subject") { Pasteboard.copy(commit.subject) }
        Divider()
        if !onHead {
            Button("Cherry-Pick onto \(branch ?? "HEAD")") {
                session.present(.cherryPick(commit: commit.hash, subject: commit.subject, isMerge: commit.isMerge), in: repository)
            }
        } else {
            Button("Revert Commit") {
                session.present(.revert(commit: commit.hash, subject: commit.subject, isMerge: commit.isMerge), in: repository)
            }
        }
        Button("Checkout Revision…") { session.show(.checkoutRevision(repository: repository, revision: commit.hash)) }
        Button("Show Diff with Working Tree") {
            session.show(.compare(repository: repository, target: .workingTree(revision: commit.hash),
                                  title: "Your files compared with \(commit.shortHash) “\(commit.subject)”"))
        }
        if onHead {
            Divider()
            if !isHead {
                Button("Reset \(branch ?? "HEAD") to Here…") {
                    session.beginReset(to: commit.hash, label: "\(commit.shortHash) “\(commit.subject)”", in: repository)
                }
            }
            if isHead, !commit.isMerge, !commit.parents.isEmpty {
                Button("Undo Commit…") { session.beginUndoCommit(commit, in: repository) }
            }
            if isHead {
                Button("Edit Commit Message…") { session.beginEditMessage(in: repository, parent: commit.parents.first) }
            }
            // Older unpushed commits: through an interactive rebase (the editor opens with this commit set up).
            if marks.unpushed.contains(commit.hash), !commit.isMerge {
                if !isHead {
                    Button("Edit Commit Message…") {
                        session.beginInteractiveRebase(from: commit.hash, in: repository, preset: .reword(hash: commit.hash))
                    }
                }
                if let parent = commit.parents.first, marks.unpushed.contains(parent) {
                    Button("Squash into the Commit Before…") {
                        session.beginInteractiveRebase(from: parent, in: repository, preset: .action(hash: commit.hash, .squash))
                    }
                    Button("Fixup into the Commit Before…") {
                        session.beginInteractiveRebase(from: parent, in: repository, preset: .action(hash: commit.hash, .fixup))
                    }
                }
                Button("Drop Commit…") {
                    session.beginInteractiveRebase(from: commit.hash, in: repository, preset: .action(hash: commit.hash, .drop))
                }
                Button("Interactively Rebase from Here…") { session.beginInteractiveRebase(from: commit.hash, in: repository) }
            }
            if marks.unpushed.contains(commit.hash), let upstream = status?.upstream, let slash = upstream.firstIndex(of: "/") {
                Button("Push up to Here…") {
                    session.present(.pushUpTo(commit: commit.hash, remote: String(upstream[..<slash]),
                                              remoteBranch: String(upstream[upstream.index(after: slash)...])), in: repository)
                }
            }
        }
        Divider()
        Button("New Branch Here…") { session.show(.newBranch(repository: repository, startPoint: commit.hash)) }
        Button("New Tag Here…") {
            session.show(.newTag(repository: repository, commit: commit.hash, label: "\(commit.shortHash) “\(commit.subject)”"))
        }
        if !commit.isMerge {
            Button("Save as Patch…") { session.beginSavePatch(commit, in: repository) }
        }
    }
}
