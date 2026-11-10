import Foundation
import Testing
@testable import GitFuseCore

@Suite struct ProjectSettingsTests {
    @Test func leavesOutNestedSubmodulesToo() {
        let settings = ProjectSettings(leftAlone: ["libs/design-system"])
        #expect(settings.isLeftAlone("libs/design-system"))
        #expect(settings.isLeftAlone("libs/design-system/icons"))
        #expect(!settings.isLeftAlone("libs/design-systems"))
        #expect(!settings.isLeftAlone(""))
        #expect(ProjectSettings().largeFileWarningBytes == 5 * 1024 * 1024)
        #expect(ProjectSettings(largeFileWarningMB: 25).largeFileWarningBytes == 25 * 1024 * 1024)
    }

    @Test func storesPerProjectAndDefaultsWhenMissing() throws {
        let folder = try TemporaryDirectory()
        let store = ProjectSettingsStore(directory: folder.url)
        let project = ProjectID(rawValue: "android-app-1")
        #expect(store.load(project) == ProjectSettings())
        let settings = ProjectSettings(leftAlone: ["libs/network"], autoFetchMinutes: 0, largeFileWarningMB: 10)
        try store.save(settings, for: project)
        #expect(store.load(project) == settings)
        #expect(store.load(ProjectID(rawValue: "other-2")) == ProjectSettings())
    }

    @Test func pushAndPullSkipSubmodulesLeftAlone() async throws {
        let fixtures = try await FreshFixtures.make()
        let runner = GitRunner(installation: testInstallation())
        let sink = RecordingSink()
        let graph = try await RepoOpener(runner: runner).assess(fixtures.androidApp, action: sink.context()).get().graph
        let engine = ProjectStatusEngine(runner: runner, graph: graph, recorder: sink)
        await engine.refresh(.everything)
        await engine.waitUntilIdle()
        let snapshot = await engine.current
        // libs/core has an unpushed commit.
        let push = await PushPlanner.draft(snapshot, runner: runner, action: sink.context(), rootName: "android-app")
        #expect(push.plan.steps.contains { $0.repository == "libs/core" })
        let leftAlone = ProjectSettings(leftAlone: ["libs/core"])
        let skipped = await PushPlanner.draft(snapshot, runner: runner, action: sink.context(), rootName: "android-app", settings: leftAlone)
        #expect(!skipped.plan.steps.contains { $0.repository == "libs/core" })

        let pull = await PullPlanner.draft(snapshot, runner: runner, action: sink.context(), rootName: "android-app",
                                           settings: ProjectSettings(leftAlone: ["libs/design-system"]))
        #expect(!pull.plan.steps.contains { $0.repository.hasPrefix("libs/design-system") })
        #expect(!pull.checks.contains { $0.title.contains("libs/design-system") })

        let all = SequenceExpander.expand(GitSequence(name: "S", steps: [SequenceStep(title: "s", kind: .git(["status"]), targets: .all)]),
                                          graph: snapshot.graph, branches: [:], values: [:], settings: leftAlone)
        #expect(all[0].repositories == ["", "libs/network", "libs/design-system", "libs/design-system/icons"])
    }
}
