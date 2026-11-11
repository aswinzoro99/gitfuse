import Foundation

// MARK: - Shared check model

/// A readiness check for a pull or push: pass / warn / fail, in plain English.
public struct SyncCheck: Identifiable, Hashable, Sendable {
    public enum Level: Int, Hashable, Sendable, Comparable {
        case blocked
        case warning
        case passed

        public static func < (lhs: Level, rhs: Level) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    public enum Kind: Hashable, Sendable {
        case behindUpstream(repository: String)
        case cannotFastForward(repository: String)
        case pointerBackwards(submodule: String)
        case pointerNotPushable(submodule: String)
        case detachedHead(repository: String)
        case secret(repository: String, path: String, line: Int)
        case largeFile(repository: String, path: String)
        case leftBehind(repository: String)
        case localCommitsKept(repository: String)
        case notInitialized(repository: String)
        case newerThanRecorded(repository: String)
        case fetchFailed(repository: String)
        case nothingToDo
        case submodulesFirst
        case noBackwardsPointers
        case noDetachedHeads
        case noLargeFiles
        case noSecrets
        case conflictMarkers(repository: String)
        case debugLeftovers(repository: String)
        case noLeftovers
    }

    public var kind: Kind
    public var level: Level
    public var title: String
    public var detail: String
    /// A line to show under the detail (the secret's line, masked).
    public var excerpt: String?

    public var id: Kind { kind }

    public init(kind: Kind, level: Level, title: String, detail: String, excerpt: String? = nil) {
        self.kind = kind
        self.level = level
        self.title = title
        self.detail = detail
        self.excerpt = excerpt
    }
}

/// A pull or push plan with its checks.
public struct SyncDraft: Sendable {
    public var plan: Plan
    public var checks: [SyncCheck]
    /// For push: what leaves this Mac, per repository.
    public var outgoing: [Outgoing]

    public struct Outgoing: Identifiable, Hashable, Sendable {
        public var repository: String
        /// e.g. "origin/feature/login".
        public var destination: String
        public var isNewBranch: Bool
        public var commits: Int
        public var files: Int
        public var pointers: Int
        /// Where the outgoing changes start: `@{upstream}`, the commit before the oldest new one, or git's empty tree
        /// for a branch whose whole history is new. The same base the secret and large-file checks scanned.
        public var base: String?
        public var id: String { repository }
    }

    public var isBlocked: Bool { checks.contains { $0.level == .blocked } }
    public var hasWarnings: Bool { checks.contains { $0.level == .warning } }
    public var isEmpty: Bool { plan.steps.isEmpty }

    public init(plan: Plan, checks: [SyncCheck], outgoing: [Outgoing] = []) {
        self.plan = plan
        self.checks = checks.sorted { $0.level < $1.level }
        self.outgoing = outgoing
    }
}

/// Small helpers around running read-only and network commands.
struct GitReader: Sendable {
    let runner: GitRunner
    let root: URL
    let action: ActionContext

    func run(_ repository: String, _ arguments: [String], accepted: Set<Int32> = [0]) async -> CommandResult? {
        try? await runner.run(GitRunner.arguments(inRepository: repository, arguments), in: root, action: action,
                              acceptedExitCodes: accepted)
    }

    func text(_ repository: String, _ arguments: [String]) async -> String? {
        guard let result = await run(repository, arguments), result.succeeded else { return nil }
        return result.trimmedStdout
    }

    /// `config --get <key>` (nil when unset).
    func config(_ repository: String, _ key: String) async -> String? {
        guard let result = await run(repository, ["config", "--get", key], accepted: [0, 1]), result.succeeded else { return nil }
        return result.trimmedStdout
    }

    func isAncestor(_ repository: String, _ older: String, _ newer: String) async -> Bool? {
        guard let result = await run(repository, ["merge-base", "--is-ancestor", older, newer], accepted: [0, 1]) else { return nil }
        return result.isAnswer ? result.succeeded : nil
    }

    func hasCommit(_ repository: String, _ commit: String) async -> Bool {
        await run(repository, ["rev-parse", "--verify", "--quiet", commit + "^{commit}"], accepted: [0, 1])?.succeeded ?? false
    }

    /// Gitlinks of `paths` in `revision`.
    func gitlinks(_ repository: String, revision: String, paths: [String]) async -> [String: String] {
        guard !paths.isEmpty, let result = await run(repository, ["--literal-pathspecs", "ls-tree", "-z", revision, "--"] + paths),
              result.succeeded
        else { return [:] }
        return ParentPointers.parseTree(result.stdout)
    }

