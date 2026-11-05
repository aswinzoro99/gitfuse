import Foundation

/// Everything GitFuse currently knows about a project's repositories.
public struct ProjectStatusSnapshot: Hashable, Sendable {
    public var graph: RepoGraph
    /// Repository path → its status. Missing until its first refresh, or when reading it failed.
    public var statuses: [String: RepoStatus]
    /// Repository path → git's message, when its status couldn't be read.
    public var failures: [String: String]
    /// Submodule path → its pointer report (initialized submodules only).
    public var pointers: [String: PointerReport]
    /// Repository path → when it last fetched (the time `FETCH_HEAD` was written).
    public var lastFetched: [String: Date]
    /// Repository path → lines added/deleted per changed path since the last commit (staged and unstaged together).
    public var lineCounts: [String: [String: NumstatParser.Entry]]
    /// Repository path → how many times its status was read; views reload a shown diff when it changes.
    public var revisions: [String: Int]
    /// Repository path → the operation in progress (merge, rebase, cherry-pick, revert), from its git directory.
    public var operations: [String: RepoOperation]
    public var refreshedAt: Date?
    public var isRefreshing: Bool

    public init(graph: RepoGraph) {
        self.graph = graph
        statuses = [:]
        failures = [:]
        pointers = [:]
        lastFetched = [:]
        lineCounts = [:]
        revisions = [:]
        operations = [:]
        refreshedAt = nil
        isRefreshing = false
    }

    /// Submodules whose checkout has commits the parent doesn't record yet, directly below `path`.
    public func childrenToRecord(of path: String) -> [String] {
        (graph[path]?.children ?? []).filter { pointers[$0]?.needsRecording == true }
    }

    public var health: ProjectHealthSummary { ProjectHealthSummary(self) }
}

