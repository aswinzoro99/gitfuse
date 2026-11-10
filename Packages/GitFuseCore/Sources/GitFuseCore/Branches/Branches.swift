import Foundation

/// A local or remote-tracking branch.
public struct BranchInfo: Identifiable, Hashable, Sendable {
    public enum Kind: Hashable, Sendable { case local, remote }

    public var kind: Kind
    /// Short name: `feature/login`, or `origin/feature/login` for a remote-tracking branch.
    public var name: String
    public var commit: String
    public var subject: String
    public var author: String
    public var date: Date
    public var isHead: Bool
    /// Local branches: the upstream's short name.
    public var upstream: String?
    public var ahead: Int?
    public var behind: Int?

    public var id: String { (kind == .local ? "L:" : "R:") + name }
    /// Remote-tracking branches: the remote and the branch name on it.
    public var remoteName: String? { kind == .remote ? name.split(separator: "/").first.map(String.init) : nil }
    public var nameOnRemote: String? {
        guard kind == .remote, let slash = name.firstIndex(of: "/") else { return nil }
        return String(name[name.index(after: slash)...])
    }
}

/// What dropping one thing onto another can do.
public enum BranchAction: Hashable, Sendable {
    /// Merge `source` into the current branch.
    case merge(source: String)
    /// Rebase the current branch onto `onto`.
    case rebase(onto: String)
    /// Move the current branch forward to `to` (only when nothing would be rewritten).
    case fastForward(to: String)
    /// Switch to `target` first, then merge `source` into it.
    case switchAndMerge(source: String, target: String)
    case push(branch: String, remote: String, remoteBranch: String, setUpstream: Bool)
    /// Fast-forward local `branch` from `remoteBranch` (works whether or not it's checked out).
    case update(branch: String, from: String, isCurrent: Bool)
    /// Copy a commit onto the current branch. A merge commit is copied as its changes against its first parent.
    case cherryPick(commit: String, subject: String, isMerge: Bool = false)
    case switchTo(branch: String)
    /// A remote-only branch: create a local branch that tracks it, and switch to it.
    case checkoutRemote(remoteBranch: String, localName: String)
    /// A new branch at `startPoint` (HEAD when nil). Like VS Code, it doesn't track the start point
    /// (`--no-track`) unless `track` is set (Android Studio's "Set tracking branch"): it gets its own remote branch
    /// when it's first pushed.
    case create(name: String, startPoint: String?, switchToIt: Bool, alsoIn: [String], track: Bool = false)
    case delete(branch: String, force: Bool)
    /// Move a submodule to the newest commit of its upstream and stage the new pointer in its parent.
    case bumpSubmodule(submodule: String, pathInParent: String, parent: String)

    // Commits (History)

    /// A new commit that undoes `commit`'s changes (safe for commits that are already pushed).
    case revert(commit: String, subject: String, isMerge: Bool)
    /// Look at an old commit: HEAD points at it without a branch ("detached").
    case checkoutRevision(revision: String, label: String)
    /// Move the current branch to `commit`. Only offered for commits that aren't pushed (see `HistoryRewriteCheck`).
    case reset(commit: String, label: String, mode: ResetMode)
    /// Take the last commit back out: its changes come back staged.
    case undoCommit(subject: String)
    /// Replace the last commit's message (nothing else changes).
    case editMessage(message: String)
    /// Replace the last commit with one that also includes what's staged now (the commit box's Amend).
    case amend(message: String)
    /// Push the current branch only up to `commit` (later commits stay local).
    case pushUpTo(commit: String, remote: String, remoteBranch: String)
    /// Save `commit` as a patch file in `folder`.
    case savePatch(commit: String, folder: String)

    // Branches

    case rename(branch: String, to: String)
    /// Set (or, with nil, remove) the remote branch `branch` tracks.
    case setUpstream(branch: String, upstream: String?)
    /// Switch to `branch`, then rebase it onto `onto`.
    case checkoutAndRebase(branch: String, onto: String)
    case deleteRemoteBranch(remote: String, branch: String)

