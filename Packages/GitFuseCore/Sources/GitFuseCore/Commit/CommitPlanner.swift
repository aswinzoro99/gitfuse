import Foundation

/// How to get a submodule off a detached HEAD before committing in it. The owner chooses every time.
public enum DetachedFix: Hashable, Sendable {
    /// `git switch -c <name>`: a new branch at the current commit.
    case createBranch(String)
    /// `git switch <name>`: an existing branch that already points at the current commit.
    case switchTo(String)
}

/// What the owner asked for: one message (which pre-fills every repo), per-repo edits, repos left out, and the fixes
/// they picked.
public struct CommitRequest: Hashable, Sendable {
    public var message: String
    /// Repository path → its own message (overrides the pre-filled one).
    public var messages: [String: String]
    /// Repositories the owner left out of this commit.
    public var excluded: Set<String>
    public var detachedFixes: [String: DetachedFix]
    /// Submodules whose existing, unrecorded commits the parent should record too ("Record them too").
    public var extraPointers: Set<String>

    public init(message: String, messages: [String: String] = [:], excluded: Set<String> = [],
                detachedFixes: [String: DetachedFix] = [:], extraPointers: Set<String> = []) {
        self.message = message
        self.messages = messages
        self.excluded = excluded
        self.detachedFixes = detachedFixes
        self.extraPointers = extraPointers
    }
}

/// Facts about a repository that status doesn't give (read with `CommitProbe`).
public struct RepoCommitFacts: Hashable, Sendable {
    /// `user.email` resolves for this repository (global, local or includeIf config).
    public var hasEmail: Bool
    /// "merge", "rebase", "cherry-pick", "revert" when one is in progress.
    public var operationInProgress: String?
    /// Local branches pointing at HEAD (offered as "switch to" fixes for a detached HEAD).
    public var branchesAtHead: [String]
    /// Commit hooks that will run (pre-commit, commit-msg…).
    public var hooks: [String]

    public init(hasEmail: Bool = true, operationInProgress: String? = nil, branchesAtHead: [String] = [], hooks: [String] = []) {
        self.hasEmail = hasEmail
        self.operationInProgress = operationInProgress
        self.branchesAtHead = branchesAtHead
        self.hooks = hooks
    }
}

/// One pre-flight check result.
public struct PreflightItem: Identifiable, Hashable, Sendable {
    public enum Level: Int, Hashable, Sendable, Comparable {
        /// The plan can't run until this is resolved.
        case blocked
        /// Worth a look; the plan can run.
        case attention
        /// Was a problem; the chosen fix is a step in the plan.
        case fixed
        case passed

        public static func < (lhs: Level, rhs: Level) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    public enum Kind: Hashable, Sendable {
        case detachedHead(repository: String, branchesAtHead: [String])
        case operationInProgress(repository: String)
        case conflicts(repository: String)
        case missingEmail(repository: String)
        case emptyMessage(repository: String)
        case pointerWouldGoBack(submodule: String)
        case pointerUnverified(submodule: String)
        case olderThanUpstream(submodule: String)
        case parentLeftOut(repository: String, parent: String)
        case changesLeftOut(repository: String)
        case unrecordedCommits(submodule: String)
        case hooks(repository: String)
        case allForward
        case allOnBranches
    }

    public var kind: Kind
    public var level: Level
    public var title: String
    public var detail: String

    public var id: Kind { kind }
}

/// One repository's part of the commit, for the plan card.
public struct CommitStage: Identifiable, Hashable, Sendable {
    public var repository: String
    public var name: String
    public var branch: String?
    public var detachedFix: DetachedFix?
    /// Files staged in this repository (what its commit contains besides pointers).
    public var stagedFiles: Int
    /// Submodules (paths relative to the root) whose new commits this repository records.
    public var recordedSubmodules: [String]
    /// Only records submodule pointers (no files of its own).
    public var isPointerOnly: Bool
    public var message: String
    public var hooks: [String]
    public var planStage: PlanStage

    public var id: String { repository }
}

/// The commit plan for a request: stages deepest-first, pre-flight results, and the plan to approve.
public struct CommitDraft: Sendable {
    public var stages: [CommitStage]
    public var items: [PreflightItem]
    /// Repositories that could take part (have something staged), whether included or left out.
    public var candidates: [String]
    public var plan: Plan

    public var isBlocked: Bool { items.contains { $0.level == .blocked } || stages.isEmpty }
    public var commandCount: Int { plan.steps.count }
}

/// Builds the cascade commit: each repository with staged changes commits, deepest first; each parent then records
/// its submodules' new commits (`git add <submodule>`), up to the root. Nothing here runs git; it works from the
/// status snapshot and the probed facts.
public enum CommitPlanner {
    /// Repositories with something staged: files, or a submodule pointer that differs from the last commit.
    public static func stagedRepositories(_ snapshot: ProjectStatusSnapshot) -> [String] {
        snapshot.graph.initialized.map(\.path).filter { path in
            if snapshot.statuses[path]?.changes.contains(where: \.hasStagedChanges) == true { return true }
            return (snapshot.graph[path]?.children ?? []).contains { snapshot.pointers[$0]?.staged != nil }
        }
    }