    /// Remote names, one per line (`git remote` prints only names).
    func remotes(_ repository: String) async -> [String] {
        (await text(repository, ["remote"]))?.split(separator: "\n").map(String.init) ?? []
    }
}

// MARK: - Fetch

public enum Fetcher {
    /// Auto-fetch runs unattended (no Cancel button), so a stalled connection, e.g. after the Mac slept mid-fetch,
    /// must not hang it, and every later fetch, forever.
    public static let unattendedTimeout: Duration = .seconds(180)
    /// When the owner presses Fetch all: generous, for a big first fetch on a slow link, but never endless.
    public static let attendedTimeout: Duration = .seconds(15 * 60)

    /// `git fetch --prune --no-recurse-submodules` in every repository that has a remote, in parallel (GitRunner caps
    /// the number of processes). GitFuse handles submodules itself, so git isn't asked to recurse.
    public static func fetchAll(_ repositories: [String], root: URL, runner: GitRunner, action: ActionContext,
                                timeout: Duration = attendedTimeout) async -> [String: GitCommandError] {
        let reader = GitReader(runner: runner, root: root, action: action)
        return await withTaskGroup(of: (String, GitCommandError?).self) { group in
            for repository in repositories {
                group.addTask {
                    guard !(await reader.remotes(repository)).isEmpty else { return (repository, nil) }
                    let result = try? await runner.run(
                        GitRunner.arguments(inRepository: repository, ["fetch", "--prune", "--no-recurse-submodules"]),
                        in: root, action: action, timeout: .after(timeout))
                    if let result, result.status == .timedOut {
                        return (repository, GitCommandError(
                            commandLine: result.record.commandLine,
                            message: "No answer from the remote after \(timeout.components.seconds / 60) min, so GitFuse stopped this fetch. "
                                + "Check your network or VPN, then Fetch all again."))
                    }
                    guard let result, result.succeeded else {
                        return (repository, GitCommandError(result, fallback: "git fetch failed"))
                    }
                    return (repository, nil)
                }
            }
            var failures: [String: GitCommandError] = [:]
            for await (repository, failure) in group { if let failure { failures[repository] = failure } }
            return failures
        }
    }
}

// MARK: - Pull

/// "Pull all": fast-forward each repository to what it should be, never discarding anything.
///
/// The root fast-forwards to its upstream (`merge --ff-only @{upstream}`, after Fetch all). Every submodule then moves to
/// the commit its (updated) parent records, the way Sync does it (`SubmoduleMove`): forward on its branch where
/// possible, never a branch backwards, and a submodule with new work the parent doesn't record is left alone (and said
/// so); git itself refuses if a move would overwrite local changes.
///
/// With `only`, just that repository pulls from its own upstream, like `git pull` inside it: the root without moving
/// its submodules, or one submodule's branch.
public enum PullPlanner {
    /// - Parameters:
    ///   - settings: Submodules left alone in Project settings aren't pulled or moved.
    ///   - only: Pull just this repository (sidebar selection); nil for everything.
    ///   - afterUpdate: Run as the last step when something moves (Project Settings, e.g. `flutter pub get`).
    public static func draft(_ snapshot: ProjectStatusSnapshot, runner: GitRunner, action: ActionContext,
                             rootName: String, settings: ProjectSettings = ProjectSettings(), only: String? = nil,
                             afterUpdate: ToolCommand? = nil) async -> SyncDraft {
        let graph = snapshot.graph
        let reader = GitReader(runner: runner, root: graph.root, action: action)
        let name = { (path: String) in path.isEmpty ? rootName : path }
        var checks: [SyncCheck] = []
        var stages: [PlanStage] = []
        /// Repository → the commit it will be at after the plan (its current HEAD when it doesn't move).
        var targets: [String: String] = [:]

        if let only {
            if let node = graph[only], node.isInitialized, let status = snapshot.statuses[only] {
                await ownUpstream(node, status, name: name(only), reader: reader, checks: &checks, stages: &stages)
            }
        } else {
            for node in graph.depthFirst {
                if settings.isLeftAlone(node.path) { continue }
                guard node.isInitialized else {
                    checks.append(SyncCheck(kind: .notInitialized(repository: node.path), level: .warning,
                                            title: "\(node.path) isn't set up yet",
                                            detail: "GitFuse leaves it alone. Initialize it with Repository › Initialize Submodules…"))
                    continue
                }
                guard let status = snapshot.statuses[node.path], let head = status.headCommit else { continue }
                var target = head
                if let parentPath = node.parentPath, let parentTarget = targets[parentPath] {
                    // A submodule follows what its parent will record.
                    let recorded = await reader.gitlinks(parentPath, revision: parentTarget, paths: [node.pathInParent])[node.pathInParent]
                    if let recorded, recorded != head {
                        let follow = await reader.followBranches(of: parentPath, revision: parentTarget,
                                                                 parentBranch: snapshot.statuses[parentPath]?.branch)[node.path]
                        switch await SubmoduleMove.plan(submodule: node.path, parentName: name(parentPath), target: recorded,
                                                        status: status, follow: follow, attachWhenInPlace: false, reader: reader) {
                        case .inPlace:
                            break
                        case .moves(let stage, let note):
                            stages.append(stage)
                            target = recorded
                            if let note { checks.append(note) }
                        case .leftAlone(let check):
                            checks.append(check)
                        }
                    } else if let behind = status.behind, behind > 0 {
                        checks.append(SyncCheck(kind: .newerThanRecorded(repository: node.path), level: .passed,
                                                title: "\(status.upstream ?? "Its upstream") has \(behind) newer commit\(behind == 1 ? "" : "s") in \(node.path)",
                                                detail: "\(name(parentPath)) doesn't use them yet, so pulling leaves \(node.path) at the commit \(name(parentPath)) uses. Update Submodules brings them in."))
                    }
                } else if node.isRoot || node.parentPath.flatMap({ targets[$0] }) == nil {
                    // The root (or a repo opened on its own): its own upstream.
                    if let upstreamCommit = await ownUpstream(node, status, name: name(node.path), reader: reader,
                                                              checks: &checks, stages: &stages) {
                        target = upstreamCommit
                    }
                }
                targets[node.path] = target
            }
        }
        if stages.isEmpty {
            checks.append(SyncCheck(kind: .nothingToDo, level: .passed, title: "Everything is up to date",
                                    detail: only == nil ? "No repository is behind what it should be." : "\(name(only!)) isn't behind its upstream."))
        } else if let afterUpdate {
            stages.append(afterUpdateStage(afterUpdate, rootName: rootName))
        }
        let title = only.map { "Pull \(name($0))" } ?? "Pull all"
        return SyncDraft(plan: Plan(title: title, projectRoot: graph.root, stages: stages), checks: checks)
    }

