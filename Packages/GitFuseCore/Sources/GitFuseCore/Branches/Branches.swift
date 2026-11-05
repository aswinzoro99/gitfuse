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
    case cherryPick(commit: String, subject: String)
    case switchTo(branch: String)
    /// A remote-only branch: create a local branch that tracks it, and switch to it.
    case checkoutRemote(remoteBranch: String, localName: String)
    case create(name: String, startPoint: String?, switchToIt: Bool, alsoIn: [String])
    case delete(branch: String, force: Bool)
    /// Move a submodule to the newest commit of its upstream and stage the new pointer in its parent.
    case bumpSubmodule(submodule: String, pathInParent: String, parent: String)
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
        case .cherryPick(let commit, _):
            guard let result = await reader.run(repository, ["merge-tree", "--write-tree", "--merge-base=\(commit)^", "HEAD", commit],
                                                accepted: [0, 1]), result.isAnswer
            else { return .unknown }
            return result.succeeded ? .clean : .conflicts(files: 1)
        default:
            return .unknown
        }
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
            steps = [step(["switch", target], "Switch to \(target) (your changes come along if they don't conflict)."),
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
        case .cherryPick(let commit, let subject):
            title = "Cherry-pick “\(subject)”"
            steps = [step(["cherry-pick", commit], "Copy commit \(commit.prefix(7)) onto the current branch. Stops on conflicts.")]
        case .switchTo(let branch):
            title = "Switch to \(branch)"
            steps = [step(["switch", branch], "Check out \(branch). Your uncommitted changes come along; git refuses if they'd be overwritten.")]
        case .checkoutRemote(let remoteBranch, let localName):
            title = "Check out \(remoteBranch)"
            steps = [step(["switch", "-c", localName, "--track", remoteBranch], "Create \(localName) tracking \(remoteBranch) and switch to it.")]
        case .create(let name, let startPoint, let switchToIt, let alsoIn):
            title = "Create branch \(name)"
            steps = []
            for repo in [repository] + alsoIn {
                let start = repo == repository ? startPoint : nil
                let arguments = (switchToIt ? ["switch", "-c", name] : ["branch", name]) + (start.map { [$0] } ?? [])
                steps.append(step(arguments, switchToIt
                    ? "Create \(name) at \(start ?? "the current commit") and switch to it."
                    : "Create \(name) at \(start ?? "the current commit") (stay on the current branch).", in: repo))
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
                              explanation: "Stage \(submodule)'s new commit as the pointer (commit it with the other changes).")]
        }
        return Plan(title: "\(title) · \(repositoryName)", projectRoot: root, steps: steps)
    }
}