    /// Repositories that would commit for this request, deepest first (before fixes and messages).
    public static func includedRepositories(_ snapshot: ProjectStatusSnapshot, request: CommitRequest) -> [String] {
        let graph = snapshot.graph
        var included = Set(stagedRepositories(snapshot)).subtracting(request.excluded)
        for submodule in request.extraPointers {
            if let parent = graph[submodule]?.parentPath, !request.excluded.contains(parent) { included.insert(parent) }
        }
        // Cascade: a committed submodule's parent records its new commit, up to the root (unless left out).
        var queue = Array(included)
        while let path = queue.popLast() {
            guard let parent = graph[path]?.parentPath, !request.excluded.contains(parent), !included.contains(parent) else { continue }
            included.insert(parent)
            queue.append(parent)
        }
        let order = Dictionary(uniqueKeysWithValues: graph.depthFirst.enumerated().map { ($1.path, $0) })
        return included.sorted { lhs, rhs in
            let left = graph[lhs]?.depth ?? 0
            let right = graph[rhs]?.depth ?? 0
            return left != right ? left > right : (order[lhs] ?? 0) < (order[rhs] ?? 0)
        }
    }

    public static func draft(_ snapshot: ProjectStatusSnapshot, facts: [String: RepoCommitFacts], request: CommitRequest,
                             rootName: String) -> CommitDraft {
        let graph = snapshot.graph
        let included = includedRepositories(snapshot, request: request)
        let includedSet = Set(included)
        let name = { (path: String) in path.isEmpty ? rootName : path }
        var items: [PreflightItem] = []
        var stages: [CommitStage] = []

        for path in included {
            guard let node = graph[path] else { continue }
            let status = snapshot.statuses[path]
            let repoFacts = facts[path] ?? RepoCommitFacts()
            let stagedFiles = status?.changes.filter(\.hasStagedChanges).count ?? 0
            let userStagedPointers = node.children.filter { snapshot.pointers[$0]?.staged != nil }
            let recorded = node.children.filter { includedSet.contains($0) || request.extraPointers.contains($0) }
            let allRecorded = Array(Set(recorded + userStagedPointers)).sorted()
            let isPointerOnly = stagedFiles == 0 && userStagedPointers.isEmpty
            let pointerNames = recorded.compactMap { graph[$0]?.pathInParent }
            let defaultMessage = isPointerOnly && !pointerNames.isEmpty
                ? "Bump \(pointerNames.joined(separator: ", "))"
                : request.message
            let message = request.messages[path] ?? defaultMessage

            var steps: [PlanStep] = []
            let fix = request.detachedFixes[path]
            if status?.isDetached == true {
                switch fix {
                case .createBranch(let branch)?:
                    steps.append(PlanStep(repository: path, arguments: ["switch", "-c", branch],
                                          explanation: "Create branch \(branch) at the current commit and move onto it, so the commit lands on a branch.",
                                          risk: .caution))
                case .switchTo(let branch)?:
                    steps.append(PlanStep(repository: path, arguments: ["switch", branch],
                                          explanation: "Move onto \(branch), which already points at this commit.", risk: .caution))
                case nil:
                    items.append(PreflightItem(
                        kind: .detachedHead(repository: path, branchesAtHead: repoFacts.branchesAtHead), level: .blocked,
                        title: "\(name(path)) is on a detached HEAD at \(String((status?.headCommit ?? "").prefix(7)))",
                        detail: "A commit here belongs to no branch and can be lost the next time the submodule is updated. "
                            + "Pick a branch for it."
                    ))
                }
                if let fix {
                    let branch = switch fix { case .createBranch(let name), .switchTo(let name): name }
                    items.append(PreflightItem(kind: .detachedHead(repository: path, branchesAtHead: repoFacts.branchesAtHead),
                                               level: .fixed, title: "\(name(path)) moves onto \(branch) before committing",
                                               detail: "It was on a detached HEAD; the fix is the first command of its step."))
                }
            }
            if !pointerNames.isEmpty {
                steps.append(PlanStep(repository: path, arguments: ["--literal-pathspecs", "add", "--"] + pointerNames,
                                      explanation: "Stage the new commits of \(pointerNames.joined(separator: ", ")) in \(name(path))."))
            }
            steps.append(PlanStep(repository: path, arguments: ["commit", "-m", message],
                                  explanation: isPointerOnly ? "Commit the submodules' new commits." : "Commit what's staged in \(name(path))."))

            let summary: String = {
                var parts: [String] = []
                if stagedFiles > 0 { parts.append(stagedFiles == 1 ? "1 file" : "\(stagedFiles) files") }
                if !allRecorded.isEmpty { parts.append(allRecorded.count == 1 ? "1 submodule" : "\(allRecorded.count) submodules") }
                return isPointerOnly ? "submodules only" : parts.joined(separator: " + ")
            }()
            stages.append(CommitStage(
                repository: path, name: name(path), branch: status?.branch, detachedFix: fix, stagedFiles: stagedFiles,
                recordedSubmodules: allRecorded, isPointerOnly: isPointerOnly, message: message, hooks: repoFacts.hooks,
                planStage: PlanStage(repository: path, summary: summary, steps: steps)
            ))

            // Blocking states.
            if let operation = repoFacts.operationInProgress {
                items.append(PreflightItem(kind: .operationInProgress(repository: path), level: .blocked,
                                           title: "A \(operation) is in progress in \(name(path))",
                                           detail: "Finish or abort it in Terminal first; committing now would conclude it in a way you may not expect."))
            }
            if (status?.conflicted ?? 0) > 0 {
                items.append(PreflightItem(kind: .conflicts(repository: path), level: .blocked,
                                           title: "\(name(path)) has unresolved conflicts",
                                           detail: "Resolve them (and stage the files) before committing."))
            }
            if message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                items.append(PreflightItem(kind: .emptyMessage(repository: path), level: .blocked,
                                           title: "\(name(path)) needs a commit message", detail: "Write one in its step below."))
            }
            if !repoFacts.hasEmail {
                items.append(PreflightItem(kind: .missingEmail(repository: path), level: .attention,
                                           title: "No commit email is set for \(name(path))",
                                           detail: "git will guess one from this Mac, or refuse. Set it with: git -C \(path.isEmpty ? "." : path) config user.email you@example.com"))
            }
            if !repoFacts.hooks.isEmpty {
                items.append(PreflightItem(kind: .hooks(repository: path), level: .passed,
                                           title: "\(name(path)) runs \(repoFacts.hooks.joined(separator: ", "))",
                                           detail: "Hooks run normally; if one fails, the plan stops there."))
            }

            // Pointers this repository records.
            for submodule in allRecorded {
                guard let report = snapshot.pointers[submodule] else { continue }
                if report.commitsBehind > 0 {
                    items.append(PreflightItem(
                        kind: .pointerWouldGoBack(submodule: submodule), level: .blocked,
                        title: "\(name(path)) would go back to an older commit of \(submodule)",
                        detail: "Its checkout is \(report.commitsBehind == 1 ? "1 commit" : "\(report.commitsBehind) commits") behind the commit \(name(path)) uses, "
                            + "so \(name(path))'s commit would drop \(report.commitsBehind == 1 ? "it" : "them"). Update \(submodule) first, or leave it out."
                    ))
                } else if report.unknownReasons.contains(.recordedCommitMissing) {
                    items.append(PreflightItem(kind: .pointerUnverified(submodule: submodule), level: .attention,
                                               title: "GitFuse can't check \(submodule)",
                                               detail: "\(name(path)) records a commit \(submodule) hasn't fetched, so GitFuse can't tell whether its new commit moves forward."))
                }
                if report.movesBackwards == true {
                    items.append(PreflightItem(kind: .olderThanUpstream(submodule: submodule), level: .attention,
                                               title: "\(report.parentUpstream ?? "The upstream branch") records a newer \(submodule)",
                                               detail: "Pushing \(name(path)) later would move \(submodule) backwards for everyone unless you update it."))
                }
            }
        }