    /// Fast-forwards a repository to its own upstream. Returns the commit it moves to.
    @discardableResult
    private static func ownUpstream(_ node: RepoNode, _ status: RepoStatus, name: String, reader: GitReader,
                                    checks: inout [SyncCheck], stages: inout [PlanStage]) async -> String? {
        guard let behind = status.behind, behind > 0 else {
            if status.branch != nil, status.upstream == nil {
                checks.append(SyncCheck(kind: .behindUpstream(repository: node.path), level: .passed,
                                        title: "\(name) has no upstream branch", detail: "Nothing to pull for \(status.branch!) until it's pushed or tracks a remote branch."))
            }
            return nil
        }
        if (status.ahead ?? 0) > 0 {
            checks.append(SyncCheck(kind: .cannotFastForward(repository: node.path), level: .warning,
                                    title: "\(name) and \(status.upstream ?? "its upstream") have both moved on",
                                    detail: "It has \(status.ahead ?? 0) local and \(behind) incoming commits, so it can't fast-forward. Merge or rebase it (Branches)."))
            return nil
        }
        guard let upstreamCommit = await reader.text(node.path, ["rev-parse", "--verify", "@{upstream}"]) else { return nil }
        stages.append(PlanStage(repository: node.path, summary: "Fast-forward to \(status.upstream ?? "upstream")", steps: [
            PlanStep(repository: node.path, arguments: ["merge", "--ff-only", "@{upstream}"],
                     explanation: "Bring in the \(behind) commit\(behind == 1 ? "" : "s") fetched from \(status.upstream ?? "upstream"). Fast-forward only: nothing local is rewritten."),
        ]))
        return upstreamCommit
    }
}

// MARK: - Push

/// Patterns that look like credentials. Matching added lines block a push until the owner marks them "not a secret".
public enum SecretScanner {
    public struct Pattern: Sendable {
        public var name: String
        public var regex: String
    }

