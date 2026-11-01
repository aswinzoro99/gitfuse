import Foundation

/// How serious a state is. Shown with a color and always an icon or label: green = ok, amber = attention,
/// red = blocked, gray = unknown.
public enum HealthLevel: String, Codable, Hashable, Sendable, Comparable {
    case ok
    case unknown
    case attention
    case blocked

    private var rank: Int {
        switch self {
        case .ok: 0
        case .unknown: 1
        case .attention: 2
        case .blocked: 3
        }
    }

    public static func < (lhs: HealthLevel, rhs: HealthLevel) -> Bool { lhs.rank < rhs.rank }
}

/// How a submodule's checkout relates to the commit its parent records (the pointer).
///
/// Detached and uninitialized are HEAD states, shown next to pointer health rather than instead of it: a detached
/// submodule can still match its pointer exactly.
public enum PointerHealth: String, Codable, Hashable, Sendable, CaseIterable {
    /// The parent records the checked-out commit, and that commit is on the submodule's remote.
    case inSync
    /// The submodule has commits the parent doesn't record yet ("not recorded").
    case submoduleAhead
    /// The submodule is checked out at an older commit than the parent records (pulled the parent without updating
    /// submodules). Committing the parent with `-a` would move the pointer backwards.
    case checkoutBehind
    /// The checkout and the recorded commit each have commits the other doesn't.
    case diverged
    /// The parent records a commit that isn't on the submodule's remote (as of the last fetch).
    case pointerUnpushed
    /// The parent records an older commit than its upstream branch does: pushing would move the pointer backwards.
    case pointerBackwards
    /// Not enough data to decide (e.g. the recorded commit or the remote refs haven't been fetched).
    case unknown

    public var level: HealthLevel {
        switch self {
        case .inSync: .ok
        case .submoduleAhead, .checkoutBehind, .diverged: .attention
        case .pointerUnpushed, .pointerBackwards: .blocked
        case .unknown: .unknown
        }
    }

    /// Most serious first; the first finding in this order is the one a row shows.
    static let precedence: [PointerHealth] = [
        .pointerBackwards, .pointerUnpushed, .diverged, .checkoutBehind, .submoduleAhead, .unknown, .inSync,
    ]
}

/// Why a pointer check couldn't decide.
public enum PointerUnknownReason: Codable, Hashable, Sendable {
    /// Neither the parent's last commit nor its index has an entry for the submodule.
    case notInParent
    /// The submodule has no commits, or its HEAD can't be read.
    case noCheckout
    /// The submodule doesn't have the commit the parent records (it hasn't fetched it).
    case recordedCommitMissing
    /// The submodule has no remote-tracking branches (never fetched, or no remote).
    case noRemoteTrackingRefs
    /// The submodule doesn't have the commit the parent's upstream records, so "backwards" can't be checked.
    case upstreamCommitMissing
    /// A check failed; git's message.
    case gitFailed(String)
}

/// Everything GitFuse found out about one submodule's pointer.
public struct PointerReport: Codable, Hashable, Sendable {
    /// The commit the parent's last commit records; nil for a submodule that's only staged in the parent so far.
    public var recorded: String?
    /// The commit the parent's index records, when it differs from `recorded` (a new pointer staged, not committed).
    public var staged: String?
    /// The submodule's HEAD.
    public var checkedOut: String?
    /// Commits in the checkout that the recorded commit doesn't have.
    public var commitsAhead: Int
    /// Commits in the recorded commit that the checkout doesn't have.
    public var commitsBehind: Int
    /// Whether the recorded commit is on one of the submodule's remote-tracking branches; nil = unknown.
    public var recordedOnRemote: Bool?
    /// The parent's upstream branch (e.g. `origin/main`), when it has one.
    public var parentUpstream: String?
    /// The commit the parent's upstream records, when it differs from `recorded`.
    public var upstreamRecorded: String?
    /// The recorded commit is older than (an ancestor of) the one the parent's upstream records; nil = not checked.
    public var movesBackwards: Bool?
    public var unknownReasons: [PointerUnknownReason]
    /// The newest commits in the checkout that the recorded commit doesn't have (what recording the pointer adds).
    public var aheadCommits: [CommitSummary] = []
    /// The newest commits in the recorded commit that the checkout doesn't have (what recording it would drop).
    public var behindCommits: [CommitSummary] = []

