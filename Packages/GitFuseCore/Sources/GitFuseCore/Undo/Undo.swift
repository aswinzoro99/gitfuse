import Foundation

/// Where each repository was before a history-changing plan ran, and where it ended up. An undo plan moves them back.
/// A ref `refs/gitfuse/snapshots/<id>` in each repo keeps the "before" commit reachable.
public struct UndoPoint: Codable, Hashable, Identifiable, Sendable {
    public struct Repo: Codable, Hashable, Sendable {
        public var repository: String
        /// The parent repository (nil for the project root).
        public var parent: String?
        public var before: String
        /// nil = detached.
        public var beforeBranch: String?
        public var branchesBefore: [String]
        public var after: String?
        public var afterBranch: String?
        /// The new HEAD was already on a remote right after the plan (e.g. a pull), so seeing it there later doesn't
        /// mean it was pushed.
        public var afterWasOnRemote: Bool
        /// Commits only: undo with `reset --soft` so the changes come back staged. Otherwise `reset --keep`.
        public var commitOnly: Bool
        /// Set when the plan was a `reset --mixed`: undo it the same way, so the index matches the restored commit.
        public var undoResetMode: String? = nil

        public var moved: Bool { after != nil && (after != before || afterBranch != beforeBranch) }
    }

    /// `20261105-104233`.
    public var id: String
    public var title: String
    public var date: Date
    public var repos: [Repo]

    public var reference: String { "refs/gitfuse/snapshots/\(id)" }

    public var movedRepos: [Repo] { repos.filter(\.moved) }
}

public enum UndoPlanner {
    /// Subcommands that move HEAD and are worth undoing.
    static let headMovers: Set<String> = ["commit", "merge", "rebase", "cherry-pick", "pull", "revert"]
    /// Subcommands that may appear next to a commit without changing what `reset --soft` restores.
    static let commitCompanions: Set<String> = ["commit", "add", "switch", "branch", "checkout", "reset", "update-ref"]