        // Left-out or forgotten work around the commit.
        for path in included {
            guard let node = graph[path] else { continue }
            for child in node.children {
                guard let childNode = graph[child], childNode.isInitialized, !includedSet.contains(child) else { continue }
                if request.excluded.contains(child) || snapshot.statuses[child]?.isClean == false {
                    items.append(PreflightItem(
                        kind: .changesLeftOut(repository: child), level: .attention,
                        title: "\(child) has changes that aren't in this commit",
                        detail: request.excluded.contains(child)
                            ? "You left it out. If \(name(path))'s code depends on them, include it."
                            : "Nothing in it is checked. If \(name(path))'s code depends on them, check them first."
                    ))
                }
                if let report = snapshot.pointers[child], report.needsRecording, report.staged == nil,
                   !request.extraPointers.contains(child) {
                    items.append(PreflightItem(
                        kind: .unrecordedCommits(submodule: child), level: .attention,
                        title: "\(child) has \(report.commitsAhead == 1 ? "1 commit" : "\(report.commitsAhead) commits") \(name(path)) doesn't record",
                        detail: "They aren't part of this commit. Record them too, so \(name(path)) points at \(child)'s latest work."
                    ))
                }
            }
            if let parent = node.parentPath, !includedSet.contains(parent), request.excluded.contains(parent) {
                items.append(PreflightItem(kind: .parentLeftOut(repository: path, parent: parent), level: .attention,
                                           title: "\(name(parent)) won't record \(name(path))'s new commit",
                                           detail: "You left \(name(parent)) out, so it keeps using the old commit of \(name(path))."))
            }
        }