    public init(recorded: String?, staged: String? = nil, checkedOut: String?, commitsAhead: Int = 0, commitsBehind: Int = 0,
                recordedOnRemote: Bool? = nil, parentUpstream: String? = nil, upstreamRecorded: String? = nil,
                movesBackwards: Bool? = nil, unknownReasons: [PointerUnknownReason] = []) {
        self.recorded = recorded
        self.staged = staged
        self.checkedOut = checkedOut
        self.commitsAhead = commitsAhead
        self.commitsBehind = commitsBehind
        self.recordedOnRemote = recordedOnRemote
        self.parentUpstream = parentUpstream
        self.upstreamRecorded = upstreamRecorded
        self.movesBackwards = movesBackwards
        self.unknownReasons = unknownReasons
    }

    /// Every state that applies, most serious first.
    public var findings: [PointerHealth] {
        var found: Set<PointerHealth> = []
        if movesBackwards == true { found.insert(.pointerBackwards) }
        if recordedOnRemote == false { found.insert(.pointerUnpushed) }
        switch (commitsAhead > 0, commitsBehind > 0) {
        case (true, true): found.insert(.diverged)
        case (false, true): found.insert(.checkoutBehind)
        case (true, false): found.insert(.submoduleAhead)
        case (false, false): break
        }
        if !unknownReasons.isEmpty { found.insert(.unknown) }
        if found.isEmpty { found.insert(.inSync) }
        return PointerHealth.precedence.filter(found.contains)
    }

    /// The state a row shows: the most serious finding.
    public var health: PointerHealth { findings[0] }

    /// The checkout has commits the parent should record ("N to record" on the parent).
    public var needsRecording: Bool { commitsAhead > 0 && commitsBehind == 0 }
}

/// The pointers a parent repository records for its submodules.
public struct ParentPointers: Hashable, Sendable {
    /// Submodule path (relative to the parent) → commit, from the parent's last commit.
    public var head: [String: String]
    /// From the parent's index.
    public var index: [String: String]
    /// From the parent's upstream branch; nil when there is no upstream to compare with.
    public var upstream: [String: String]?
    public var upstreamName: String?

    public init(head: [String: String], index: [String: String], upstream: [String: String]?, upstreamName: String?) {
        self.head = head
        self.index = index
        self.upstream = upstream
        self.upstreamName = upstreamName
    }

    /// Reads the gitlinks of `submodules` (paths relative to the parent) from the parent's HEAD, index and, when
    /// `upstream` is given, its upstream branch. Pathspecs are literal and limited to the submodules, so a huge
    /// repository's other files aren't listed.
    public static func read(
        parent: String, submodules: [String], upstream: String?, root: URL, runner: GitRunner, action: ActionContext
    ) async -> Result<ParentPointers, PointerReadError> {
        guard !submodules.isEmpty else { return .success(ParentPointers(head: [:], index: [:], upstream: nil, upstreamName: nil)) }
        let headArguments = GitRunner.arguments(inRepository: parent, ["--literal-pathspecs", "ls-tree", "-z", "HEAD", "--"] + submodules)
        let upstreamArguments = GitRunner.arguments(inRepository: parent, ["--literal-pathspecs", "ls-tree", "-z", "@{upstream}", "--"] + submodules)
        let indexArguments = GitRunner.arguments(inRepository: parent, ["--literal-pathspecs", "ls-files", "--stage", "-z", "--"] + submodules)

        async let headResult = try? runner.run(headArguments, in: root, action: action, acceptedExitCodes: [0, 128])
        async let indexResult = try? runner.run(indexArguments, in: root, action: action)
        async let upstreamResult: CommandResult?? = upstream != nil
            ? try? runner.run(upstreamArguments, in: root, action: action, acceptedExitCodes: [0, 128])
            : nil
        let (headOutput, indexOutput, upstreamOutput) = await (headResult, indexResult, upstreamResult)

        guard let headOutput, headOutput.isAnswer else { return .failure(.gitFailed(headOutput?.stderrText ?? "")) }
        guard let indexOutput, indexOutput.succeeded else { return .failure(.gitFailed(indexOutput?.stderrText ?? "")) }
        // HEAD exits 128 before the first commit: nothing is recorded yet.
        let head = headOutput.succeeded ? parseTree(headOutput.stdout) : [:]
        let index = parseIndex(indexOutput.stdout)
        var upstreamPointers: [String: String]?
        if let output = upstreamOutput ?? nil, output.succeeded {
            upstreamPointers = parseTree(output.stdout)
        }
        return .success(ParentPointers(head: head, index: index, upstream: upstreamPointers,
                                       upstreamName: upstreamPointers == nil ? nil : upstream))
    }

