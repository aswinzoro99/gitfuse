import Foundation
import Testing
@testable import GitFuseCore

/// Opt-in timings of a status refresh on any repository: `GITFUSE_BENCH_REPO=<path> swift test --filter StatusPerformance`.
/// Read-only: it opens the project and refreshes status the way the app does (no index locks, no writes). Uses the
/// login shell's git (`GITFUSE_BENCH_GIT` overrides) with the owner's own git config, like the app.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["GITFUSE_BENCH_REPO"] != nil))
struct StatusPerformanceTests {
    @Test func timesARefresh() async throws {
        let environment = ProcessInfo.processInfo.environment
        let path = try #require(environment["GITFUSE_BENCH_REPO"])
        let gitPath = environment["GITFUSE_BENCH_GIT"] ?? "/usr/bin/git"
        var installation = testInstallation(executable: URL(filePath: gitPath))
        // Use the owner's real git config (core.fsmonitor, untracked cache…), as the app does.
        installation.environment["GIT_CONFIG_GLOBAL"] = nil
        installation.environment["GIT_CONFIG_NOSYSTEM"] = nil
        let runner = GitRunner(installation: installation)
        let sink = RecordingSink()
        let clock = ContinuousClock()

        var result: Result<RepoAssessment, RepoOpenError>?
        let open = await measure(clock) {
            result = await RepoOpener(runner: runner).assess(URL(filePath: path), action: sink.context("open"))
        }
        let graph = try #require(try result?.get()).graph
        let engine = ProjectStatusEngine(runner: runner, graph: graph, recorder: sink)

        let cold = await measure(clock) {
            await engine.refresh(.everything, action: ActionInfo(title: "cold"))
            await engine.waitUntilIdle()
        }
        let warm = await measure(clock) {
            await engine.refresh(RefreshRequest(everything: true), action: ActionInfo(title: "warm"))
            await engine.waitUntilIdle()
        }
        let one = await measure(clock) {
            await engine.refresh(RefreshRequest(repositories: [graph.submodules.first(where: \.isInitialized)?.path ?? ""]),
                                 action: ActionInfo(title: "one"))
            await engine.waitUntilIdle()
        }
        let root = await measure(clock) {
            await engine.refresh(RefreshRequest(repositories: [""]), action: ActionInfo(title: "root"))
            await engine.waitUntilIdle()
        }

        // Planning Sync and Update is read-only too (no fetch here): what pressing Sync… / Update… costs before the plan shows.
        let snapshotForPlans = await engine.current
        var syncSteps = 0, updateSteps = 0
        let sync = await measure(clock) {
            syncSteps = await SubmoduleSyncPlanner.draft(snapshotForPlans, runner: runner, action: sink.context("sync plan"),
                                                         rootName: "app").plan.steps.count
        }
        let update = await measure(clock) {
            updateSteps = await SubmoduleUpdatePlanner.draft(snapshotForPlans, runner: runner, action: sink.context("update plan"),
                                                             rootName: "app").plan.steps.count
        }

        let records = await sink.records
        func summary(_ title: String) -> String {
            let group = records.filter { $0.action.title == title }
            let slowest = group.max { ($0.duration ?? 0) < ($1.duration ?? 0) }
            return "\(group.count) commands, slowest \(Int((slowest?.duration ?? 0) * 1000)) ms: \(slowest?.commandLine ?? "-")"
        }
        let snapshot = await engine.current
        print("""
            GitFuse status timings for \(path)
              repos: \(graph.initialized.count) initialized, \(graph.submodules.count) submodules
              open (tree):          \(open)  \(summary("open"))
              cold full refresh:    \(cold)  \(summary("cold"))
              warm full refresh:    \(warm)  \(summary("warm"))
              one submodule:        \(one)  \(summary("one"))
              root only:            \(root)  \(summary("root"))
              plan Sync:            \(sync)  \(summary("sync plan")) → \(syncSteps) steps
              plan Update:          \(update)  \(summary("update plan")) → \(updateSteps) steps
              changed paths: \(snapshot.health.changedPaths), failures: \(snapshot.failures.count)
            """)
        #expect(records.allSatisfy { $0.commandClass == .readOnly })
    }

    private func measure(_ clock: ContinuousClock, _ work: () async -> Void) async -> Duration {
        let start = clock.now
        await work()
        return clock.now - start
    }
}