    // Tags

    /// A lightweight tag, or an annotated one when there's a message; optionally pushed to `pushTo` right away.
    case createTag(name: String, commit: String, label: String, message: String?, pushTo: String?)
    case deleteTag(name: String)
    case pushTag(name: String, remote: String)
    case deleteRemoteTag(name: String, remote: String)
}

/// How "Reset Current Branch to Here" treats the changes of the commits it takes off the branch.
public enum ResetMode: String, CaseIterable, Hashable, Sendable {
    /// The commits' changes come back staged.
    case soft
    /// The commits' changes stay in the files, unstaged (git's default).
    case mixed
    /// The commits' changes are thrown away; uncommitted edits are kept (git refuses if they'd clash).
    case keep
    /// The commits' changes and every uncommitted change are thrown away.
    case hard

    public var flag: String { "--" + rawValue }
}

/// The outcome GitFuse predicts for an action, without touching the working tree.
public enum ActionPrediction: Hashable, Sendable {
    case upToDate
    case fastForward
    case clean
    case conflicts(files: Int)
    case notPossible(String)
    case unknown
}

public enum BranchLoader {
    /// Local and remote-tracking branches (most recently committed first), with ahead/behind for local ones.
    public static func load(repository: String, root: URL, runner: GitRunner, action: ActionContext) async -> [BranchInfo] {
        let reader = GitReader(runner: runner, root: root, action: action)
        let format = "%(refname)%00%(objectname)%00%(upstream:short)%00%(contents:subject)%00%(authorname)%00%(committerdate:unix)%00%(HEAD)"
        guard let result = await reader.run(repository, ["for-each-ref", "--sort=-committerdate", "--format=\(format)",
                                                         "refs/heads", "refs/remotes"]),
              result.succeeded
        else { return [] }
        var branches: [BranchInfo] = []
        for line in result.stdoutText.split(separator: "\n") {
            let fields = line.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 7 else { continue }
            let full = fields[0]
            let isLocal = full.hasPrefix("refs/heads/")
            guard isLocal || (full.hasPrefix("refs/remotes/") && !full.hasSuffix("/HEAD")) else { continue }
            branches.append(BranchInfo(
                kind: isLocal ? .local : .remote, name: String(full.dropFirst(isLocal ? 11 : 13)), commit: fields[1],
                subject: fields[3], author: fields[4], date: Date(timeIntervalSince1970: TimeInterval(fields[5]) ?? 0),
                isHead: fields[6] == "*", upstream: fields[2].isEmpty ? nil : fields[2]
            ))
        }
        // Ahead/behind for local branches with an upstream (`rev-list --left-right --count`).
        for index in branches.indices where branches[index].kind == .local {
            guard let upstream = branches[index].upstream,
                  let counts = await reader.text(repository, ["rev-list", "--left-right", "--count", "\(branches[index].name)...\(upstream)"])
            else { continue }
            let numbers = counts.split(separator: "\t").compactMap { Int($0) }
            if numbers.count == 2 {
                branches[index].ahead = numbers[0]
                branches[index].behind = numbers[1]
            }
        }
        return branches
    }

    /// Commits on `branch` that the current branch doesn't have (for cherry-picking), newest first.
    public static func commitsNotOnHead(_ branch: String, repository: String, root: URL, runner: GitRunner,
                                        action: ActionContext) async -> [CommitSummary] {
        guard case .success(let loaded) = await CommitSummaryLoader.load("HEAD..\(branch)", in: repository, root: root,
                                                                          runner: runner, limit: 12, action: action)
        else { return [] }
        return loaded.commits
    }
}