    public static func makeID(_ date: Date = .now) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: date)
    }

    /// Repositories whose HEAD the plan moves, parents first.
    public static func repositories(changingHeadIn plan: Plan) -> [String] {
        var result: [String] = []
        // Continuing or aborting an operation that's already in progress isn't a new change to undo.
        let inProgress: Set<String> = ["--continue", "--abort", "--skip", "--quit"]
        for step in plan.steps where movesHead(step) && !result.contains(step.repository)
            && inProgress.isDisjoint(with: step.arguments) {
            result.append(step.repository)
        }
        return result.sorted { depth($0) != depth($1) ? depth($0) < depth($1) : $0 < $1 }
    }

    /// A head-moving subcommand, or a `reset` to a commit (`reset -- <paths>` only unstages).
    static func movesHead(_ step: PlanStep) -> Bool {
        let name = subcommand(step)
        if name == "reset" { return step.classification.commandClass == .historyOrRemote }
        return headMovers.contains(name)
    }

    /// The git subcommand, past global options like `--literal-pathspecs`.
    static func subcommand(_ step: PlanStep) -> String {
        CommandClassifier.classify(step.arguments).subcommand ?? step.arguments.first ?? ""
    }

    static func depth(_ path: String) -> Int { path.isEmpty ? 0 : path.split(separator: "/").count }

    /// The commands that save the undo point (run right before the plan, under the same action).
    public static func snapshotPlan(id: String, title: String, repositories: [String], root: URL, rootName: String) -> Plan {
        Plan(title: "Save an undo point", projectRoot: root, steps: repositories.map { repository in
            PlanStep(repository: repository, arguments: ["update-ref", "-m", "GitFuse: before \(title)", "refs/gitfuse/snapshots/\(id)", "HEAD"],
                     explanation: "Remember where \(repository.isEmpty ? rootName : repository) is now, so this can be undone.", risk: .safe)
        })
    }

    /// Reads each repository's HEAD, branch and branch list before the plan runs. Nil when nothing would move.
    public static func capture(plan: Plan, id: String, title: String, graph: RepoGraph, runner: GitRunner,
                               action: ActionContext) async -> UndoPoint? {
        let repositories = repositories(changingHeadIn: plan)
        guard !repositories.isEmpty else { return nil }
        let reader = GitReader(runner: runner, root: plan.projectRoot, action: action)
        var repos: [UndoPoint.Repo] = []
        for repository in repositories {
            guard let head = await reader.text(repository, ["rev-parse", "--verify", "--quiet", "HEAD"]), !head.isEmpty else { continue }
            let branch = await reader.run(repository, ["symbolic-ref", "--quiet", "--short", "HEAD"], accepted: [0, 1])
                .flatMap { $0.succeeded ? String(decoding: $0.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) : nil }
            let branches = (await reader.text(repository, ["for-each-ref", "--format=%(refname:short)", "refs/heads"]))?
                .split(separator: "\n").map(String.init) ?? []
            let steps = plan.steps.filter { $0.repository == repository }
            let subcommands = Set(steps.map(subcommand))
            // Resets that throw changes away (or keep them only in the files) can't be undone with `reset --soft`.
            let resets = steps.filter { subcommand($0) == "reset" && movesHead($0) }.flatMap(\.arguments)
            let rewritesFiles = resets.contains { ["--keep", "--hard", "--merge"].contains($0) }
            repos.append(UndoPoint.Repo(repository: repository, parent: graph[repository]?.parentPath, before: head, beforeBranch: branch.flatMap { $0.isEmpty ? nil : $0 },
                                        branchesBefore: branches, after: nil, afterBranch: nil, afterWasOnRemote: false,
                                        commitOnly: subcommands.isSubset(of: commitCompanions) && !rewritesFiles && !resets.contains("--mixed"),
                                        undoResetMode: resets.contains("--mixed") ? "--mixed" : nil))
        }
        return repos.isEmpty ? nil : UndoPoint(id: id, title: title, date: .now, repos: repos)
    }

    /// Reads where each repository ended up.
    public static func complete(_ point: UndoPoint, root: URL, runner: GitRunner, action: ActionContext) async -> UndoPoint {
        let reader = GitReader(runner: runner, root: root, action: action)
        var point = point
        for index in point.repos.indices {
            let repository = point.repos[index].repository
            let head = await reader.text(repository, ["rev-parse", "--verify", "--quiet", "HEAD"])
            point.repos[index].after = head
            point.repos[index].afterBranch = await reader.run(repository, ["symbolic-ref", "--quiet", "--short", "HEAD"], accepted: [0, 1])
                .flatMap { $0.succeeded ? String(decoding: $0.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) : nil }
                .flatMap { $0.isEmpty ? nil : $0 }
            if let head {
                point.repos[index].afterWasOnRemote = await isOnRemote(head, repository, reader)
            }
        }
        return point
    }

    static func isOnRemote(_ commit: String, _ repository: String, _ reader: GitReader) async -> Bool {
        let refs = await reader.text(repository, ["for-each-ref", "--count=1", "--contains", commit, "--format=%(refname)", "refs/remotes"])
        return !(refs ?? "").isEmpty
    }

    /// Why undo isn't safe now: something moved since, or the new commits were pushed.
    public static func problems(_ point: UndoPoint, root: URL, rootName: String, runner: GitRunner, action: ActionContext) async -> [String] {
        let reader = GitReader(runner: runner, root: root, action: action)
        var problems: [String] = []
        for repo in point.movedRepos {
            let name = repo.repository.isEmpty ? rootName : repo.repository
            let head = await reader.text(repo.repository, ["rev-parse", "--verify", "--quiet", "HEAD"])
            if head != repo.after {
                problems.append("\(name) has moved since (new commits or another branch), so undo could lose work.")
                continue
            }
            if let after = repo.after, !repo.afterWasOnRemote, await isOnRemote(after, repo.repository, reader) {
                problems.append("\(name)'s new commits were pushed. Undoing would rewrite what others may already have.")
            }
        }
        return problems
    }

    /// Undo points kept per repository when cleaning up.
    public static let kept = 20

    /// Undo-point refs beyond the newest `kept`, per repository (ids sort by time, so newest first by name).
    public static func staleSnapshots(_ repositories: [String], root: URL, runner: GitRunner, action: ActionContext) async -> [String: [String]] {
        let reader = GitReader(runner: runner, root: root, action: action)
        var result: [String: [String]] = [:]
        for repository in repositories {
            let refs = (await reader.text(repository, ["for-each-ref", "--sort=-refname", "--format=%(refname)", "refs/gitfuse/snapshots"]))?
                .split(separator: "\n").map(String.init) ?? []
            if refs.count > kept { result[repository] = Array(refs.dropFirst(kept)) }
        }
        return result
    }

    /// Removes old undo points. Destructive (a commit only an undo point remembers could be lost), so it's confirmed.
    public static func cleanUpPlan(_ stale: [String: [String]], root: URL, rootName: String) -> Plan {
        let repositories = stale.keys.sorted { depth($0) != depth($1) ? depth($0) < depth($1) : $0 < $1 }
        return Plan(title: "Remove old undo points", projectRoot: root, steps: repositories.flatMap { repository in
            (stale[repository] ?? []).map { reference in
                PlanStep(repository: repository, arguments: ["update-ref", "-d", reference],
                         explanation: "Forget this undo point in \(repository.isEmpty ? rootName : repository) (the newest \(kept) stay). Branches aren't touched.")
            }
        })
    }

    /// Moves every repository back, parents first. Commits come back as staged changes; merges and pulls are undone
    /// with `reset --keep` (it refuses rather than overwrite local edits). Branches the plan created are deleted.
    public static func undoPlan(_ point: UndoPoint, root: URL, rootName: String) -> Plan {
        let moved = point.movedRepos.sorted { depth($0.repository) != depth($1.repository)
            ? depth($0.repository) < depth($1.repository) : $0.repository < $1.repository }
        let stages = moved.map { repo -> PlanStage in
            let name = repo.repository.isEmpty ? rootName : repo.repository
            let short = String(repo.before.prefix(7))
            let mode = repo.undoResetMode ?? (repo.commitOnly ? "--soft" : "--keep")
            let explanation = switch mode {
            case "--soft": "Move \(name) back to \(short). The commit's changes come back staged."
            case "--mixed": "Move \(name) back to \(short). Your files stay as they are, so the commits simply come back."
            default: "Move \(name) back to \(short), keeping any local edits (git refuses if they'd be overwritten)."
            }
            var steps = [PlanStep(repository: repo.repository, arguments: ["reset", mode, short], explanation: explanation, risk: .caution)]
            // A parent's undone commit recorded new pointers: put those index entries back too.
            let children = moved.filter { $0.parent == repo.repository }
                .map { repo.repository.isEmpty ? $0.repository : String($0.repository.dropFirst(repo.repository.count + 1)) }
            if repo.commitOnly, repo.undoResetMode == nil, !children.isEmpty {
                steps.append(PlanStep(repository: repo.repository, arguments: ["reset", "-q", short, "--"] + children.sorted(),
                                      explanation: "Unstage the pointers that commit recorded, since those submodules go back too.",
                                      risk: .safe))
            }
            if repo.afterBranch != repo.beforeBranch {
                if let branch = repo.beforeBranch {
                    steps.append(PlanStep(repository: repo.repository, arguments: ["switch", branch],
                                          explanation: "Go back to \(branch).", risk: .caution))
                } else {
                    steps.append(PlanStep(repository: repo.repository, arguments: ["switch", "--detach", short],
                                          explanation: "Go back to the detached HEAD at \(short), as before.", risk: .caution))
                }
                if let created = repo.afterBranch, !repo.branchesBefore.contains(created) {
                    steps.append(PlanStep(repository: repo.repository, arguments: ["branch", "-D", created],
                                          explanation: "Delete \(created), which this action created. Its commits are the ones being undone.",
                                          risk: .destructive))
                }
            }
            return PlanStage(repository: repo.repository, summary: "undo", steps: steps)
        }
        return Plan(title: "Undo “\(point.title)”", projectRoot: root, stages: stages)
    }
}