        if !stages.isEmpty {
            if !items.contains(where: { if case .pointerWouldGoBack = $0.kind { true } else { false } }) {
                items.append(PreflightItem(kind: .allForward, level: .passed, title: "No submodule goes backwards",
                                           detail: "Every submodule moves forward."))
            }
            if !items.contains(where: { if case .detachedHead = $0.kind { $0.level == .blocked } else { false } }) {
                items.append(PreflightItem(kind: .allOnBranches, level: .passed, title: "Every commit lands on a branch",
                                           detail: "No repository in this commit is on a detached HEAD (or its fix is in the plan)."))
            }
        }
        items.sort { $0.level < $1.level }

        let candidates = Set(stagedRepositories(snapshot)).union(includedSet).union(request.excluded)
        let order = Dictionary(uniqueKeysWithValues: graph.depthFirst.enumerated().map { ($1.path, $0) })
        let count = stages.count
        let plan = Plan(title: count == 1 ? "Commit \(stages[0].name)" : "Commit across \(count) repos",
                        projectRoot: graph.root, stages: stages.map(\.planStage))
        return CommitDraft(stages: stages, items: items,
                           candidates: candidates.sorted { (order[$0] ?? 0) < (order[$1] ?? 0) }, plan: plan)
    }
}

/// Reads the facts the planner needs that status doesn't provide. Read-only.
public enum CommitProbe {
    public static func facts(for repositories: [String], snapshot: ProjectStatusSnapshot, runner: GitRunner,
                             action: ActionContext) async -> [String: RepoCommitFacts] {
        let root = snapshot.graph.root
        let jobs = repositories.map { path in
            (path, snapshot.graph[path]?.gitDirectory, snapshot.statuses[path]?.isDetached ?? false)
        }
        return await withTaskGroup(of: (String, RepoCommitFacts).self) { group in
            for (path, gitDirectory, detached) in jobs {
                group.addTask {
                    (path, await probe(path, gitDirectory: gitDirectory, detached: detached, root: root, runner: runner, action: action))
                }
            }
            var result: [String: RepoCommitFacts] = [:]
            for await (path, facts) in group { result[path] = facts }
            return result
        }
    }

    private static func probe(_ path: String, gitDirectory: String?, detached: Bool, root: URL, runner: GitRunner,
                              action: ActionContext) async -> RepoCommitFacts {
        var facts = RepoCommitFacts()
        // `config --get` exits 1 when the key isn't set anywhere.
        if let email = try? await runner.run(GitRunner.arguments(inRepository: path, ["config", "--get", "user.email"]),
                                             in: root, action: action, acceptedExitCodes: [0, 1]) {
            facts.hasEmail = email.succeeded
        }
        if let gitDirectory {
            let markers: [(String, String)] = [
                ("rebase-merge", "rebase"), ("rebase-apply", "rebase"), ("MERGE_HEAD", "merge"),
                ("CHERRY_PICK_HEAD", "cherry-pick"), ("REVERT_HEAD", "revert"),
            ]
            facts.operationInProgress = markers.first { FileManager.default.fileExists(atPath: gitDirectory + "/" + $0.0) }?.1
        }
        if detached, let refs = try? await runner.run(
            GitRunner.arguments(inRepository: path, ["for-each-ref", "--points-at", "HEAD", "--format=%(refname)", "refs/heads/"]),
            in: root, action: action), refs.succeeded {
            facts.branchesAtHead = refs.stdoutText.split(separator: "\n").map { String($0.dropFirst("refs/heads/".count)) }
        }
        // `rev-parse --git-path hooks` honours core.hooksPath.
        if let hooksPath = try? await runner.run(GitRunner.arguments(inRepository: path, ["rev-parse", "--git-path", "hooks"]),
                                                 in: root, action: action), hooksPath.succeeded {
            var folder = hooksPath.trimmedStdout
            if !folder.hasPrefix("/") { folder = (path.isEmpty ? root : root.appending(path: path)).appending(path: folder).path }
            facts.hooks = ["pre-commit", "prepare-commit-msg", "commit-msg", "post-commit"].filter {
                FileManager.default.isExecutableFile(atPath: folder + "/" + $0)
            }
        }
        return facts
    }
}