/// Predicts outcomes and builds the plan for each action. Prediction uses `merge-base --is-ancestor` and
/// `merge-tree --write-tree` (git ≥ 2.38), which never touch the working tree or the index.
public enum BranchPlanner {
    public static func predict(_ action: BranchAction, repository: String, root: URL, runner: GitRunner,
                               context: ActionContext) async -> ActionPrediction {
        let reader = GitReader(runner: runner, root: root, action: context)
        func applies(base: String, theirs: String) async -> ActionPrediction {
            guard let result = await reader.run(repository, ["merge-tree", "--write-tree", "--merge-base=\(base)", "HEAD", theirs],
                                                accepted: [0, 1]), result.isAnswer
            else { return .unknown }
            return result.succeeded ? .clean : .conflicts(files: 1)
        }
        func combine(_ head: String, _ other: String) async -> ActionPrediction {
            if await reader.isAncestor(repository, other, head) == true { return .upToDate }
            if await reader.isAncestor(repository, head, other) == true { return .fastForward }
            guard let result = await reader.run(repository, ["merge-tree", "--write-tree", "--name-only", "-z", head, other],
                                                accepted: [0, 1]), result.isAnswer
            else { return .unknown }
            if result.succeeded { return .clean }
            // With -z --name-only: the tree id, then the conflicted paths (NUL separated), an empty field, messages.
            let fields = result.stdout.split(separator: 0, omittingEmptySubsequences: false)
            let paths = fields.dropFirst().prefix { !$0.isEmpty }
            return .conflicts(files: max(Set(paths).count, 1))
        }
        switch action {
        case .merge(let source), .rebase(let source):
            return await combine("HEAD", source)
        case .fastForward(let to):
            if await reader.isAncestor(repository, to, "HEAD") == true { return .upToDate }
            return await reader.isAncestor(repository, "HEAD", to) == true ? .fastForward : .notPossible("the branches have diverged")
        case .switchAndMerge(let source, let target):
            return await combine(target, source)
        case .update(let branch, let from, _):
            if await reader.isAncestor(repository, from, branch) == true { return .upToDate }
            return await reader.isAncestor(repository, branch, from) == true ? .fastForward : .notPossible("the branches have diverged")
        case .cherryPick(let commit, _, _):
            // The commit's changes against its (first) parent, applied to HEAD.
            return await applies(base: "\(commit)^", theirs: commit)
        case .revert(let commit, _, _):
            // The reverse: from the commit back to its (first) parent, applied to HEAD.
            return await applies(base: commit, theirs: "\(commit)^")
        case .checkoutAndRebase(let branch, let onto):
            return await combine(branch, onto)
        default:
            return .unknown
        }
    }

    /// A commit hash shortened; names as they are.
    static func short(_ revision: String) -> String {
        revision.count == 40 && revision.allSatisfy(\.isHexDigit) ? String(revision.prefix(7)) : revision
    }