    public static let patterns: [Pattern] = [
        Pattern(name: "AWS access key", regex: #"AKIA[0-9A-Z]{16}"#),
        Pattern(name: "Google API key", regex: #"AIza[0-9A-Za-z_\-]{35}"#),
        Pattern(name: "GitHub token", regex: #"gh[pousr]_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{50,}"#),
        Pattern(name: "Slack token", regex: #"xox[abprs]-[A-Za-z0-9\-]{10,}"#),
        Pattern(name: "Stripe live key", regex: #"sk_live_[0-9A-Za-z]{20,}"#),
        Pattern(name: "OpenAI or Anthropic key", regex: #"sk-(?:proj|ant)-[A-Za-z0-9_\-]{20,}"#),
        Pattern(name: "Firebase server key", regex: #"AAAA[A-Za-z0-9_\-]{7}:[A-Za-z0-9_\-]{100,}"#),
        Pattern(name: "private key", regex: #"-----BEGIN [A-Z ]*PRIVATE KEY-----"#),
    ]

    public struct Finding: Hashable, Sendable {
        public var path: String
        public var line: Int
        public var kind: String
        /// The line with the match masked (first 6 and last 2 characters kept).
        public var masked: String
    }

    /// Scans the added lines of a diff.
    public static func scan(_ diffs: [FileDiff]) -> [Finding] {
        var findings: [Finding] = []
        for diff in diffs {
            for hunk in diff.hunks {
                for line in hunk.lines where line.kind == .added {
                    for pattern in patterns {
                        guard let regex = try? Regex(pattern.regex), let match = line.text.firstMatch(of: regex) else { continue }
                        let secret = String(line.text[match.range])
                        let masked = String(secret.prefix(6)) + String(repeating: "•", count: max(secret.count - 8, 3)) + String(secret.suffix(2))
                        findings.append(Finding(path: diff.newPath ?? diff.oldPath ?? "", line: line.newNumber ?? 0,
                                                kind: pattern.name, masked: line.text.replacingCharacters(in: match.range, with: masked)
                                                    .trimmingCharacters(in: .whitespaces)))
                        break
                    }
                }
            }
        }
        return findings
    }
}

/// Things left in by accident, in the added lines of outgoing changes: conflict markers from a merge, and debug prints
/// in code files (not in tests or comments). Warnings only: a print can be meant. TODOs aren't flagged; they're often
/// deliberate.
public enum LeftoverScanner {
    public enum Kind: Hashable, Sendable {
        case conflictMarker
        case debugPrint
    }

    public struct Finding: Hashable, Sendable {
        public var path: String
        public var line: Int
        public var kind: Kind
        /// The line, trimmed.
        public var text: String
    }

    /// Debug-print patterns by file extension; `(^|[^\w.])` keeps `logger.print(` and `myprint(` out.
    static func debugPatterns(forPath path: String) -> [String] {
        switch (path as NSString).pathExtension.lowercased() {
        case "dart": [#"(^|[^\w.])print\("#]
        case "swift": [#"(^|[^\w.])(print|debugPrint|dump)\("#]
        case "kt", "kts", "java": [#"System\.out\.print(ln)?\("#, #"(^|[^\w.])println\("#, #"\.printStackTrace\(\)"#]
        case "js", "jsx", "ts", "tsx", "mjs", "cjs", "vue": [#"console\.(log|debug)\("#, #"(^|[^\w.])debugger\s*;?\s*$"#]
        case "py": [#"(^|[^\w.])breakpoint\(\)"#, #"pdb\.set_trace\(\)"#]
        default: []
        }
    }

    static func isTest(_ path: String) -> Bool {
        let lower = "/" + path.lowercased()
        return ["/test/", "/tests/", "/__tests__/", "/androidtest/", "/integration_test/"].contains { lower.contains($0) }
            || ["_test.", ".test.", ".spec.", "tests.swift", "test.kt", "test.java"].contains { lower.contains($0) }
    }

    public static func scan(_ diffs: [FileDiff]) -> [Finding] {
        var findings: [Finding] = []
        for diff in diffs where !diff.isBinary && !diff.isGitlink {
            let path = diff.newPath ?? diff.oldPath ?? ""
            let patterns = isTest(path) ? [] : debugPatterns(forPath: path).compactMap { try? Regex($0) }
            for hunk in diff.hunks {
                for line in hunk.lines where line.kind == .added {
                    let text = line.text
                    if text.hasPrefix("<<<<<<< ") || text == "<<<<<<<" || text.hasPrefix(">>>>>>> ") || text == ">>>>>>>" {
                        findings.append(Finding(path: path, line: line.newNumber ?? 0, kind: .conflictMarker, text: text))
                        continue
                    }
                    let trimmed = text.trimmingCharacters(in: .whitespaces)
                    guard !patterns.isEmpty, !["//", "#", "*", "/*", "<!--"].contains(where: trimmed.hasPrefix) else { continue }
                    if patterns.contains(where: { trimmed.firstMatch(of: $0) != nil }) {
                        findings.append(Finding(path: path, line: line.newNumber ?? 0, kind: .debugPrint, text: trimmed))
                    }
                }
            }
        }
        return findings
    }

    /// "lib/a.dart line 4, lib/b.dart line 9 and 2 more".
    static func places(_ findings: [Finding]) -> String {
        let shown = findings.prefix(3).map { "\($0.path) line \($0.line)" }
        let more = findings.count - shown.count
        return ListFormatter.localizedString(byJoining: shown + (more > 0 ? ["\(more) more"] : []))
    }
}

/// "Push…": readiness checks and the push order (deepest submodules first, parent last).
public enum PushPlanner {
    public static let warnSize = 5 * 1024 * 1024
    public static let blockSize = 100 * 1024 * 1024

    struct BranchTarget: Sendable {
        var remote: String
        var remoteBranch: String
        var isNew: Bool
    }

    /// - Parameter notSecrets: Findings the owner marked "not a secret" (repository + path + line).
    /// - Parameter settings: Submodules left alone aren't pushed; the large-file warning limit.
    /// - Parameter only: Push just this repository (sidebar selection); its submodule checks still apply.
    public static func draft(_ snapshot: ProjectStatusSnapshot, runner: GitRunner, action: ActionContext, rootName: String,
                             notSecrets: Set<SyncCheck.Kind> = [], settings: ProjectSettings = ProjectSettings(),
                             only: String? = nil) async -> SyncDraft {
        let warnSize = settings.largeFileWarningBytes
        let graph = snapshot.graph
        let reader = GitReader(runner: runner, root: graph.root, action: action)
        let name = { (path: String) in path.isEmpty ? rootName : path }
        var checks: [SyncCheck] = []
        var outgoing: [SyncDraft.Outgoing] = []
        var pushes: [(node: RepoNode, target: BranchTarget, branch: String)] = []

        // 1. Which repositories have something to push.
        for node in graph.initialized where !settings.isLeftAlone(node.path) && (only == nil || node.path == only) {
            guard let status = snapshot.statuses[node.path], status.headCommit != nil else { continue }
            guard let branch = status.branch else {
                // Detached: only a problem if its parent records a commit that isn't on the remote.
                continue
            }
            let remotes = await reader.remotes(node.path)
            guard !remotes.isEmpty else { continue }
            let configuredRemote = await reader.config(node.path, "branch.\(branch).remote")
            let remote = configuredRemote ?? (remotes.contains("origin") ? "origin" : remotes[0])
            let merge = await reader.config(node.path, "branch.\(branch).merge")
            let remoteBranch = merge.map { $0.hasPrefix("refs/heads/") ? String($0.dropFirst("refs/heads/".count)) : $0 } ?? branch
            let hasUpstream = status.upstream != nil && !status.upstreamIsGone
            let commits: Int
            if hasUpstream {
                commits = status.ahead ?? 0
                if let behind = status.behind, behind > 0 {
                    checks.append(SyncCheck(kind: .behindUpstream(repository: node.path), level: .blocked,
                                            title: "\(name(node.path)) is \(behind) commit\(behind == 1 ? "" : "s") behind \(status.upstream ?? "its upstream")",
                                            detail: "The remote would reject the push. Pull first (or merge/rebase in Branches if it can't fast-forward)."))
                }
            } else {
                commits = Int((await reader.text(node.path, ["rev-list", "--count", "HEAD", "--not", "--remotes=\(remote)"])) ?? "0") ?? 0
            }
            guard commits > 0 else { continue }
            pushes.append((node, BranchTarget(remote: remote, remoteBranch: remoteBranch, isNew: !hasUpstream), branch))
        }

        let pushed = Set(pushes.map(\.node.path))

        // 2. Pointer checks for parents that push.
        for push in pushes where !push.node.children.isEmpty {
            for child in push.node.children {
                guard let report = snapshot.pointers[child] else { continue }
                if report.movesBackwards == true {
                    checks.append(SyncCheck(kind: .pointerBackwards(submodule: child), level: .blocked,
                                            title: "Pushing \(name(push.node.path)) would move \(child) backwards",
                                            detail: "\(report.parentUpstream ?? "Its upstream") records a newer commit of \(child) than \(name(push.node.path)) does."))
                }
                if report.recordedOnRemote == false {
                    let childBranch = snapshot.statuses[child]?.branch
                    let containsRecorded: Bool
                    if let recorded = report.recorded, childBranch != nil {
                        containsRecorded = await reader.isAncestor(child, recorded, "HEAD") ?? false
                    } else {
                        containsRecorded = false
                    }
                    if !(pushed.contains(child) && containsRecorded) {
                        checks.append(SyncCheck(
                            kind: .pointerNotPushable(submodule: child), level: .blocked,
                            title: "\(name(push.node.path)) records a commit of \(child) that won't reach its remote",
                            detail: childBranch == nil
                                ? "\(child) is on a detached HEAD, so there's no branch to push it with. Put it on a branch (commit flow) first."
                                : "That commit isn't on \(child)'s current branch. Push it from the branch that has it first."
                        ))
                    }
                }
            }
        }
        for node in graph.initialized where snapshot.statuses[node.path]?.isDetached == true && pushed.contains(node.parentPath ?? "\u{0}") {
            checks.append(SyncCheck(kind: .detachedHead(repository: node.path), level: .warning,
                                    title: "\(node.path) is on a detached HEAD", detail: "It isn't pushed; the commit its parent uses is checked above."))
        }

        // 3. Outgoing content: secrets, large files, the summary.
        var foundSecret = false
        var foundLeftover = false
        var largest: (path: String, size: Int)?
        for push in pushes {
            let path = push.node.path
            let base = push.target.isNew
                ? await oldestOutgoingParent(path, remote: push.target.remote, reader: reader)
                : "@{upstream}"
            var diffs: [FileDiff] = []
            if let base, let result = await reader.run(path, ["diff"] + DiffLoader.formatOptions + ["--ignore-submodules=all", base, "HEAD"]),
               result.succeeded, result.stdout.count <= DiffLoader.maximumBytes {
                diffs = DiffParser.parse(result.stdout)
            }
            for finding in SecretScanner.scan(diffs) {
                let kind = SyncCheck.Kind.secret(repository: path, path: finding.path, line: finding.line)
                guard !notSecrets.contains(kind) else { continue }
                foundSecret = true
                checks.append(SyncCheck(kind: kind, level: .blocked,
                                        title: "Possible secret in \(name(path))",
                                        detail: "\(finding.path) line \(finding.line) matches a \(finding.kind) pattern. Pushing would publish it to \(push.target.remote).",
                                        excerpt: finding.masked))
            }
            let leftovers = LeftoverScanner.scan(diffs)
            let markers = leftovers.filter { $0.kind == .conflictMarker }
            if let first = markers.first {
                foundLeftover = true
                checks.append(SyncCheck(kind: .conflictMarkers(repository: path), level: .warning,
                                        title: "Conflict markers in \(name(path))",
                                        detail: "\(LeftoverScanner.places(markers)) still \(markers.count == 1 ? "has a" : "have") <<<<<<< or >>>>>>> line from a merge. Code usually won't build like this.",
                                        excerpt: "\(first.path):\(first.line)  \(first.text)"))
            }
            let prints = leftovers.filter { $0.kind == .debugPrint }
            if let first = prints.first {
                foundLeftover = true
                checks.append(SyncCheck(kind: .debugLeftovers(repository: path), level: .warning,
                                        title: prints.count == 1 ? "A debug print in \(name(path))" : "\(prints.count) debug prints in \(name(path))",
                                        detail: "Added in \(LeftoverScanner.places(prints)). Remove \(prints.count == 1 ? "it" : "them") if \(prints.count == 1 ? "it was" : "they were") only for debugging.",
                                        excerpt: "\(first.path):\(first.line)  \(first.text)"))
            }
            for diff in diffs where !diff.isDeletedFile {
                guard let file = diff.newPath,
                      let size = Int(await reader.text(path, ["cat-file", "-s", "HEAD:\(file)"]) ?? "") else { continue }
                if largest == nil || size > largest!.size { largest = (file, size) }
                if size > warnSize {
                    checks.append(SyncCheck(kind: .largeFile(repository: path, path: file), level: size > blockSize ? .blocked : .warning,
                                            title: "Large file in \(name(path)): \(file)",
                                            detail: "\(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)). "
                                                + (size > blockSize ? "Most remotes reject files over 100 MB." : "It makes the repository heavier for everyone.")))
                }
            }
            if snapshot.statuses[path]?.isClean == false {
                let count = snapshot.statuses[path]?.changedPaths ?? 0
                checks.append(SyncCheck(kind: .leftBehind(repository: path), level: .warning,
                                        title: "Uncommitted changes stay behind in \(name(path))",
                                        detail: count == 1 ? "1 changed file isn't committed, so it stays on this Mac."
                                            : "\(count) changed files aren't committed, so they stay on this Mac."))
            }
            let commits = push.target.isNew
                ? Int((await reader.text(path, ["rev-list", "--count", "HEAD", "--not", "--remotes=\(push.target.remote)"])) ?? "0") ?? 0
                : snapshot.statuses[path]?.ahead ?? 0
            let pointers = push.node.children.filter { child in
                snapshot.pointers[child]?.recordedOnRemote == false || pushed.contains(child)
            }.count
            outgoing.append(SyncDraft.Outgoing(repository: path, destination: "\(push.target.remote)/\(push.target.remoteBranch)",
                                               isNewBranch: push.target.isNew, commits: commits,
                                               files: diffs.filter { $0.newPath != nil || $0.oldPath != nil }.count, pointers: pointers,
                                               base: base))
        }

        // 4. The order: deepest first, parent last; parents ask git to check their submodules are on the remote.
        let order = Dictionary(uniqueKeysWithValues: graph.depthFirst.enumerated().map { ($1.path, $0) })
        let sorted = pushes.sorted { lhs, rhs in
            lhs.node.depth != rhs.node.depth ? lhs.node.depth > rhs.node.depth : (order[lhs.node.path] ?? 0) < (order[rhs.node.path] ?? 0)
        }
        let stages = sorted.map { push -> PlanStage in
            var arguments = ["push"]
            if push.target.isNew { arguments.append("-u") }
            if !push.node.children.isEmpty { arguments.append("--recurse-submodules=check") }
            arguments.append(push.target.remote)
            arguments.append(push.branch == push.target.remoteBranch ? push.branch : "\(push.branch):\(push.target.remoteBranch)")
            let explanation = push.target.isNew
                ? "Push \(push.branch) to \(push.target.remote) as a new branch and track it."
                : "Push \(push.branch) to \(push.target.remote)/\(push.target.remoteBranch)."
                    + (push.node.children.isEmpty ? "" : " git itself refuses if a recorded submodule commit isn't on its remote.")
            return PlanStage(repository: push.node.path, summary: push.target.isNew ? "new branch" : "push",
                             steps: [PlanStep(repository: push.node.path, arguments: arguments, explanation: explanation)])
        }

        if !stages.isEmpty {
            if stages.count > 1 {
                checks.append(SyncCheck(kind: .submodulesFirst, level: .passed, title: "Submodule commits go first",
                                        detail: "\(stages.count - 1) repositories push before \(name(sorted.last!.node.path))."))
            }
            if !checks.contains(where: { if case .pointerBackwards = $0.kind { true } else { false } }) {
                checks.append(SyncCheck(kind: .noBackwardsPointers, level: .passed, title: "No submodule goes backwards",
                                        detail: "Every recorded submodule is at or ahead of what the remote parent records."))
            }
            if !checks.contains(where: { if case .detachedHead = $0.kind { true } else { false } }) {
                checks.append(SyncCheck(kind: .noDetachedHeads, level: .passed, title: "No detached HEADs",
                                        detail: "Every repository that pushes is on a branch."))
            }
            if !checks.contains(where: { if case .largeFile = $0.kind { true } else { false } }) {
                checks.append(SyncCheck(kind: .noLargeFiles, level: .passed, title: "No large files",
                                        detail: largest.map { "Largest outgoing: \($0.path) · \(ByteCountFormatter.string(fromByteCount: Int64($0.size), countStyle: .file))" }
                                            ?? "Nothing over 5 MB."))
            }
            if !foundSecret {
                checks.append(SyncCheck(kind: .noSecrets, level: .passed, title: "No secrets found",
                                        detail: "No added line matches a known key or token pattern."))
            }
            if !foundLeftover {
                checks.append(SyncCheck(kind: .noLeftovers, level: .passed, title: "No debug prints or conflict markers",
                                        detail: "In the added lines of code files (tests and comments aren't checked)."))
            }
        } else {
            checks.append(SyncCheck(kind: .nothingToDo, level: .passed, title: "Nothing to push",
                                    detail: "Every branch is already on its remote."))
        }
        let count = stages.count
        return SyncDraft(plan: Plan(title: count == 1 ? "Push \(name(sorted[0].node.path))" : "Push \(count) repos",
                                    projectRoot: graph.root, stages: stages),
                         checks: checks, outgoing: outgoing.sorted { (order[$0.repository] ?? 0) > (order[$1.repository] ?? 0) })
    }

    /// For a branch the remote doesn't have: the commit before its oldest outgoing commit (or the empty tree).
    private static func oldestOutgoingParent(_ path: String, remote: String, reader: GitReader) async -> String? {
        guard let list = await reader.text(path, ["rev-list", "--reverse", "HEAD", "--not", "--remotes=\(remote)"]),
              let oldest = list.split(separator: "\n").first
        else { return nil }
        if await reader.hasCommit(path, "\(oldest)^") { return "\(oldest)^" }
        return PushReview.emptyTree
    }
}

// MARK: - Reviewing a push

/// What a push sends, for the final look before pushing: each repository's outgoing commits and the file changes
/// they add up to (`git log <base>..HEAD`, `git diff <base> HEAD`). Read-only.
public enum PushReview {
    /// git's empty tree: the base for a branch whose whole history is new to the remote.
    public static let emptyTree = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"
    public static let commitLimit = 200

    public struct Repo: Identifiable, Sendable {
        public var outgoing: SyncDraft.Outgoing
        public var commits: [CommitSummary]
        public var hasMoreCommits: Bool
        /// Files (and submodule pointers) the push changes on the remote.
        public var files: [FileDiff]
        public var isTooLarge: Bool
        public var id: String { outgoing.repository }
    }

    public static func load(_ outgoing: [SyncDraft.Outgoing], root: URL, runner: GitRunner, action: ActionContext) async -> [Repo] {
        let reader = GitReader(runner: runner, root: root, action: action)
        var repos: [Repo] = []
        for item in outgoing {
            let path = item.repository
            let base = item.base ?? "@{upstream}"
            var commits: [CommitSummary] = []
            var hasMore = false
            if case .success(let loaded) = await CommitSummaryLoader.load(base == emptyTree ? "HEAD" : "\(base)..HEAD", in: path, root: root,
                                                                          runner: runner, limit: commitLimit, action: action) {
                commits = loaded.commits
                hasMore = loaded.hasMore
            }
            var files: [FileDiff] = []
            var tooLarge = false
            if let result = await reader.run(path, ["diff"] + DiffLoader.formatOptions + ["--find-renames", base, "HEAD", "--"]),
               result.succeeded {
                tooLarge = result.stdout.count > DiffLoader.maximumBytes
                files = tooLarge ? [] : DiffParser.parse(result.stdout)
            }
            repos.append(Repo(outgoing: item, commits: commits, hasMoreCommits: hasMore, files: files, isTooLarge: tooLarge))
        }
        return repos
    }
}

// MARK: - Rejected push

/// Why a push was rejected (the remote has commits the branch doesn't), and the plan that fixes it.
public struct PushRejection: Sendable {
    public enum Strategy: String, Hashable, Sendable, CaseIterable {
        case rebase
        case merge
    }

    public var repository: String
    public var upstream: String
    public var incoming: [CommitSummary]
    /// From `merge-tree --write-tree`: true = clean, false = conflicts, nil = couldn't tell.
    public var predictsClean: Bool?
    public var fixPlans: [Strategy: Plan]

    /// Fetches the repository, lists the incoming commits and predicts whether combining them is clean.
    public static func analyze(repository: String, pushStep: PlanStep, root: URL, runner: GitRunner,
                               action: ActionContext) async -> PushRejection? {
        let reader = GitReader(runner: runner, root: root, action: action)
        _ = await reader.run(repository, ["fetch", "--no-recurse-submodules"])
        guard let upstream = await reader.text(repository, ["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{upstream}"]) else {
            return nil
        }
        guard case .success(let loaded) = await CommitSummaryLoader.load("HEAD..@{upstream}", in: repository, root: root,
                                                                          runner: runner, limit: 20, action: action),
              !loaded.commits.isEmpty
        else { return nil }
        let prediction = await reader.run(repository, ["merge-tree", "--write-tree", "HEAD", "@{upstream}"], accepted: [0, 1])
        let clean: Bool? = prediction.flatMap { $0.isAnswer ? $0.succeeded : nil }
        var plans: [Strategy: Plan] = [:]
        for strategy in Strategy.allCases {
            let combine = strategy == .rebase
                ? PlanStep(repository: repository, arguments: ["rebase", "@{upstream}"],
                           explanation: "Replay your commits on top of the \(loaded.commits.count) new ones. If it hits a conflict, GitFuse stops here.",
                           risk: .caution)
                : PlanStep(repository: repository, arguments: ["merge", "--no-edit", "@{upstream}"],
                           explanation: "Merge the \(loaded.commits.count) new commits into your branch. If it hits a conflict, GitFuse stops here.",
                           risk: .caution)
            let push = PlanStep(repository: repository, arguments: pushStep.arguments.filter { $0 != "-u" },
                                explanation: "The same safe push as before (never forced).")
            plans[strategy] = Plan(title: "Fix the rejected push", projectRoot: root,
                                   stages: [PlanStage(repository: repository, summary: strategy.rawValue, steps: [combine, push])])
        }
        return PushRejection(repository: repository, upstream: upstream, incoming: loaded.commits, predictsClean: clean,
                             fixPlans: plans)
    }
}
