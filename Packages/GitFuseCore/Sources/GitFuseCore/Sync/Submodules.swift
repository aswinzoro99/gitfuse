import Foundation

// MARK: - Reading branches

extension GitReader {
    /// `.gitmodules` branches of `parent`'s submodules as of `revision`, keyed by path relative to the project root.
    /// `.` (git's "same name as the parent's branch") is resolved with `parentBranch`.
    func followBranches(of parent: String, revision: String, parentBranch: String?) async -> [String: String] {
        guard let result = await run(parent, ["config", "--blob", "\(revision):.gitmodules", "-z", "--get-regexp",
                                              #"^submodule\..*\.(path|branch)$"#], accepted: [0, 1, 128]),
              result.succeeded
        else { return [:] }
        var branches: [String: String] = [:]
        for entry in Gitmodules.parse(result.stdout) {
            guard let branch = entry.branch else { continue }
            let path = parent.isEmpty ? entry.path : parent + "/" + entry.path
            if branch == "." {
                if let parentBranch { branches[path] = parentBranch }
            } else {
                branches[path] = branch
            }
        }
        return branches
    }

    /// The commit a ref points at, or nil when it doesn't exist.
    func commit(_ repository: String, _ ref: String) async -> String? {
        guard let result = await run(repository, ["rev-parse", "--verify", "--quiet", ref + "^{commit}"], accepted: [0, 1]),
              result.succeeded
        else { return nil }
        return result.trimmedStdout
    }

    /// The local branch `name`'s commit, or nil when there's no such branch.
    func localBranch(_ repository: String, _ name: String) async -> String? {
        await commit(repository, "refs/heads/\(name)")
    }

    /// The remote-tracking branch for `name` (`origin/release/12_nov`): the branch's configured remote, else
    /// `origin`, else the first remote that has it.
    func remoteBranch(_ repository: String, _ name: String) async -> (ref: String, commit: String)? {
        let configured = await config(repository, "branch.\(name).remote")
        var candidates = await remotes(repository)
        if let configured { candidates.insert(configured, at: 0) }
        if let origin = candidates.firstIndex(of: "origin"), configured == nil { candidates.insert(candidates.remove(at: origin), at: 0) }
        for remote in candidates {
            if let commit = await commit(repository, "refs/remotes/\(remote)/\(name)") { return ("\(remote)/\(name)", commit) }
        }
        return nil
    }

    /// Local branches pointing exactly at `commit`.
    func branches(_ repository: String, at commit: String) async -> [String] {
        guard let text = await text(repository, ["for-each-ref", "--format=%(refname:short)", "--points-at", commit, "refs/heads/"]) else {
            return []
        }
        return text.split(separator: "\n").map(String.init)
    }

    /// `rev-list --count <arguments>` (0 when git can't answer).
    func count(_ repository: String, _ arguments: [String]) async -> Int {
        Int(await text(repository, ["rev-list", "--count"] + arguments) ?? "") ?? 0
    }
}

// MARK: - Moving one submodule to the commit its parent records

/// How Sync (and Pull, for submodules) puts one submodule at the commit its parent records, on a branch when there's a
/// sensible one, the way someone careful would by hand:
///
/// - Already there: nothing (Sync also puts a detached checkout back on its branch when the branch is at that commit).
/// - The submodule has commits the parent doesn't record yet (new work): left alone, the parent should record them.
/// - Otherwise it moves, preferring a branch: the branch `.gitmodules` names (else the one it's on), fast-forwarded to
///   the commit, or created there from the remote branch that has it; else a branch already at the commit; else
///   the commit itself, without a branch (what `git submodule update` does).
/// - Never moves a branch backwards, never leaves commits that aren't on any branch, and leaves a submodule alone when
///   it has unpushed commits that the parent's commit doesn't include (work in progress). git itself refuses to
///   overwrite uncommitted changes.
enum SubmoduleMove {
    enum Outcome: Sendable {
        case inPlace
        case moves(PlanStage, note: SyncCheck?)
        case leftAlone(SyncCheck)
    }

    static func plan(submodule: String, parentName: String, target: String, status: RepoStatus, follow: String?,
                     attachWhenInPlace: Bool, reader: GitReader) async -> Outcome {
        guard let head = status.headCommit else { return .inPlace }
        let short = String(target.prefix(7))
        let current = status.branch
        let branch = follow ?? current
        func step(_ arguments: [String], _ explanation: String) -> PlanStep {
            PlanStep(repository: submodule, arguments: arguments, explanation: explanation)
        }
        func stage(_ summary: String, _ steps: [PlanStep], note: SyncCheck? = nil) -> Outcome {
            .moves(PlanStage(repository: submodule, summary: summary, steps: steps), note: note)
        }

        if head == target {
            guard attachWhenInPlace, current == nil, let branch else { return .inPlace }
            if let local = await reader.localBranch(submodule, branch) {
                guard local == target else { return .inPlace }
                return stage("Back on \(branch)", [step(["switch", branch], "\(branch) is at \(short) already: put \(submodule) back on it (no files change).")])
            }
            if let remote = await reader.remoteBranch(submodule, branch), await reader.isAncestor(submodule, target, remote.commit) == true {
                return stage("Back on \(branch)", [
                    step(["switch", "-c", branch, target], "Create \(branch) at \(short), where \(submodule) already is, and switch to it (no files change)."),
                    step(["branch", "--set-upstream-to=\(remote.ref)", branch], "Make \(branch) track \(remote.ref), so pulls and pushes know where to go."),
                ])
            }
            return .inPlace
        }

        guard await reader.hasCommit(submodule, target) else {
            return .leftAlone(SyncCheck(kind: .fetchFailed(repository: submodule), level: .warning,
                                        title: "\(submodule) doesn't have the commit \(parentName) uses (\(short))",
                                        detail: "Fetch it (Fetch all) and try again; GitFuse leaves it where it is for now."))
        }
        // New work in the submodule that the parent doesn't record yet: the parent should record it, not lose it.
        if await reader.isAncestor(submodule, target, head) == true {
            let ahead = await reader.count(submodule, ["\(target)..\(head)"])
            return .leftAlone(SyncCheck(kind: .localCommitsKept(repository: submodule), level: .warning,
                                        title: "\(submodule) has \(ahead == 1 ? "1 commit" : "\(ahead) commits") \(parentName) doesn't use yet",
                                        detail: "GitFuse leaves it as it is. Commit \(parentName) to record \(ahead == 1 ? "it" : "them")."))
        }
        let isBehind = await reader.isAncestor(submodule, head, target) == true
        if !isBehind {
            if current == nil {
                let lost = await reader.count(submodule, [head, "--not", "--branches", "--remotes"])
                if lost > 0 {
                    return .leftAlone(SyncCheck(kind: .localCommitsKept(repository: submodule), level: .warning,
                                                title: "\(submodule) has \(lost == 1 ? "1 commit" : "\(lost) commits") that aren't on any branch",
                                                detail: "Moving it would leave \(lost == 1 ? "that commit" : "them") hard to find. Put \(lost == 1 ? "it" : "them") on a branch first (Branches › New Branch)."))
                }
            } else if !(await reader.remotes(submodule)).isEmpty {
                let unpushed = await reader.count(submodule, [head, "--not", "--remotes", target])
                if unpushed > 0 {
                    return .leftAlone(SyncCheck(kind: .localCommitsKept(repository: submodule), level: .warning,
                                                title: "\(submodule) has \(unpushed == 1 ? "1 unpushed commit" : "\(unpushed) unpushed commits") on \(current!)",
                                                detail: "\(parentName) uses a different commit (\(short)). GitFuse leaves \(submodule) on your work; push or record it, or switch it yourself."))
                }
            }
        }
        let verb = isBehind ? "Fast-forward" : "Move"

        if let branch {
            if let local = await reader.localBranch(submodule, branch) {
                if local == target {
                    return stage("Checkout \(branch)", [step(["switch", branch], "\(branch) is at \(short), the commit \(parentName) uses: checkout \(branch) in \(submodule).")])
                }
                if await reader.isAncestor(submodule, local, target) == true {
                    var steps: [PlanStep] = []
                    if current != branch {
                        steps.append(step(["switch", branch], "Switch \(submodule) to \(branch), the branch it follows."))
                    }
                    steps.append(step(["merge", "--ff-only", target],
                                      "Fast-forward \(branch) to \(short), the commit \(parentName) uses. Nothing local is rewritten."))
                    return stage("\(branch) → \(short)", steps)
                }
                return stage("\(short), without a branch", [
                    step(["switch", "--detach", target], "\(verb) \(submodule) to \(short), the commit \(parentName) uses, without a branch: "
                         + "\(branch) has commits after it, and GitFuse never moves a branch backwards."),
                ], note: SyncCheck(kind: .detachedHead(repository: submodule), level: .warning,
                                   title: "\(submodule) will be at \(short) without a branch",
                                   detail: "Your \(branch) has commits after the one \(parentName) uses, so it stays as it is. If you commit in \(submodule), GitFuse asks for a branch first."))
            }
            if let remote = await reader.remoteBranch(submodule, branch), await reader.isAncestor(submodule, target, remote.commit) == true {
                return stage("New \(branch) at \(short)", [
                    step(["switch", "-c", branch, target], "Create \(branch) at \(short), the commit \(parentName) uses, and switch \(submodule) to it."),
                    step(["branch", "--set-upstream-to=\(remote.ref)", branch], "Make \(branch) track \(remote.ref), so pulls and pushes know where to go."),
                ])
            }
        }
        if let existing = await reader.branches(submodule, at: target).first {
            return stage("Checkout \(existing)", [step(["switch", existing], "\(existing) is at \(short), the commit \(parentName) uses: checkout \(existing) in \(submodule).")])
        }
        let wasOn = current.map { " It was on \($0); that branch keeps its commits." } ?? ""
        return stage("\(short), without a branch", [
            step(["switch", "--detach", target], "\(verb) \(submodule) to \(short), the commit \(parentName) uses. No branch has it, so it's checked out on its own.\(wasOn)"),
        ], note: current == nil ? nil : SyncCheck(kind: .detachedHead(repository: submodule), level: .warning,
                                                   title: "\(submodule) will be at \(short) without a branch",
                                                   detail: "No branch of \(submodule) is at that commit. If you commit in \(submodule), GitFuse asks for a branch first."))
    }
}

// MARK: - Sync submodules

/// "Sync submodules" (`git submodule update`, done carefully): every submodule at the commit its parent records, on
/// its branch where possible (see `SubmoduleMove`). Parents first, so nested submodules follow their parent's new
/// commit.
public enum SubmoduleSyncPlanner {
    /// - Parameters:
    ///   - only: A submodule's path to sync just that one; nil (or the root) for every submodule.
    ///   - afterUpdate: Run as the last step when something moves (Project Settings, e.g. `flutter pub get`).
    public static func draft(_ snapshot: ProjectStatusSnapshot, runner: GitRunner, action: ActionContext, rootName: String,
                             settings: ProjectSettings = ProjectSettings(), only: String? = nil,
                             afterUpdate: ToolCommand? = nil) async -> SyncDraft {
        let graph = snapshot.graph
        let reader = GitReader(runner: runner, root: graph.root, action: action)
        let name = { (path: String) in path.isEmpty ? rootName : path }
        let scope = only.flatMap { $0.isEmpty ? nil : $0 }
        var checks: [SyncCheck] = []
        var stages: [PlanStage] = []
        var matching = 0
        var targets: [String: String] = [:]
        for node in graph.initialized { if let head = snapshot.statuses[node.path]?.headCommit { targets[node.path] = head } }
        var followByParent: [String: [String: String]] = [:]

        let levels = Dictionary(grouping: graph.depthFirst.filter { !$0.isRoot }, by: \.depth).sorted { $0.key < $1.key }
        for (_, nodes) in levels {
            let candidates = nodes.filter { node in
                !settings.isLeftAlone(node.path) && (scope == nil || node.path == scope)
            }
            for node in candidates where !node.isInitialized {
                checks.append(SyncCheck(kind: .notInitialized(repository: node.path), level: .warning,
                                        title: "\(node.path) isn't initialized yet",
                                        detail: "Initialize it first (Repository › Initialize Submodules…), then update it."))
            }
            // Each parent's .gitmodules branches, read once, at the commit the parent will be at.
            for parent in Set(candidates.compactMap(\.parentPath)) where followByParent[parent] == nil {
                guard let revision = targets[parent] else { continue }
                followByParent[parent] = await reader.followBranches(of: parent, revision: revision,
                                                                     parentBranch: snapshot.statuses[parent]?.branch)
            }
            let outcomes = await withTaskGroup(of: (String, String?, SubmoduleMove.Outcome?).self) { group in
                for node in candidates where node.isInitialized {
                    guard let parent = node.parentPath, let status = snapshot.statuses[node.path],
                          let parentTarget = targets[parent]
                    else { continue }
                    let follow = followByParent[parent]?[node.path]
                    let parentName = name(parent)
                    group.addTask {
                        let recorded = await reader.gitlinks(parent, revision: parentTarget, paths: [node.pathInParent])[node.pathInParent]
                        guard let recorded else { return (node.path, nil, nil) }
                        let outcome = await SubmoduleMove.plan(submodule: node.path, parentName: parentName, target: recorded,
                                                               status: status, follow: follow, attachWhenInPlace: true, reader: reader)
                        return (node.path, recorded, outcome)
                    }
                }
                return await group.reduce(into: [(String, String?, SubmoduleMove.Outcome?)]()) { $0.append($1) }
            }
            let order = Dictionary(uniqueKeysWithValues: graph.depthFirst.enumerated().map { ($1.path, $0) })
            for (path, recorded, outcome) in outcomes.sorted(by: { (order[$0.0] ?? 0) < (order[$1.0] ?? 0) }) {
                guard let outcome else { continue }
                switch outcome {
                case .inPlace:
                    matching += 1
                case .moves(let stage, let note):
                    stages.append(stage)
                    if let recorded { targets[path] = recorded }
                    if let note { checks.append(note) }
                    if snapshot.statuses[path]?.isClean == false {
                        checks.append(dirtyCheck(path))
                    }
                case .leftAlone(let check):
                    checks.append(check)
                }
            }
        }
        if matching > 0 {
            checks.append(SyncCheck(kind: .nothingToDo, level: .passed,
                                    title: matching == 1 ? "1 submodule already matches" : "\(matching) submodules already match",
                                    detail: "They're at the commit their parent uses."))
        } else if stages.isEmpty, !checks.contains(where: { $0.level != .passed }) {
            checks.append(SyncCheck(kind: .nothingToDo, level: .passed, title: "Every submodule matches",
                                    detail: "Each one is at the commit its parent uses."))
        }
        if !stages.isEmpty, let afterUpdate { stages.append(afterUpdateStage(afterUpdate, rootName: rootName)) }
        let title = scope.map { "Update \($0)" } ?? "Update submodules"
        return SyncDraft(plan: Plan(title: title, projectRoot: graph.root, stages: stages), checks: checks)
    }

    static func dirtyCheck(_ path: String) -> SyncCheck {
        SyncCheck(kind: .leftBehind(repository: path), level: .warning, title: "\(path) has uncommitted changes",
                  detail: "git keeps them while moving, unless the move would overwrite them; then it stops there and nothing is lost.")
    }
}

/// The project's "after versions change" command as a plan's last stage.
func afterUpdateStage(_ tool: ToolCommand, rootName: String) -> PlanStage {
    PlanStage(repository: "", summary: tool.commandLine, steps: [
        PlanStep(repository: "", tool: tool,
                 explanation: "Run \(tool.commandLine) in \(rootName), since repositories moved to other commits (Project Settings › After versions change)."),
    ])
}

// MARK: - Update submodules to their branch's latest commit

/// "Update submodules": each submodule to the newest commit of the branch it follows (`.gitmodules` `branch`, else the
/// one it's on) on its remote, fast-forward only, then the new commits are staged in the parents so they can be
/// committed ("Bump …"). What `git submodule update --remote` does, but on the branch instead of a detached HEAD.
/// Fetch first; a submodule on another branch, or with local commits on its branch, is left alone and said so.
public enum SubmoduleUpdatePlanner {
    public static func draft(_ snapshot: ProjectStatusSnapshot, runner: GitRunner, action: ActionContext, rootName: String,
                             settings: ProjectSettings = ProjectSettings(), only: String? = nil,
                             afterUpdate: ToolCommand? = nil) async -> SyncDraft {
        let graph = snapshot.graph
        let reader = GitReader(runner: runner, root: graph.root, action: action)
        let scope = only.flatMap { $0.isEmpty ? nil : $0 }
        let nodes = graph.submodules.filter { node in
            node.isInitialized && !settings.isLeftAlone(node.path) && (scope == nil || node.path == scope)
        }
        enum Result: Sendable {
            case upToDate
            case moves(PlanStage, commits: Int, branch: String)
            case skipped(SyncCheck)
        }
        let results = await withTaskGroup(of: (String, Result).self) { group in
            for node in nodes {
                guard let status = snapshot.statuses[node.path], let head = status.headCommit else { continue }
                let parentBranch = node.parentPath.flatMap { snapshot.statuses[$0]?.branch }
                let follow = node.followBranch.flatMap { $0 == "." ? parentBranch : $0 }
                group.addTask {
                    let path = node.path
                    func step(_ arguments: [String], _ explanation: String) -> PlanStep {
                        PlanStep(repository: path, arguments: arguments, explanation: explanation)
                    }
                    guard let branch = follow ?? status.branch else {
                        return (path, .skipped(SyncCheck(kind: .detachedHead(repository: path), level: .warning,
                                                         title: "\(path) has no branch to follow",
                                                         detail: "It isn't on a branch and .gitmodules doesn't name one. Put it on a branch, or add `branch = <name>` for it in .gitmodules.")))
                    }
                    if let current = status.branch, current != branch {
                        return (path, .skipped(SyncCheck(kind: .cannotFastForward(repository: path), level: .warning,
                                                         title: "\(path) is on \(current), not \(branch)",
                                                         detail: ".gitmodules says it follows \(branch). GitFuse leaves your branch alone; switch it in Branches if you want the update.")))
                    }
                    guard let remote = await reader.remoteBranch(path, branch) else {
                        return (path, .skipped(SyncCheck(kind: .fetchFailed(repository: path), level: .warning,
                                                         title: "\(path): no \(branch) on its remote",
                                                         detail: "Fetch it, or check the branch name in .gitmodules.")))
                    }
                    let isCurrent = head == remote.commit ? true : (await reader.isAncestor(path, remote.commit, head) == true)
                    if isCurrent {
                        guard status.branch == nil else { return (path, .upToDate) }
                        // Up to date but detached: put it on its branch when that changes no files.
                        if let local = await reader.localBranch(path, branch) {
                            return (path, local == head
                                ? .moves(PlanStage(repository: path, summary: "Back on \(branch)", steps: [
                                    step(["switch", branch], "\(branch) is where \(path) already is: put it back on the branch (no files change)."),
                                ]), commits: 0, branch: branch)
                                : .upToDate)
                        }
                        return (path, head == remote.commit
                            ? .moves(PlanStage(repository: path, summary: "Back on \(branch)", steps: [
                                step(["switch", "-c", branch, "--track", remote.ref], "Create \(branch) tracking \(remote.ref), where \(path) already is (no files change)."),
                            ]), commits: 0, branch: branch)
                            : .upToDate)
                    }
                    if status.branch == nil {
                        let lost = await reader.count(path, [head, "--not", "--branches", "--remotes"])
                        if lost > 0 {
                            return (path, .skipped(SyncCheck(kind: .localCommitsKept(repository: path), level: .warning,
                                                             title: "\(path) has \(lost == 1 ? "1 commit" : "\(lost) commits") that aren't on any branch",
                                                             detail: "Updating would leave \(lost == 1 ? "it" : "them") hard to find. Put \(lost == 1 ? "it" : "them") on a branch first.")))
                        }
                    }
                    let commits = await reader.count(path, ["\(head)..\(remote.commit)"])
                    let incoming = commits == 1 ? "1 new commit" : "\(commits) new commits"
                    if let local = await reader.localBranch(path, branch) {
                        let canFastForward = local == remote.commit ? true : (await reader.isAncestor(path, local, remote.commit) == true)
                        guard canFastForward else {
                            return (path, .skipped(SyncCheck(kind: .cannotFastForward(repository: path), level: .warning,
                                                             title: "\(path): \(branch) and \(remote.ref) have both moved on",
                                                             detail: "Your \(branch) has commits \(remote.ref) doesn't. Merge or rebase it in Branches.")))
                        }
                        var steps: [PlanStep] = []
                        if status.branch != branch {
                            steps.append(step(["switch", branch], "Switch \(path) to \(branch), the branch it follows."))
                        }
                        if local != remote.commit || status.branch != branch {
                            steps.append(step(["merge", "--ff-only", remote.ref],
                                              "Fast-forward \(branch) to \(remote.ref): \(incoming). Nothing local is rewritten."))
                        }
                        return (path, .moves(PlanStage(repository: path, summary: "\(branch): \(incoming)", steps: steps), commits: commits, branch: branch))
                    }
                    return (path, .moves(PlanStage(repository: path, summary: "\(branch): \(incoming)", steps: [
                        step(["switch", "-c", branch, "--track", remote.ref], "Create \(branch) at \(remote.ref) (\(incoming)), tracking it, and switch \(path) to it."),
                    ]), commits: commits, branch: branch))
                }
            }
            return await group.reduce(into: [String: Result]()) { $0[$1.0] = $1.1 }
        }

        var checks: [SyncCheck] = []
        var stages: [PlanStage] = []
        var upToDate = 0
        var moved: [RepoNode] = []
        for node in graph.depthFirst {
            guard let result = results[node.path] else { continue }
            switch result {
            case .upToDate:
                upToDate += 1
            case .moves(let stage, let commits, _):
                stages.append(stage)
                if commits > 0 { moved.append(node) }
                if snapshot.statuses[node.path]?.isClean == false { checks.append(SubmoduleSyncPlanner.dirtyCheck(node.path)) }
            case .skipped(let check):
                checks.append(check)
            }
        }
        // Stage the new commits in each parent, deepest first, so committing records them.
        let byParent = Dictionary(grouping: moved.filter { $0.parentPath.map { !settings.isLeftAlone($0) } ?? false },
                                  by: { $0.parentPath! })
        for parent in byParent.keys.sorted(by: { (graph[$0]?.depth ?? 0) > (graph[$1]?.depth ?? 0) || ((graph[$0]?.depth ?? 0) == (graph[$1]?.depth ?? 0) && $0 < $1) }) {
            let children = byParent[parent]!
            let parentName = parent.isEmpty ? rootName : parent
            stages.append(PlanStage(repository: parent, summary: "Stage \(children.count == 1 ? "1 new submodule commit" : "\(children.count) new submodule commits")", steps: [
                PlanStep(repository: parent, arguments: ["--literal-pathspecs", "add", "--"] + children.map(\.pathInParent),
                         explanation: "Stage \(children.map(\.path).joined(separator: ", "))'s new commit\(children.count == 1 ? "" : "s") in \(parentName). "
                            + "They show up checked in Changes; commit \(parentName) to share them."),
            ]))
        }
        if upToDate > 0 {
            checks.append(SyncCheck(kind: .nothingToDo, level: .passed,
                                    title: upToDate == 1 ? "1 submodule is up to date" : "\(upToDate) submodules are up to date",
                                    detail: "Already at the newest commit of the branch they follow."))
        }
        if stages.isEmpty, upToDate == 0, checks.isEmpty {
            checks.append(SyncCheck(kind: .nothingToDo, level: .passed, title: "Nothing to update", detail: "There are no submodules to update."))
        }
        if !moved.isEmpty, let afterUpdate { stages.append(afterUpdateStage(afterUpdate, rootName: rootName)) }
        let title = scope.map { "Update \($0)" } ?? "Update submodules"
        return SyncDraft(plan: Plan(title: title, projectRoot: graph.root, stages: stages), checks: checks)
    }
}

// MARK: - Set up (initialize) submodules

/// "Set up submodules": clones the submodules that were never initialized, at the commits their parents record
/// (`git submodule update --init --recursive`), one command per parent.
public enum SubmoduleSetupPlanner {
    public static func plan(_ graph: RepoGraph, rootName: String, settings: ProjectSettings = ProjectSettings(),
                            only: String? = nil) -> Plan {
        let scope = only.flatMap { $0.isEmpty ? nil : $0 }
        let missing = graph.submodules.filter { node in
            !node.isInitialized && !settings.isLeftAlone(node.path) && (scope == nil || node.path == scope)
                && (node.parentPath.flatMap { graph[$0]?.isInitialized } ?? false)
        }
        let byParent = Dictionary(grouping: missing, by: { $0.parentPath! })
        let stages = byParent.keys.sorted().map { parent -> PlanStage in
            let children = byParent[parent]!
            let parentName = parent.isEmpty ? rootName : parent
            return PlanStage(repository: parent, summary: "Set up \(children.count == 1 ? "1 submodule" : "\(children.count) submodules")", steps: [
                PlanStep(repository: parent, arguments: ["submodule", "update", "--init", "--recursive", "--"] + children.map(\.pathInParent),
                         explanation: "Download \(children.map(\.path).joined(separator: ", ")) from \(children.count == 1 ? "its" : "their") remote\(children.count == 1 ? "" : "s") "
                            + "and check out the commit \(parentName) uses (and any submodules inside). They start without a branch; Sync puts them on theirs."),
            ])
        }
        return Plan(title: scope.map { "Set up \($0)" } ?? "Set up submodules", projectRoot: graph.root, stages: stages)
    }
}