    /// The plan for an action in `repository` (root-relative path; "" for the root).
    public static func plan(_ action: BranchAction, repository: String, root: URL, repositoryName: String) -> Plan {
        func step(_ arguments: [String], _ explanation: String, _ risk: RiskLevel = .caution, in repo: String? = nil) -> PlanStep {
            PlanStep(repository: repo ?? repository, arguments: arguments, explanation: explanation, risk: risk)
        }
        let title: String
        var steps: [PlanStep]
        switch action {
        case .merge(let source):
            title = "Merge \(source)"
            steps = [step(["merge", "--no-edit", source],
                          "Bring \(source) into the current branch: a fast-forward when possible, otherwise a merge commit. Stops on conflicts.")]
        case .rebase(let onto):
            title = "Rebase onto \(onto)"
            steps = [step(["rebase", onto], "Replay the current branch's own commits on top of \(onto). Rewrites those (unpushed) commits; stops on conflicts.")]
        case .fastForward(let to):
            title = "Fast-forward to \(to)"
            steps = [step(["merge", "--ff-only", to], "Move the current branch forward to \(to). Nothing is rewritten.", .safe)]
        case .switchAndMerge(let source, let target):
            title = "Merge \(source) into \(target)"
            steps = [step(["switch", target], "Checkout \(target) (your changes come along if they don't conflict)."),
                     step(["merge", "--no-edit", source], "Bring \(source) into \(target). Stops on conflicts.")]
        case .push(let branch, let remote, let remoteBranch, let setUpstream):
            title = "Push \(branch)"
            var arguments = ["push"]
            if setUpstream { arguments.append("-u") }
            arguments += [remote, branch == remoteBranch ? branch : "\(branch):\(remoteBranch)"]
            steps = [step(arguments, "Send \(branch) to \(remote)/\(remoteBranch). Never forced.")]
        case .update(let branch, let from, let isCurrent):
            title = "Update \(branch) from \(from)"
            steps = isCurrent
                ? [step(["merge", "--ff-only", from], "Fast-forward \(branch) to \(from). Nothing is rewritten.", .safe)]
                : [step(["fetch", ".", "\(from):\(branch)"], "Fast-forward \(branch) to \(from) without switching to it (git refuses if it isn't a fast-forward).", .safe)]
        case .cherryPick(let commit, let subject, let isMerge):
            title = "Cherry-pick “\(subject)”"
            steps = [isMerge
                ? step(["cherry-pick", "-m", "1", commit], "Copy merge commit \(commit.prefix(7)) onto the current branch: -m 1 takes what it changed compared with its first parent. Stops on conflicts.")
                : step(["cherry-pick", commit], "Copy commit \(commit.prefix(7)) onto the current branch. Stops on conflicts.")]
        case .switchTo(let branch):
            title = "Checkout \(branch)"
            steps = [step(["switch", branch], "Check out \(branch). Your uncommitted changes come along; git refuses if they'd be overwritten.")]
        case .checkoutRemote(let remoteBranch, let localName):
            title = "Check out \(remoteBranch)"
            steps = [step(["switch", "-c", localName, "--track", remoteBranch], "Create \(localName) tracking \(remoteBranch) and switch to it.")]
        case .create(let name, let startPoint, let switchToIt, let alsoIn, let track):
            title = "Create branch \(name)"
            steps = []
            for repo in [repository] + alsoIn {
                let start = repo == repository ? startPoint : nil
                // From a named start point, say whether it's tracked: git's default would quietly track a remote branch.
                let tracking = start == nil ? [] : [track ? "--track" : "--no-track"]
                let arguments = (switchToIt ? ["switch", "-c", name] : ["branch", name]) + tracking + (start.map { [$0] } ?? [])
                let at = "at \(start.map(BranchPlanner.short) ?? "the current commit")"
                let follow = start == nil ? "" : track ? " It tracks \(start!): pull and push go there."
                    : " It doesn't track \(start.map(BranchPlanner.short)!); it gets its own remote branch when you first push it."
                steps.append(step(arguments, (switchToIt ? "Create \(name) \(at) and switch to it." : "Create \(name) \(at) (stay on the current branch).")
                                  + follow, in: repo))
            }
        case .delete(let branch, let force):
            title = force ? "Delete \(branch) (not merged)" : "Delete \(branch)"
            steps = [force
                ? step(["branch", "-D", branch], "Delete \(branch) even though its commits aren't merged anywhere. They can be lost.", .destructive)
                : step(["branch", "-d", branch], "Delete \(branch). git refuses if it has commits that aren't merged.")]
        case .bumpSubmodule(let submodule, let pathInParent, let parent):
            title = "Bump \(submodule) to its latest commit"
            steps = [step(["merge", "--ff-only", "@{upstream}"], "Move \(submodule) forward to the newest commit of its upstream (after Fetch all).", .safe, in: submodule),
                     PlanStep(repository: parent, arguments: ["--literal-pathspecs", "add", "--", pathInParent],
                              explanation: "Stage \(submodule)'s new commit in its parent (commit it with the other changes).")]
        case .revert(let commit, let subject, let isMerge):
            title = "Revert “\(subject)”"
            steps = [step(["revert", "--no-edit"] + (isMerge ? ["-m", "1"] : []) + [commit],
                          "Make a new commit that undoes \(commit.prefix(7))\(isMerge ? " (-m 1: undo what the merge brought in, compared with its first parent)" : ""). History isn't rewritten, so it's safe for pushed commits. Stops on conflicts.")]
        case .checkoutRevision(let revision, let label):
            title = "Check out \(label)"
            steps = [step(["switch", "--detach", revision],
                          "Put HEAD on \(label) without a branch (\"detached HEAD\"). Fine for looking around; to keep new commits, create a branch.")]
        case .reset(let commit, let label, let mode):
            title = "Reset to \(label)"
            let what = switch mode {
            case .soft: "Their changes come back staged."
            case .mixed: "Their changes stay in your files, unstaged. Nothing is lost."
            case .keep: "Their changes are thrown away; your uncommitted edits stay (git refuses if they'd clash)."
            case .hard: "Their changes and ALL your uncommitted changes are thrown away."
            }
            steps = [step(["reset", mode.flag, commit], "Move the current branch back to \(label), taking the commits after it off the branch. \(what)",
                          mode == .hard ? .destructive : .caution)]
        case .undoCommit(let subject):
            title = "Undo commit “\(subject)”"
            steps = [step(["reset", "--soft", "HEAD~1"],
                          "Move the branch back one commit (HEAD~1 = the commit before). The commit's changes come back staged, ready to change and commit again.")]
        case .editMessage(let message):
            let subject = message.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? message
            title = "Edit message: “\(subject)”"
            steps = [step(["commit", "--amend", "--only", "-m", message],
                          "Replace the last commit with one that has this message. --only leaves out anything you've staged, so only the message changes. The commit gets a new hash.")]
        case .amend(let message):
            let subject = message.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? message
            title = "Amend: “\(subject)”"
            steps = [step(["commit", "--amend", "-m", message],
                          "Replace the last commit with one that has this message and also includes what's staged now. It gets a new hash.")]
        case .pushUpTo(let commit, let remote, let remoteBranch):
            title = "Push up to \(commit.prefix(7))"
            steps = [step(["push", remote, "\(commit):refs/heads/\(remoteBranch)"],
                          "Send the commits up to \(commit.prefix(7)) to \(remote)/\(remoteBranch). Later commits stay local. Never forced.")]
        case .savePatch(let commit, let folder):
            title = "Save \(commit.prefix(7)) as a patch"
            steps = [step(["format-patch", "-1", commit, "-o", folder],
                          "Write the commit (message and changes) as a .patch file in \((folder as NSString).abbreviatingWithTildeInPath). Someone can apply it with `git am`.", .safe)]
        case .rename(let branch, let newName):
            title = "Rename \(branch) to \(newName)"
            steps = [step(["branch", "-m", branch, newName],
                          "Rename the local branch. git refuses if \(newName) already exists. The remote branch (if any) keeps its name.")]
        case .setUpstream(let branch, let upstream):
            if let upstream {
                title = "Track \(upstream) from \(branch)"
                steps = [step(["branch", "--set-upstream-to=\(upstream)", branch],
                              "Make \(branch) track \(upstream): pull and push go there, and GitFuse counts commits ahead and behind against it.", .safe)]
            } else {
                title = "Stop tracking for \(branch)"
                steps = [step(["branch", "--unset-upstream", branch],
                              "\(branch) no longer tracks a remote branch. Nothing is deleted.", .safe)]
            }
        case .checkoutAndRebase(let branch, let onto):
            title = "Rebase \(branch) onto \(onto)"
            steps = [step(["switch", branch], "Checkout \(branch) (your changes come along if they don't conflict)."),
                     step(["rebase", onto], "Replay \(branch)'s own commits on top of \(onto). Rewrites those (unpushed) commits; stops on conflicts.")]
        case .deleteRemoteBranch(let remote, let branch):
            title = "Delete \(remote)/\(branch)"
            steps = [step(["push", remote, "--delete", branch],
                          "Delete the branch \(branch) on \(remote) for everyone. Teammates who use it lose it there.", .destructive)]
        case .createTag(let name, let commit, let label, let message, let pushTo):
            title = "Tag \(label) as \(name)"
            let trimmed = message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            steps = [trimmed.isEmpty
                ? step(["tag", name, commit], "Create the tag \(name) on \(label) (a lightweight tag: just a name for the commit).", .safe)
                : step(["tag", "-a", name, "-m", trimmed, commit], "Create the annotated tag \(name) on \(label), with your message, name and date.", .safe)]
            if let pushTo {
                steps.append(step(["push", pushTo, "refs/tags/\(name)"], "Send the tag to \(pushTo) so teammates get it."))
            }
        case .deleteTag(let name):
            title = "Delete tag \(name)"
            steps = [step(["tag", "-d", name], "Delete the local tag. The commit stays; a copy on the remote (if pushed) stays too.")]
        case .pushTag(let name, let remote):
            title = "Push tag \(name)"
            steps = [step(["push", remote, "refs/tags/\(name)"], "Send the tag \(name) to \(remote). Never forced: git refuses if \(remote) has a different \(name).")]
        case .deleteRemoteTag(let name, let remote):
            title = "Delete tag \(name) on \(remote)"
            steps = [step(["push", remote, "--delete", "refs/tags/\(name)"], "Delete the tag \(name) on \(remote) for everyone. Your local tag stays.", .destructive)]
        }
        return Plan(title: "\(title) · \(repositoryName)", projectRoot: root, steps: steps)
    }
}

