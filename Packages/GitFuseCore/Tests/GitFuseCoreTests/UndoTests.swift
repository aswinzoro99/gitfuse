import Foundation
import Testing
@testable import GitFuseCore

@Suite struct UndoTests {
    /// Commit identity from the environment, so the fixture copies need no config changes.
    private let runner = GitRunner(installation: testInstallation(extraEnvironment: [
        "GIT_AUTHOR_NAME": "Test", "GIT_AUTHOR_EMAIL": "test@gitfuse.invalid",
        "GIT_COMMITTER_NAME": "Test", "GIT_COMMITTER_EMAIL": "test@gitfuse.invalid",
    ]))

    /// Saves the undo point, runs the plan, completes the point: what the app does around an approved plan.
    private func runWithUndo(_ plan: Plan, root: URL, runner: GitRunner, sink: RecordingSink) async throws -> UndoPoint {
        let graph = try await RepoOpener(runner: runner).assess(root, action: sink.context()).get().graph
        let id = UndoPlanner.makeID()
        let point = try #require(await UndoPlanner.capture(plan: plan, id: id, title: plan.title, graph: graph, runner: runner,
                                                           action: sink.context()))
        let snapshot = UndoPlanner.snapshotPlan(id: id, title: plan.title, repositories: point.repos.map(\.repository), root: root,
                                                rootName: "android-app")
        #expect(try await snapshot.approve().run(with: runner, action: sink.context()).failure == nil)
        let result = await PlanRunner(plan: try plan.approve(), runner: runner, action: sink.context()).run()
        #expect(result.succeeded)
        return await UndoPlanner.complete(point, root: root, runner: runner, action: sink.context())
    }

    @Test func undoesACascadeCommitAndBringsChangesBackStaged() async throws {
        let fixtures = try await FreshFixtures.make()
        let root = fixtures.androidApp
        let sink = RecordingSink()
        let parentBefore = try rawGit(["rev-parse", "HEAD"], in: root)
        let coreBefore = try rawGit(["-C", "libs/core", "rev-parse", "HEAD"], in: root)
        let pointerBefore = try rawGit(["ls-files", "--stage", "--", "libs/core"], in: root)
        _ = try rawGit(["-C", "libs/core", "add", "src/auth/Session.kt"], in: root)

        let plan = Plan(title: "Commit across 2 repos", projectRoot: root, steps: [
            PlanStep(repository: "libs/core", arguments: ["commit", "-m", "Session fix"], explanation: ""),
            PlanStep(repository: "", arguments: ["--literal-pathspecs", "add", "--", "libs/core"], explanation: ""),
            PlanStep(repository: "", arguments: ["commit", "-m", "Record core"], explanation: ""),
        ])
        #expect(UndoPlanner.repositories(changingHeadIn: plan) == ["", "libs/core"])
        #expect(UndoPlanner.repositories(changingHeadIn: RepoOperation.merge.abortPlan(repository: "", root: root, name: "x")).isEmpty)
        #expect(UndoPlanner.repositories(changingHeadIn: RepoOperation.rebase.continuePlan(repository: "", root: root, name: "x")).isEmpty)
        let point = try await runWithUndo(plan, root: root, runner: runner, sink: sink)
        #expect(point.movedRepos.count == 2)
        #expect(point.repos.allSatisfy { $0.commitOnly })
        #expect(try rawGit(["rev-parse", point.reference], in: root) == parentBefore)
        #expect(try rawGit(["-C", "libs/core", "rev-parse", point.reference], in: root) == coreBefore)

        let undo = UndoPlanner.undoPlan(point, root: root, rootName: "android-app")
        #expect(undo.steps.map(\.repository) == ["", "", "libs/core"])
        #expect(undo.steps[0].arguments == ["reset", "--soft", String(parentBefore.prefix(7))])
        #expect(undo.steps[1].arguments == ["reset", "-q", String(parentBefore.prefix(7)), "--", "libs/core"])
        #expect(await UndoPlanner.problems(point, root: root, rootName: "android-app", runner: runner, action: sink.context()).isEmpty)
        #expect(await PlanRunner(plan: try undo.approve(), runner: runner, action: sink.context()).run().succeeded)

        #expect(try rawGit(["rev-parse", "HEAD"], in: root) == parentBefore)
        #expect(try rawGit(["-C", "libs/core", "rev-parse", "HEAD"], in: root) == coreBefore)
        #expect(try rawGit(["ls-files", "--stage", "--", "libs/core"], in: root) == pointerBefore)
        #expect(try rawGit(["-C", "libs/core", "diff", "--cached", "--name-only"], in: root) == "src/auth/Session.kt")
    }

    @Test func undoesADetachedFixByDeletingTheNewBranch() async throws {
        let fixtures = try await FreshFixtures.make()
        let root = fixtures.androidApp
        let sink = RecordingSink()
        let before = try rawGit(["-C", "libs/network", "rev-parse", "HEAD"], in: root)
        _ = try rawGit(["-C", "libs/network", "add", "-A"], in: root)
        let plan = Plan(title: "Commit network", projectRoot: root, steps: [
            PlanStep(repository: "libs/network", arguments: ["switch", "-c", "fix/retry"], explanation: ""),
            PlanStep(repository: "libs/network", arguments: ["commit", "-m", "Retry"], explanation: ""),
        ])
        let point = try await runWithUndo(plan, root: root, runner: runner, sink: sink)
        let undo = UndoPlanner.undoPlan(point, root: root, rootName: "android-app")
        #expect(undo.steps.map(\.arguments) == [["reset", "--soft", String(before.prefix(7))], ["switch", "--detach", String(before.prefix(7))],
                                                ["branch", "-D", "fix/retry"]])
        #expect(undo.steps.last?.effectiveRisk == .destructive)
        #expect(await PlanRunner(plan: try undo.approve(confirmingDestructiveSteps: true), runner: runner, action: sink.context()).run().succeeded)
        #expect(try rawGit(["-C", "libs/network", "rev-parse", "HEAD"], in: root) == before)
        #expect(try rawGit(["-C", "libs/network", "symbolic-ref", "--quiet", "HEAD"], in: root).isEmpty)
        #expect(try rawGit(["-C", "libs/network", "for-each-ref", "refs/heads/fix/retry"], in: root).isEmpty)
    }

    @Test func undoesAPullWithKeepAndAllowsItAlthoughTheCommitsAreOnTheRemote() async throws {
        let fixtures = try await FreshFixtures.make()
        let root = fixtures.androidApp
        let sink = RecordingSink()
        let mate = try fixtures.teammateClone()
        try "teammate\n".write(to: mate.appending(path: "MATE.md"), atomically: true, encoding: .utf8)
        _ = try teammateGit(["add", "MATE.md"], in: mate)
        _ = try teammateGit(["commit", "-qm", "Teammate"], in: mate)
        _ = try teammateGit(["push", "-q", "origin", "feature/login"], in: mate)
        _ = try rawGit(["fetch", "-q"], in: root)
        let before = try rawGit(["rev-parse", "HEAD"], in: root)

        let plan = Plan(title: "Pull", projectRoot: root, steps: [
            PlanStep(repository: "", arguments: ["pull", "--ff-only"], explanation: ""),
        ])
        let point = try await runWithUndo(plan, root: root, runner: runner, sink: sink)
        #expect(point.repos[0].commitOnly == false)
        #expect(point.repos[0].afterWasOnRemote)
        #expect(await UndoPlanner.problems(point, root: root, rootName: "android-app", runner: runner, action: sink.context()).isEmpty)
        let undo = UndoPlanner.undoPlan(point, root: root, rootName: "android-app")
        #expect(undo.steps.map(\.arguments) == [["reset", "--keep", String(before.prefix(7))]])
        #expect(await PlanRunner(plan: try undo.approve(), runner: runner, action: sink.context()).run().succeeded)
        #expect(try rawGit(["rev-parse", "HEAD"], in: root) == before)
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "MATE.md").path))
        // The owner's own uncommitted edit survived.
        #expect(try rawGit(["status", "--porcelain"], in: root).contains("LoginScreen.kt"))
    }

    @Test func refusesAfterAPushOrAnotherCommit() async throws {
        let fixtures = try await FreshFixtures.make()
        let root = fixtures.androidApp
        let sink = RecordingSink()
        _ = try rawGit(["-C", "libs/core", "add", "-A"], in: root)
        let plan = Plan(title: "Commit core", projectRoot: root, steps: [
            PlanStep(repository: "libs/core", arguments: ["commit", "-m", "Core"], explanation: ""),
        ])
        let point = try await runWithUndo(plan, root: root, runner: runner, sink: sink)
        _ = try rawGit(["-C", "libs/core", "push", "-q", "origin", "feature/login"], in: root)
        let pushed = await UndoPlanner.problems(point, root: root, rootName: "android-app", runner: runner, action: sink.context())
        #expect(pushed.first?.contains("pushed") == true)

        _ = try teammateGit(["-C", "libs/core", "commit", "-q", "--allow-empty", "-m", "Later"], in: root)
        let moved = await UndoPlanner.problems(point, root: root, rootName: "android-app", runner: runner, action: sink.context())
        #expect(moved.first?.contains("moved since") == true)
    }
}