    /// `ls-tree -z`: "<mode> SP <type> SP <object> TAB <path>" NUL. Only gitlinks (mode 160000).
    static func parseTree(_ output: Data) -> [String: String] {
        var result: [String: String] = [:]
        for entry in output.split(separator: 0) {
            guard let tab = entry.firstIndex(of: 0x09) else { continue }
            let fields = entry[..<tab].split(separator: 0x20)
            guard fields.count == 3, fields[0].elementsEqual("160000".utf8) else { continue }
            result[String(decoding: entry[entry.index(after: tab)...], as: UTF8.self)] = String(decoding: fields[2], as: UTF8.self)
        }
        return result
    }

    /// `ls-files --stage -z`: "<mode> SP <object> SP <stage> TAB <path>" NUL. Only stage-0 gitlinks.
    static func parseIndex(_ output: Data) -> [String: String] {
        var result: [String: String] = [:]
        for entry in output.split(separator: 0) {
            guard let tab = entry.firstIndex(of: 0x09) else { continue }
            let fields = entry[..<tab].split(separator: 0x20)
            guard fields.count == 3, fields[0].elementsEqual("160000".utf8), fields[2].elementsEqual("0".utf8) else { continue }
            result[String(decoding: entry[entry.index(after: tab)...], as: UTF8.self)] = String(decoding: fields[1], as: UTF8.self)
        }
        return result
    }
}

public enum PointerReadError: Error, Hashable, Sendable {
    case gitFailed(String)
}

/// Facts about commits that never change once known (ancestry between two commits), plus remote facts that change
/// only when the submodule's remote-tracking refs do.
public actor PointerFactsCache {
    struct PairKey: Hashable {
        var repository: String
        var first: String
        var second: String
    }

    private var relations: [PairKey: (behind: Int, ahead: Int)] = [:]
    private var ancestry: [PairKey: Bool] = [:]
    private var onRemote: [String: [String: Bool]] = [:]
    private var hasRemoteRefs: [String: Bool] = [:]
    private var summaries: [PairKey: [CommitSummary]] = [:]

    func summaries(_ repository: String, _ from: String, _ to: String) -> [CommitSummary]? {
        summaries[PairKey(repository: repository, first: from, second: to)]
    }

    func setSummaries(_ repository: String, _ from: String, _ to: String, _ value: [CommitSummary]) {
        summaries[PairKey(repository: repository, first: from, second: to)] = value
    }

    /// Commits known to exist in a repository (absent ones aren't remembered: a fetch may bring them).
    private var present: [String: Set<String>] = [:]

    public init() {}

    func isPresent(_ repository: String, _ commit: String) -> Bool { present[repository]?.contains(commit) ?? false }
    func setPresent(_ repository: String, _ commit: String) { present[repository, default: []].insert(commit) }

    func relation(_ repository: String, _ recorded: String, _ head: String) -> (behind: Int, ahead: Int)? {
        relations[PairKey(repository: repository, first: recorded, second: head)]
    }

    func setRelation(_ repository: String, _ recorded: String, _ head: String, _ value: (behind: Int, ahead: Int)) {
        relations[PairKey(repository: repository, first: recorded, second: head)] = value
    }

    func isAncestor(_ repository: String, _ older: String, _ newer: String) -> Bool? {
        ancestry[PairKey(repository: repository, first: older, second: newer)]
    }

    func setIsAncestor(_ repository: String, _ older: String, _ newer: String, _ value: Bool) {
        ancestry[PairKey(repository: repository, first: older, second: newer)] = value
    }

    func onRemote(_ repository: String, _ commit: String) -> Bool? { onRemote[repository]?[commit] }
    func setOnRemote(_ repository: String, _ commit: String, _ value: Bool) { onRemote[repository, default: [:]][commit] = value }
    func hasRemoteRefs(_ repository: String) -> Bool? { hasRemoteRefs[repository] }
    func setHasRemoteRefs(_ repository: String, _ value: Bool) { hasRemoteRefs[repository] = value }

    /// Forget remote facts for these repositories (their remote-tracking refs changed: fetch, push, pull).
    public func invalidateRemoteFacts(_ repositories: some Sequence<String>) {
        for repository in repositories {
            onRemote[repository] = nil
            hasRemoteRefs[repository] = nil
            present[repository] = nil
        }
    }

    public func invalidateAllRemoteFacts() {
        onRemote = [:]
        hasRemoteRefs = [:]
        present = [:]
    }
}