/// Keeps a project's status current: reads status and pointers when asked, merges requests that arrive while a
/// refresh runs into one follow-up refresh, and debounces file-change events.
///
/// Repositories are read in parallel (GitRunner caps the number of git processes). Only one refresh runs at a time,
/// so results always arrive in order. `stop()` cancels the running refresh; its git processes are stopped.
public actor ProjectStatusEngine {
    public struct Timing: Sendable {
        /// Quiet time after the last file change before refreshing.
        public var debounce: Duration
        /// During a continuous stream of changes (a build, a big checkout), refresh at least this often.
        public var maximumDelay: Duration

        public init(debounce: Duration = .milliseconds(500), maximumDelay: Duration = .seconds(3)) {
            self.debounce = debounce
            self.maximumDelay = maximumDelay
        }
    }

    public nonisolated let runner: GitRunner
    public nonisolated let recorder: any CommandRecorder
    public nonisolated let timing: Timing
    private let cache = PointerFactsCache()
    private var snapshot: ProjectStatusSnapshot
    private var classifier: ChangeClassifier
    private var parentPointers: [String: ParentPointers] = [:]
    private var subscribers: [UUID: AsyncStream<ProjectStatusSnapshot>.Continuation] = [:]

    private var pending = RefreshRequest()
    private var pendingAction: ActionInfo?
    private var worker: Task<Void, Never>?
    private var debounced = RefreshRequest()
    private var debounceStart: ContinuousClock.Instant?
    private var debounceTask: Task<Void, Never>?
    private var stopped = false
    /// Number of refreshes performed (for tests).
    public private(set) var refreshCount = 0

    public init(runner: GitRunner, graph: RepoGraph, recorder: any CommandRecorder, timing: Timing = Timing()) {
        self.runner = runner
        self.recorder = recorder
        self.timing = timing
        snapshot = ProjectStatusSnapshot(graph: graph)
        classifier = ChangeClassifier(graph: graph)
    }

    public var current: ProjectStatusSnapshot { snapshot }

    /// The current snapshot, then one after every refresh, until the consumer stops listening.
    public func updates() -> AsyncStream<ProjectStatusSnapshot> {
        let (stream, continuation) = AsyncStream<ProjectStatusSnapshot>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        subscribers[id] = continuation
        continuation.yield(snapshot)
        continuation.onTermination = { _ in
            Task { await self.removeSubscriber(id) }
        }
        return stream
    }

    /// Folders to watch: the project folder plus git directories outside it.
    public var watchedPaths: [String] {
        [snapshot.graph.root.path] + classifier.externalGitDirectories(root: snapshot.graph.root)
    }

    /// Refreshes now (or right after the running refresh). Commands are recorded under `action`, or under a
    /// background "Refresh status" action when nil.
    public func refresh(_ request: RefreshRequest, action: ActionInfo? = nil) {
        guard !stopped, !request.isEmpty else { return }
        pending.merge(request)
        if let action { pendingAction = action }
        if worker == nil {
            worker = Task { await self.drain() }
        }
    }

    /// Changed paths from the file watcher: refreshes the affected repositories once things are quiet for
    /// `timing.debounce` (or after `timing.maximumDelay` at the latest).
    public func noteFileEvents(_ events: [FileEvent]) {
        guard !stopped else { return }
        let request = classifier.classify(events)
        guard !request.isEmpty else { return }
        debounced.merge(request)
        let now = ContinuousClock.now
        let start = debounceStart ?? now
        debounceStart = start
        let deadline = min(now + timing.debounce, start + timing.maximumDelay)
        debounceTask?.cancel()
        debounceTask = Task {
            try? await Task.sleep(until: deadline, clock: .continuous)
            guard !Task.isCancelled else { return }
            self.flushDebounced()
        }
    }

    /// Waits until no refresh is running or pending (debounced events included).
    public func waitUntilIdle() async {
        while true {
            if let debounceTask {
                await debounceTask.value
            } else if let worker {
                await worker.value
            } else {
                return
            }
        }
    }

    /// Cancels the running refresh and ignores further requests.
    public func stop() {
        stopped = true
        debounceTask?.cancel()
        debounceTask = nil
        worker?.cancel()
        for continuation in subscribers.values { continuation.finish() }
        subscribers = [:]
    }

    // MARK: - Refreshing

    private func flushDebounced() {
        let request = debounced
        debounced = RefreshRequest()
        debounceStart = nil
        debounceTask = nil
        refresh(request)
    }

    private func drain() async {
        while !pending.isEmpty, !Task.isCancelled {
            let request = pending
            pending = RefreshRequest()
            let action = pendingAction ?? .background(title(for: request))
            pendingAction = nil
            snapshot.isRefreshing = true
            publish()
            await perform(request, context: ActionContext(action, recorder: recorder))
        }
        worker = nil
        snapshot.isRefreshing = false
        publish()
    }

    private func title(for request: RefreshRequest) -> String {
        if request.everything || request.rebuildGraph { return "Refresh status" }
        let repositories = request.repositories.union(request.remoteRefsChanged)
        if repositories.count == 1, let only = repositories.first {
            return "Refresh status · " + (only.isEmpty ? snapshot.graph.root.lastPathComponent : only)
        }
        return "Refresh status · \(repositories.count) repos"
    }

    private func perform(_ original: RefreshRequest, context: ActionContext) async {
        var request = original
        refreshCount += 1
        if request.rebuildGraph, let gitDirectory = snapshot.graph.rootNode.gitDirectory {
            guard let graph = try? await RepoGraphBuilder(runner: runner)
                .build(root: snapshot.graph.root, rootGitDirectory: gitDirectory, action: context)
            else { return }  // cancelled
            adopt(graph)
            request.everything = true
        }
        if request.allRemoteRefsChanged {
            await cache.invalidateAllRemoteFacts()
        } else {
            await cache.invalidateRemoteFacts(request.remoteRefsChanged)
        }

        let graph = snapshot.graph
        let wanted = request.repositories.union(request.remoteRefsChanged)
        let targets = graph.initialized.filter { request.everything || wanted.contains($0.path) }
        guard !targets.isEmpty else { return }

        // 1. Status of each repository.
        let statuses = await Self.readStatuses(targets.map(\.path), root: graph.root, runner: runner, context: context)
        if Task.isCancelled { return }
        for (path, result) in statuses {
            switch result {
            case .success(let status):
                snapshot.statuses[path] = status
                snapshot.failures[path] = nil
            case .failure(let failure):
                snapshot.statuses[path] = nil
                snapshot.failures[path] = failure.message
            }
            if let gitDirectory = graph[path]?.gitDirectory {
                snapshot.lastFetched[path] = Self.fetchDate(gitDirectory: gitDirectory)
                snapshot.operations[path] = RepoOperation.detect(gitDirectory: gitDirectory)
            }
        }

        // 1b. Line counts for repositories with tracked changes (`diff HEAD --numstat`).
        let counted = targets.compactMap { node -> (String, [String])? in
            guard let status = snapshot.statuses[node.path], status.headCommit != nil else { return nil }
            let paths = status.changes.filter { !$0.isUntracked }.flatMap { [$0.path, $0.originalPath].compactMap { $0 } }
            return paths.isEmpty ? nil : (node.path, paths)
        }
        let counts = await Self.readLineCounts(counted, root: graph.root, runner: runner, context: context)
        if Task.isCancelled { return }
        for node in targets {
            snapshot.lineCounts[node.path] = counts[node.path] ?? [:]
            snapshot.revisions[node.path, default: 0] += 1
        }

        // 2. The pointers each refreshed parent records.
        let parents = targets.filter { !$0.children.isEmpty && snapshot.statuses[$0.path] != nil }
        let currentStatuses = snapshot.statuses
        let jobs = parents.map { parent -> PointerJob in
            let status = currentStatuses[parent.path]
            return PointerJob(parent: parent.path, submodules: parent.children.compactMap { graph[$0]?.pathInParent },
                              upstream: status?.upstreamIsGone == false ? status?.upstream : nil)
        }
        let read = await Self.readPointers(jobs, root: graph.root, runner: runner, context: context)
        if Task.isCancelled { return }
        for (path, result) in read {
            parentPointers[path] = try? result.get()
        }

        // 3. Pointer health of refreshed submodules and of every submodule of a refreshed parent.
        let targetPaths = Set(targets.map(\.path))
        let children = graph.submodules.filter { child in
            child.isInitialized && (targetPaths.contains(child.path) || targetPaths.contains(child.parentPath ?? ""))
        }
        let checker = PointerChecker(runner: runner, root: graph.root, cache: cache)
        let checks = children.map { child in
            CheckJob(submodule: child.path, pathInParent: child.pathInParent, checkedOut: currentStatuses[child.path]?.headCommit,
                     pointers: child.parentPath.flatMap { parentPointers[$0] })
        }
        let reports = await Self.check(checks, checker: checker, context: context)
        if Task.isCancelled { return }
        for (path, report) in reports {
            snapshot.pointers[path] = report
        }
        snapshot.refreshedAt = .now
        publish()
    }

    private struct StatusFailure: Error, Sendable {
        var message: String
    }

    private struct PointerJob: Sendable {
        var parent: String
        var submodules: [String]
        var upstream: String?
    }

    private struct CheckJob: Sendable {
        var submodule: String
        var pathInParent: String
        var checkedOut: String?
        var pointers: ParentPointers?
    }

    private nonisolated static func readPointers(_ jobs: [PointerJob], root: URL, runner: GitRunner,
                                                 context: ActionContext) async -> [(String, Result<ParentPointers, PointerReadError>)] {
        await withTaskGroup(of: (String, Result<ParentPointers, PointerReadError>).self) { group in
            for job in jobs {
                group.addTask {
                    (job.parent, await ParentPointers.read(parent: job.parent, submodules: job.submodules, upstream: job.upstream,
                                                           root: root, runner: runner, action: context))
                }
            }
            var results: [(String, Result<ParentPointers, PointerReadError>)] = []
            for await result in group { results.append(result) }
            return results
        }
    }

    private nonisolated static func check(_ jobs: [CheckJob], checker: PointerChecker,
                                          context: ActionContext) async -> [(String, PointerReport?)] {
        await withTaskGroup(of: (String, PointerReport?).self) { group in
            for job in jobs {
                group.addTask {
                    guard let pointers = job.pointers else { return (job.submodule, nil) }
                    return (job.submodule, await checker.check(submodule: job.submodule, pathInParent: job.pathInParent,
                                                               checkedOut: job.checkedOut, pointers: pointers, action: context))
                }
            }
            var results: [(String, PointerReport?)] = []
            for await result in group { results.append(result) }
            return results
        }
    }

    /// `diff HEAD --numstat` limited to the changed paths (so git doesn't scan the whole working tree again); without
    /// a pathspec when there are very many.
    private nonisolated static func readLineCounts(_ repositories: [(String, [String])], root: URL, runner: GitRunner,
                                                   context: ActionContext) async -> [String: [String: NumstatParser.Entry]] {
        await withTaskGroup(of: (String, [String: NumstatParser.Entry]?).self) { group in
            for (path, changed) in repositories {
                group.addTask {
                    let pathspec = changed.count <= 200 ? ["--"] + changed : []
                    let arguments = GitRunner.arguments(inRepository: path, [
                        "--literal-pathspecs", "diff", "HEAD", "--numstat", "-z", "--no-color", "--no-ext-diff", "--no-textconv",
                        "--no-relative", "--find-renames", "--ignore-submodules=all",
                    ] + pathspec)
                    guard let result = try? await runner.run(arguments, in: root, action: context), result.succeeded else {
                        return (path, nil)
                    }
                    return (path, NumstatParser.parse(result.stdout))
                }
            }
            var results: [String: [String: NumstatParser.Entry]] = [:]
            for await (path, counts) in group { results[path] = counts }
            return results
        }
    }

    private nonisolated static func readStatuses(_ paths: [String], root: URL, runner: GitRunner,
                                                 context: ActionContext) async -> [(String, Result<RepoStatus, StatusFailure>)] {
        await withTaskGroup(of: (String, Result<RepoStatus, StatusFailure>).self) { group in
            for path in paths {
                group.addTask { (path, await readStatus(path, root: root, runner: runner, context: context)) }
            }
            var results: [(String, Result<RepoStatus, StatusFailure>)] = []
            for await result in group { results.append(result) }
            return results
        }
    }

    private nonisolated static func readStatus(_ path: String, root: URL, runner: GitRunner,
                                               context: ActionContext) async -> Result<RepoStatus, StatusFailure> {
        guard let result = try? await runner.run(RepoStatus.arguments(inRepository: path), in: root, action: context) else {
            return .failure(StatusFailure(message: "The command was refused."))
        }
        guard result.succeeded else {
            let message = result.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(StatusFailure(message: message.isEmpty ? "git status ended with \(result.status)." : message))
        }
        do {
            return .success(try RepoStatus.parse(result.stdout))
        } catch {
            return .failure(StatusFailure(message: "GitFuse couldn't read git's status output (\(error))."))
        }
    }

    /// Takes a rebuilt tree, dropping state of repositories that are gone.
    private func adopt(_ graph: RepoGraph) {
        snapshot.graph = graph
        classifier = ChangeClassifier(graph: graph)
        let paths = Set(graph.nodes.keys)
        snapshot.statuses = snapshot.statuses.filter { paths.contains($0.key) }
        snapshot.failures = snapshot.failures.filter { paths.contains($0.key) }
        snapshot.pointers = snapshot.pointers.filter { graph[$0.key]?.isInitialized == true }
        snapshot.lastFetched = snapshot.lastFetched.filter { paths.contains($0.key) }
        snapshot.lineCounts = snapshot.lineCounts.filter { paths.contains($0.key) }
        parentPointers = parentPointers.filter { paths.contains($0.key) }
    }

    private static func fetchDate(gitDirectory: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: gitDirectory + "/FETCH_HEAD"))?[.modificationDate] as? Date
    }

    private func publish() {
        for continuation in subscribers.values {
            continuation.yield(snapshot)
        }
    }

    private func removeSubscriber(_ id: UUID) {
        subscribers[id] = nil
    }
}