@Suite struct UndoPruningTests {
    @Test func cleansUpAllButTheNewestUndoPointsWithConfirmation() async throws {
        let fixtures = try await FreshFixtures.make()
        let root = fixtures.androidApp
        let runner = GitRunner(installation: testInstallation())
        let sink = RecordingSink()
        for day in 1...25 {
            _ = try rawGit(["update-ref", String(format: "refs/gitfuse/snapshots/202610%02d-120000", day), "HEAD"], in: root)
        }
        let stale = await UndoPlanner.staleSnapshots(["", "libs/core"], root: root, runner: runner, action: sink.context())
        #expect(stale.keys.sorted() == [""])
        #expect(stale[""]?.count == 25 - UndoPlanner.kept)
        #expect(stale[""]?.first == "refs/gitfuse/snapshots/20261005-120000")
        let plan = UndoPlanner.cleanUpPlan(stale, root: root, rootName: "android-app")
        #expect(plan.hasDestructiveSteps)
        #expect(throws: (any Error).self) { try plan.approve() }
        #expect(try await plan.approve(confirmingDestructiveSteps: true).run(with: runner, action: sink.context()).failure == nil)
        let left = try rawGit(["for-each-ref", "--format=%(refname)", "refs/gitfuse/snapshots"], in: root).split(separator: "\n")
        #expect(left.count == UndoPlanner.kept)
        #expect(left.contains { $0.hasSuffix("20261025-120000") })
        #expect(!left.contains { $0.hasSuffix("20261001-120000") })
    }
}
