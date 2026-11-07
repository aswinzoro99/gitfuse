import Foundation
import Testing
@testable import GitFuseCore

@Suite struct ChangeClassifierTests {
    /// /p (root, .git inside), /p/libs/core (git dir in root's .git/modules), /p/libs/ds with nested /p/libs/ds/icons,
    /// and an uninitialized /p/libs/new.
    private let graph = RepoGraph(root: URL(filePath: "/p"), nodes: [
        "": RepoNode(path: "", parentPath: nil, children: ["libs/core", "libs/ds", "libs/new"], isInitialized: true,
                     gitDirectory: "/p/.git", depth: 0),
        "libs/core": RepoNode(path: "libs/core", parentPath: "", children: [], isInitialized: true,
                              gitDirectory: "/p/.git/modules/libs/core", depth: 1),
        "libs/ds": RepoNode(path: "libs/ds", parentPath: "", children: ["libs/ds/icons"], isInitialized: true,
                            gitDirectory: "/p/.git/modules/libs/ds", depth: 1),
        "libs/ds/icons": RepoNode(path: "libs/ds/icons", parentPath: "libs/ds", children: [], isInitialized: true,
                                  gitDirectory: "/p/.git/modules/libs/ds/modules/icons", depth: 2),
        "libs/new": RepoNode(path: "libs/new", parentPath: "", children: [], isInitialized: false, gitDirectory: nil, depth: 1),
    ])

    private func classify(_ paths: String...) -> RefreshRequest {
        ChangeClassifier(graph: graph).classify(paths.map { FileEvent(path: $0) })
    }

    @Test func workingFilesBelongToTheInnermostRepository() {
        #expect(classify("/p/app/Main.kt").repositories == [""])
        #expect(classify("/p/libs/core/src/A.kt").repositories == ["libs/core"])
        #expect(classify("/p/libs/ds/icons/a.xml", "/p/libs/ds/Colors.kt").repositories == ["libs/ds/icons", "libs/ds"])
        #expect(classify("/p/libs/corex/file").repositories == [""])  // a sibling folder with a similar name
        #expect(classify("/elsewhere/file").isEmpty)
    }

    @Test func gitDirectoryChangesCountOnlyWhenTheyMatter() {
        #expect(classify("/p/.git/index").repositories == [""])
        #expect(classify("/p/.git/HEAD").repositories == [""])
        #expect(classify("/p/.git/modules/libs/core/refs/heads/main").repositories == ["libs/core"])
        #expect(classify("/p/.git/modules/libs/ds/modules/icons/index").repositories == ["libs/ds/icons"])
        #expect(classify("/p/.git/rebase-merge/done").repositories == [""])

        #expect(classify("/p/.git/objects/ab/cdef", "/p/.git/logs/HEAD", "/p/.git/index.lock",
                         "/p/.git/modules/libs/core/objects/pack/x.pack", "/p/.git/COMMIT_EDITMSG").isEmpty)
    }

    @Test func remoteRefChangesAreNoted() {
        let fetch = classify("/p/.git/modules/libs/core/FETCH_HEAD", "/p/.git/modules/libs/core/refs/remotes/origin/main")
        #expect(fetch.repositories == ["libs/core"])
        #expect(fetch.remoteRefsChanged == ["libs/core"])
        #expect(classify("/p/.git/packed-refs").remoteRefsChanged == [""])
        #expect(classify("/p/.git/refs/heads/main").remoteRefsChanged.isEmpty)
    }

    @Test func submoduleTreeChangesRebuildTheGraph() {
        #expect(classify("/p/.gitmodules").rebuildGraph)
        #expect(classify("/p/libs/ds/.gitmodules").rebuildGraph)
        #expect(classify("/p/libs/new/.git").rebuildGraph)
        #expect(classify("/p/libs/new/README.md").rebuildGraph)
        #expect(classify("/p/.git/modules/libs/new/HEAD").rebuildGraph)
        #expect(!classify("/p/libs/core/README.md").rebuildGraph)
    }

    @Test func droppedEventsMeanRescanEverything() {
        let request = ChangeClassifier(graph: graph).classify([FileEvent(path: "/p", needsRescan: true)])
        #expect(request.everything)
        #expect(request.allRemoteRefsChanged)
    }

    @Test func requestsMerge() {
        var request = RefreshRequest(repositories: ["a"])
        request.merge(RefreshRequest(repositories: ["b"], remoteRefsChanged: ["b"]))
        #expect(request == RefreshRequest(repositories: ["a", "b"], remoteRefsChanged: ["b"]))
        request.merge(.full)
        #expect(request.everything && request.rebuildGraph && request.allRemoteRefsChanged)
        #expect(RefreshRequest().isEmpty)
    }
}