// MARK: - Tags

public struct TagInfo: Identifiable, Hashable, Sendable {
    public var name: String
    /// The commit it names (annotated tags are peeled to their commit).
    public var commit: String
    /// The tag's message for an annotated tag, the commit's subject for a lightweight one.
    public var subject: String
    public var date: Date
    public var isAnnotated: Bool

    public var id: String { name }
}

public enum TagLoader {
    /// Tags, newest first (tagger date for annotated tags, commit date for lightweight ones).
    public static func load(repository: String, root: URL, runner: GitRunner, action: ActionContext) async -> [TagInfo] {
        let reader = GitReader(runner: runner, root: root, action: action)
        let format = "%(refname)%00%(objectname)%00%(*objectname)%00%(objecttype)%00%(contents:subject)%00%(creatordate:unix)"
        guard let result = await reader.run(repository, ["for-each-ref", "--sort=-creatordate", "--format=\(format)", "refs/tags"]),
              result.succeeded
        else { return [] }
        return result.stdoutText.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 6, fields[0].hasPrefix("refs/tags/") else { return nil }
            let annotated = fields[3] == "tag"
            return TagInfo(name: String(fields[0].dropFirst(10)), commit: annotated && !fields[2].isEmpty ? fields[2] : fields[1],
                           subject: fields[4], date: Date(timeIntervalSince1970: TimeInterval(fields[5]) ?? 0), isAnnotated: annotated)
        }
    }
}