/// Works out a submodule's `PointerReport` with read-only git commands in the submodule, using cached facts where
/// it can. Every check that can't be done adds an unknown reason instead of guessing.
public struct PointerChecker: Sendable {
    public let runner: GitRunner
    public let root: URL
    public let cache: PointerFactsCache

    public init(runner: GitRunner, root: URL, cache: PointerFactsCache) {
        self.runner = runner
        self.root = root
        self.cache = cache
    }

    /// - Parameters:
    ///   - submodule: The submodule's path relative to the project root.
    ///   - pathInParent: Its path relative to its parent (the key in `pointers`).
    ///   - checkedOut: The submodule's HEAD commit (from its status); nil before its first commit.
    public func check(submodule: String, pathInParent: String, checkedOut: String?, pointers: ParentPointers,
                      action: ActionContext) async -> PointerReport {
        let head = pointers.head[pathInParent]
        let index = pointers.index[pathInParent]
        var report = PointerReport(recorded: head ?? index, checkedOut: checkedOut)
        if let index, index != head { report.staged = index }
        report.parentUpstream = pointers.upstreamName

        guard let recorded = report.recorded else {
            report.unknownReasons.append(.notInParent)
            return report
        }
        guard let checkedOut else {
            report.unknownReasons.append(.noCheckout)
            return report
        }
        switch await hasCommit(recorded, in: submodule, action: action) {
        case .failure(let failure):
            report.unknownReasons.append(.gitFailed(failure.message))
            return report
        case .success(false):
            report.unknownReasons.append(.recordedCommitMissing)
            return report
        case .success(true):
            break
        }

        // Checkout vs recorded commit.
        if recorded != checkedOut {
            switch await relation(recorded: recorded, head: checkedOut, in: submodule, action: action) {
            case .success(let counts):
                report.commitsBehind = counts.behind
                report.commitsAhead = counts.ahead
                if counts.ahead > 0 {
                    report.aheadCommits = await summaries(from: recorded, to: checkedOut, in: submodule, action: action)
                }
                if counts.behind > 0 {
                    report.behindCommits = await summaries(from: checkedOut, to: recorded, in: submodule, action: action)
                }
            case .failure(let failure):
                report.unknownReasons.append(.gitFailed(failure.message))
            }
        }

        // Is the recorded commit on the submodule's remote?
        switch await isOnRemote(recorded, in: submodule, action: action) {
        case .success(let value?): report.recordedOnRemote = value
        case .success(nil): report.unknownReasons.append(.noRemoteTrackingRefs)
        case .failure(let failure): report.unknownReasons.append(.gitFailed(failure.message))
        }

        // Would the parent move the pointer backwards compared with its upstream?
        if let upstream = pointers.upstream {
            if let upstreamCommit = upstream[pathInParent], upstreamCommit != recorded {
                report.upstreamRecorded = upstreamCommit
                switch await hasCommit(upstreamCommit, in: submodule, action: action) {
                case .success(true):
                    switch await isAncestor(recorded, of: upstreamCommit, in: submodule, action: action) {
                    case .success(let value): report.movesBackwards = value
                    case .failure(let failure): report.unknownReasons.append(.gitFailed(failure.message))
                    }
                case .success(false):
                    report.unknownReasons.append(.upstreamCommitMissing)
                case .failure(let failure):
                    report.unknownReasons.append(.gitFailed(failure.message))
                }
            } else {
                report.movesBackwards = false  // same commit, or the submodule is new on this branch
            }
        }
        return report
    }

    // MARK: - Checks

    /// `rev-parse --verify --quiet` exits 1 when the commit isn't there.
    private func hasCommit(_ commit: String, in submodule: String, action: ActionContext) async -> Result<Bool, CheckFailure> {
        if await cache.isPresent(submodule, commit) { return .success(true) }
        let arguments = GitRunner.arguments(inRepository: submodule, ["rev-parse", "--verify", "--quiet", commit + "^{commit}"])
        let result = try? await runner.run(arguments, in: root, action: action, acceptedExitCodes: [0, 1])
        guard let result, result.isAnswer else { return .failure(CheckFailure(result)) }
        if result.succeeded { await cache.setPresent(submodule, commit) }
        return .success(result.succeeded)
    }