@Suite struct FileWatcherTests {
    @Test func reportsChangedFiles() async throws {
        let folder = try TemporaryDirectory()
        let watcher = FileWatcher()
        #expect(watcher.start(paths: [folder.url.path], latency: 0.05))
        let target = folder.url.appending(path: "changed.txt")

        let received = Task {
            for await batch in watcher.events {
                if batch.contains(where: { $0.path == target.path }) { return true }
            }
            return false
        }
        try await Task.sleep(for: .milliseconds(200))
        try "hello".write(to: target, atomically: false, encoding: .utf8)
        let timeout = Task {
            try await Task.sleep(for: .seconds(5))
            watcher.stop()
        }

        #expect(await received.value)
        timeout.cancel()
        watcher.stop()
    }
}

@Suite(.serialized) struct ProjectStatusEngineTests {
    private func engine(for root: URL, sink: RecordingSink = RecordingSink(),
                        timing: ProjectStatusEngine.Timing = .init()) async throws -> ProjectStatusEngine {
        let runner = GitRunner(installation: testInstallation())
        let assessment = try await RepoOpener(runner: runner).assess(root, action: RecordingSink().context()).get()
        return ProjectStatusEngine(runner: runner, graph: assessment.graph, recorder: sink, timing: timing)
    }

    @Test func fullRefreshReadsEveryRepositoryAndPointer() async throws {
        let sink = RecordingSink()
        let engine = try await engine(for: try await Fixtures.androidApp, sink: sink)

        await engine.refresh(.everything)
        await engine.waitUntilIdle()
        let snapshot = await engine.current

        #expect(snapshot.statuses.count == 5)
        #expect(snapshot.failures.isEmpty)
        #expect(snapshot.statuses["libs/network"]?.isDetached == true)
        #expect(snapshot.pointers["libs/core"]?.health == .submoduleAhead)
        #expect(snapshot.pointers["libs/design-system/icons"]?.health == .inSync)
        #expect(snapshot.childrenToRecord(of: "") == ["libs/core"])
        #expect(snapshot.lastFetched[""] == nil)  // a fresh clone has never fetched
        #expect(!snapshot.isRefreshing)
        #expect(snapshot.refreshedAt != nil)

        let records = await sink.records
        #expect(records.allSatisfy { $0.action.isBackground && $0.action.title == "Refresh status" })
        #expect(records.allSatisfy { $0.commandClass == .readOnly && !$0.isFailure })

        let health = snapshot.health
        #expect(health.repositories == 5)
        #expect(health.changedPaths == 7)
        #expect(health.repositoriesWithChanges == 4)
        #expect(health.commitsToPush == 1)
        #expect(health.notRecorded == 1)
        #expect(health.detached == 1)
        #expect(health.headline == .init(level: .blocked, text: "1 detached"))
    }

    @Test func refreshingOneSubmoduleRunsOnlyItsCommands() async throws {
        let sink = RecordingSink()
        let engine = try await engine(for: try await Fixtures.androidApp, sink: sink)
        await engine.refresh(.everything)
        await engine.waitUntilIdle()

        await engine.refresh(RefreshRequest(repositories: ["libs/core"]), action: ActionInfo(title: "Just core"))
        await engine.waitUntilIdle()

        let core = await sink.records.filter { $0.action.title == "Just core" }
        // Its status and line counts; its pointer facts are cached.
        #expect(core.map(\.repository) == ["libs/core", "libs/core"])
        #expect(core.compactMap { CommandClassifier.classify($0.arguments).subcommand } == ["status", "diff"])
        #expect(!core.contains { $0.action.isBackground })
        #expect(await engine.current.pointers["libs/core"]?.health == .submoduleAhead)
    }

    @Test func requestsDuringARefreshBecomeOneFollowUp() async throws {
        let engine = try await engine(for: try await Fixtures.androidApp)

        await engine.refresh(.everything)
        for repository in ["", "libs/core", "libs/network", "libs/core"] {
            await engine.refresh(RefreshRequest(repositories: [repository]))
        }
        await engine.waitUntilIdle()

        #expect(await engine.refreshCount == 2)
    }

    @Test func debouncesFileEvents() async throws {
        let root = try await Fixtures.androidApp
        let engine = try await engine(for: root, timing: .init(debounce: .milliseconds(150), maximumDelay: .seconds(2)))

        for name in ["a", "b", "c"] {
            await engine.noteFileEvents([FileEvent(path: root.appending(path: "libs/core/\(name)").path)])
            try await Task.sleep(for: .milliseconds(30))
        }
        await engine.noteFileEvents([FileEvent(path: root.appending(path: ".git/objects/12/3456").path)])  // ignored
        await engine.waitUntilIdle()

        #expect(await engine.refreshCount == 1)
        let snapshot = await engine.current
        #expect(snapshot.statuses.keys.sorted() == ["libs/core"])
    }