// MARK: - Rewriting history

/// Whether rewriting commits (reset, undo commit, edit message) would touch commits that are already on a remote.
/// GitFuse only rewrites unpushed commits; for pushed ones it offers Revert instead.
public enum HistoryRewriteCheck {
    /// How many of the commits after `base` up to HEAD (`base..HEAD`; all of HEAD's history when nil) are on a
    /// remote-tracking branch. nil when git couldn't tell.
    public static func pushedCommits(after base: String?, repository: String, root: URL, runner: GitRunner,
                                     action: ActionContext) async -> Int? {
        let reader = GitReader(runner: runner, root: root, action: action)
        let range = base.map { "\($0)..HEAD" } ?? "HEAD"
        guard let total = await reader.text(repository, ["rev-list", "--count", range]).flatMap(Int.init),
              let local = await reader.text(repository, ["rev-list", "--count", range, "--not", "--remotes"]).flatMap(Int.init)
        else { return nil }
        return total - local
    }
}

// MARK: - Comparing

/// Two revisions side by side (a branch with the current one), or a revision with the working tree.
public struct RefComparison: Sendable {
    public enum Target: Hashable, Sendable {
        /// `other` compared with `base` (usually HEAD): commits each has that the other doesn't, and how the files differ.
        case revisions(base: String, other: String)
        /// The working tree (tracked files) compared with `revision`.
        case workingTree(revision: String)
    }