    /// `rev-list --left-right --count recorded...head` prints "<behind>\t<ahead>".
    private func relation(recorded: String, head: String, in submodule: String,
                          action: ActionContext) async -> Result<(behind: Int, ahead: Int), CheckFailure> {
        if let cached = await cache.relation(submodule, recorded, head) { return .success(cached) }
        let arguments = GitRunner.arguments(inRepository: submodule, ["rev-list", "--left-right", "--count", "\(recorded)...\(head)"])
        let result = try? await runner.run(arguments, in: root, action: action)
        guard let result, result.succeeded else { return .failure(CheckFailure(result)) }
        let numbers = result.trimmedStdout.split(separator: "\t").compactMap { Int($0) }
        guard numbers.count == 2 else { return .failure(CheckFailure("unexpected rev-list output")) }
        let value = (behind: numbers[0], ahead: numbers[1])
        await cache.setRelation(submodule, recorded, head, value)
        return .success(value)
    }

    /// Up to 20 commits in `from..to`, newest first (empty when git can't list them; the counts still stand).
    private func summaries(from: String, to: String, in submodule: String, action: ActionContext) async -> [CommitSummary] {
        if let cached = await cache.summaries(submodule, from, to) { return cached }
        guard case .success(let loaded) = await CommitSummaryLoader.load("\(from)..\(to)", in: submodule, root: root,
                                                                         runner: runner, action: action)
        else { return [] }
        await cache.setSummaries(submodule, from, to, loaded.commits)
        return loaded.commits
    }

    /// nil when the submodule has no remote-tracking refs at all.
    private func isOnRemote(_ commit: String, in submodule: String, action: ActionContext) async -> Result<Bool?, CheckFailure> {
        if let cached = await cache.onRemote(submodule, commit) { return .success(cached) }
        let hasRefs: Bool
        if let cached = await cache.hasRemoteRefs(submodule) {
            hasRefs = cached
        } else {
            let arguments = GitRunner.arguments(inRepository: submodule, ["for-each-ref", "--count=1", "--format=%(refname)", "refs/remotes/"])
            let result = try? await runner.run(arguments, in: root, action: action)
            guard let result, result.succeeded else { return .failure(CheckFailure(result)) }
            hasRefs = !result.trimmedStdout.isEmpty
            await cache.setHasRemoteRefs(submodule, hasRefs)
        }
        guard hasRefs else { return .success(nil) }
        let arguments = GitRunner.arguments(inRepository: submodule, [
            "for-each-ref", "--count=1", "--format=%(refname)", "--contains", commit, "refs/remotes/",
        ])
        let result = try? await runner.run(arguments, in: root, action: action)
        guard let result, result.succeeded else { return .failure(CheckFailure(result)) }
        let value = !result.trimmedStdout.isEmpty
        await cache.setOnRemote(submodule, commit, value)
        return .success(value)
    }

    /// `merge-base --is-ancestor` exits 0 (yes) or 1 (no).
    private func isAncestor(_ older: String, of newer: String, in submodule: String,
                            action: ActionContext) async -> Result<Bool, CheckFailure> {
        if let cached = await cache.isAncestor(submodule, older, newer) { return .success(cached) }
        let arguments = GitRunner.arguments(inRepository: submodule, ["merge-base", "--is-ancestor", older, newer])
        let result = try? await runner.run(arguments, in: root, action: action, acceptedExitCodes: [0, 1])
        guard let result, result.isAnswer else { return .failure(CheckFailure(result)) }
        await cache.setIsAncestor(submodule, older, newer, result.succeeded)
        return .success(result.succeeded)
    }

    /// git's own message (never parsed), or what went wrong when there isn't one.
    struct CheckFailure: Error {
        var message: String

        init(_ message: String) { self.message = message }

        init(_ result: CommandResult?) {
            guard let result else {
                message = "The command was refused."
                return
            }
            let stderr = result.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
            message = stderr.isEmpty ? "\(result.record.commandLine) ended with \(result.status)." : stderr
        }
    }
}