    @Test func aContinuousStreamOfChangesStillRefreshes() async throws {
        let root = try await Fixtures.androidApp
        let engine = try await engine(for: root, timing: .init(debounce: .milliseconds(200), maximumDelay: .milliseconds(300)))

        let start = ContinuousClock.now
        while ContinuousClock.now - start < .milliseconds(700) {
            await engine.noteFileEvents([FileEvent(path: root.appending(path: "app/build/out.bin").path)])
            try await Task.sleep(for: .milliseconds(50))
        }
        await engine.waitUntilIdle()

        #expect(await engine.refreshCount >= 2)
    }

    @Test func editingAFileUpdatesTheSnapshot() async throws {
        // Writes, so it works on a copy.
        let folder = try TemporaryDirectory()
        let copy = folder.url.appending(path: "android-app")
        try FileManager.default.copyItem(at: try await Fixtures.androidApp, to: copy)
        let engine = try await engine(for: copy, timing: .init(debounce: .milliseconds(100), maximumDelay: .seconds(1)))
        await engine.refresh(.everything)
        await engine.waitUntilIdle()
        #expect(await engine.current.statuses["libs/design-system"]?.isClean == true)

        let watcher = FileWatcher()
        #expect(watcher.start(paths: await engine.watchedPaths, latency: 0.05))
        let forwarding = Task {
            for await events in watcher.events { await engine.noteFileEvents(events) }
        }
        defer {
            watcher.stop()
            forwarding.cancel()
        }
        let updates = await engine.updates()
        try await Task.sleep(for: .milliseconds(200))
        try "changed\n".write(to: copy.appending(path: "libs/design-system/src/Colors.kt"), atomically: false, encoding: .utf8)

        let deadline = ContinuousClock.now + .seconds(5)
        var seen = false
        for await snapshot in updates {
            if snapshot.statuses["libs/design-system"]?.unstaged == 1 {
                seen = true
                break
            }
            if ContinuousClock.now > deadline { break }
        }
        #expect(seen)
        await engine.stop()
    }

    @Test func rebuildsTheTreeWhenAsked() async throws {
        let engine = try await engine(for: try await Fixtures.pointerLab)

        await engine.refresh(.full)
        await engine.waitUntilIdle()
        let snapshot = await engine.current

        #expect(snapshot.graph.submodules.count == 6)
        #expect(snapshot.pointers.count == 6)
        let health = snapshot.health
        #expect(health.backwardsPointers == 1)
        #expect(health.unpushedPointers == 1)
        #expect(health.staleCheckouts == 2)
        #expect(health.unknownPointers == 2)
        #expect(health.commitsToPull >= 1)
        #expect(health.headline == .init(level: .blocked, text: "1 submodule going backwards"))
    }

    @Test func stopCancelsAndIgnoresRequests() async throws {
        let engine = try await engine(for: try await Fixtures.androidApp)
        await engine.stop()
        await engine.refresh(.everything)
        await engine.waitUntilIdle()
        #expect(await engine.refreshCount == 0)
    }
}

@Suite struct ProjectHealthTests {
    @Test func headlinePutsBlockedBeforeAttentionBeforeUnknown() {
        #expect(ProjectHealthSummary().headline == .init(level: .ok, text: "In sync"))
        #expect(ProjectHealthSummary(unknownPointers: 2).headline == .init(level: .unknown, text: "2 submodules can't be checked"))
        #expect(ProjectHealthSummary(changedPaths: 1, unknownPointers: 2).headline == .init(level: .attention, text: "1 change"))
        #expect(ProjectHealthSummary(changedPaths: 9, commitsToPush: 6).headline == .init(level: .attention, text: "6 to push"))
        #expect(ProjectHealthSummary(commitsToPush: 6, detached: 1).headline == .init(level: .blocked, text: "1 detached"))
        #expect(ProjectHealthSummary(unpushedPointers: 2, detached: 1).headline.text == "2 submodule commits not pushed")
        #expect(ProjectHealthSummary(uninitialized: 3).headline == .init(level: .attention, text: "3 not initialized"))
    }

    @Test func survivesBeingStoredWithRecentProjects() throws {
        let summary = ProjectHealthSummary(changedPaths: 3, commitsToPush: 1, asOf: Date(timeIntervalSince1970: 1_800_000_000))
        let project = RecentProject(id: ProjectID(rootPath: "/tmp/x"), path: "/tmp/x", name: "x", head: .branch("main"),
                                    submodules: .none, lastOpened: .now, health: summary)
        let decoded = try JSONDecoder().decode(RecentProject.self, from: JSONEncoder().encode(project))
        #expect(decoded.health == summary)

        // Phase 1 files have no health.
        let old = #"{"id":"x-12345678","path":"/tmp/x","name":"x","lastOpened":800000000}"#
        #expect(try JSONDecoder().decode(RecentProject.self, from: Data(old.utf8)).health == nil)
    }
}