    public var target: Target
    /// Commits in `other` that `base` doesn't have (newest first).
    public var onlyInOther: [CommitSummary]
    /// Commits in `base` that `other` doesn't have.
    public var onlyInBase: [CommitSummary]
    public var files: [FileDiff]
    public var isTooLarge: Bool

    public static let commitLimit = 200

    /// Read-only: `log base..other`, `log other..base` and `diff`.
    public static func load(_ target: Target, repository: String, root: URL, runner: GitRunner,
                            action: ActionContext) async -> Result<RefComparison, GitCommandError> {
        let reader = GitReader(runner: runner, root: root, action: action)
        var onlyInOther: [CommitSummary] = []
        var onlyInBase: [CommitSummary] = []
        let diffArguments: [String]
        switch target {
        case .revisions(let base, let other):
            if case .success(let loaded) = await CommitSummaryLoader.load("\(base)..\(other)", in: repository, root: root, runner: runner,
                                                                          limit: commitLimit, action: action) {
                onlyInOther = loaded.commits
            }
            if case .success(let loaded) = await CommitSummaryLoader.load("\(other)..\(base)", in: repository, root: root, runner: runner,
                                                                          limit: commitLimit, action: action) {
                onlyInBase = loaded.commits
            }
            diffArguments = ["diff"] + DiffLoader.formatOptions + ["--find-renames", base, other, "--"]
        case .workingTree(let revision):
            diffArguments = ["diff"] + DiffLoader.formatOptions + ["--find-renames", revision, "--"]
        }
        guard let patch = await reader.run(repository, diffArguments), patch.succeeded else {
            return .failure(GitCommandError(nil, fallback: "git diff failed"))
        }
        let tooLarge = patch.stdout.count > DiffLoader.maximumBytes
        return .success(RefComparison(target: target, onlyInOther: onlyInOther, onlyInBase: onlyInBase,
                                      files: tooLarge ? [] : DiffParser.parse(patch.stdout), isTooLarge: tooLarge))
    }
}

/// Resolves what the owner typed in "Checkout Tag or Revision" (a hash, tag, branch, `HEAD~2`…).
public enum RevisionResolver {
    public struct Resolved: Hashable, Sendable {
        public var hash: String
        public var subject: String
    }

    public static func resolve(_ revision: String, repository: String, root: URL, runner: GitRunner,
                               action: ActionContext) async -> Resolved? {
        let trimmed = revision.trimmingCharacters(in: .whitespacesAndNewlines)
        // A leading "-" would be read as an option.
        guard !trimmed.isEmpty, !trimmed.hasPrefix("-") else { return nil }
        let reader = GitReader(runner: runner, root: root, action: action)
        guard let result = await reader.run(repository, ["rev-parse", "--verify", "--quiet", "--end-of-options", trimmed + "^{commit}"],
                                            accepted: [0, 1]),
              result.succeeded, let hash = result.trimmedStdout.split(separator: "\n").first.map(String.init)
        else { return nil }
        let subject = await reader.text(repository, ["log", "-1", "--no-show-signature", "--format=%s", hash, "--"]) ?? ""
        return Resolved(hash: hash, subject: subject)
    }
}
