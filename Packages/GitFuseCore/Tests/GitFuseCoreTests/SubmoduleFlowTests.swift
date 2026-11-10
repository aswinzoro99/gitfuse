import Foundation
import Testing
@testable import GitFuseCore

/// Sync submodules, Update submodules, Set up submodules and the "after versions change" command, on private fixtures.
@Suite struct SubmoduleFlowTests {
    let runner = GitRunner(installation: testInstallation(extraEnvironment: [
        "GIT_AUTHOR_NAME": "Test", "GIT_AUTHOR_EMAIL": "test@gitfuse.invalid",
        "GIT_COMMITTER_NAME": "Test", "GIT_COMMITTER_EMAIL": "test@gitfuse.invalid",
        "GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": "protocol.file.allow", "GIT_CONFIG_VALUE_0": "always",
    ]))
    let sink = RecordingSink()

    private func snapshot(_ root: URL) async throws -> ProjectStatusSnapshot {
        let assessment = try await RepoOpener(runner: runner).assess(root, action: sink.context()).get()
        let engine = ProjectStatusEngine(runner: runner, graph: assessment.graph, recorder: sink)
        await engine.refresh(.full)
        await engine.waitUntilIdle()
        return await engine.current
    }

    private func run(_ plan: Plan, title: String = "Run") async throws -> PlanRunSummary {
        await PlanRunner(plan: try plan.approve(), runner: runner, action: sink.context(title)).run()
    }

    private func git(_ arguments: [String], _ directory: URL) throws -> String {
        try teammateGit(arguments, in: directory)
    }

    // MARK: .gitmodules

    @Test func readsPathsAndBranchesFromGitmodules() {
        let output = Data(("submodule.packages/fia.path\npackages/fia\u{0}submodule.packages/fia.branch\nrelease/12_nov\u{0}"
            + "submodule.ui.v2.path\npackages/fy_ui/\u{0}submodule.ui.v2.branch\n.\u{0}submodule.lonely.branch\nmain\u{0}").utf8)
        #expect(Gitmodules.parse(output) == [
            Gitmodules.Entry(path: "packages/fia", branch: "release/12_nov"),
            Gitmodules.Entry(path: "packages/fy_ui", branch: "."),
        ])
    }

    @Test func theRepoTreeKnowsWhichBranchASubmoduleFollows() async throws {
        let fixtures = try await FreshFixtures.make()
        let root = fixtures.androidApp
        _ = try git(["config", "--file", ".gitmodules", "submodule.libs/core.branch", "feature/login"], root)
        let graph = try await snapshot(root).graph
        #expect(graph["libs/core"]?.followBranch == "feature/login")
        #expect(graph["libs/network"]?.followBranch == nil)
    }

    // MARK: Sync

    @Test func syncFastForwardsABranchThatIsBehindWhatTheParentUses() async throws {
        let fixtures = try await FreshFixtures.make()
        let root = fixtures.androidApp
        let designSystem = root.appending(path: "libs/design-system")
        let old = try git(["rev-parse", "HEAD"], designSystem)
        // The parent records a newer design-system commit than the checkout has (a pulled parent, unsynced submodule).
        try "tokens\n".write(to: designSystem.appending(path: "Tokens.kt"), atomically: true, encoding: .utf8)
        _ = try git(["add", "Tokens.kt"], designSystem)
        _ = try git(["commit", "-q", "-m", "Add tokens"], designSystem)
        let new = try git(["rev-parse", "HEAD"], designSystem)
        _ = try git(["add", "libs/design-system"], root)
        _ = try git(["commit", "-q", "-m", "Bump design-system"], root)
        _ = try git(["reset", "-q", "--hard", old], designSystem)

        let draft = await SubmoduleSyncPlanner.draft(try await snapshot(root), runner: runner, action: sink.context(),
                                                     rootName: "android-app")

        #expect(draft.plan.steps.map(\.arguments) == [["merge", "--ff-only", new]])
        #expect(draft.plan.steps.first?.repository == "libs/design-system")
        // libs/core has a commit the parent doesn't record yet: that's new work, left alone.
        #expect(draft.checks.contains { $0.kind == .localCommitsKept(repository: "libs/core") })
        #expect(try await run(draft.plan).succeeded)
        #expect(try git(["rev-parse", "HEAD"], designSystem) == new)
        #expect(try git(["branch", "--show-current"], designSystem) == "main")
    }

    @Test func syncPutsASubmoduleOnTheBranchGitmodulesNamesAfterTheParentSwitchesBranch() async throws {
        let fixtures = try await FreshFixtures.make()
        let root = fixtures.androidApp
        let network = root.appending(path: "libs/network")
        // A teammate starts release/2 in network; the parent's branch uses that commit and names the branch.
        let teammate = try fixtures.teammateClone()
        let teammateNetwork = teammate.appending(path: "libs/network")
        _ = try git(["switch", "-q", "-c", "release/2", "origin/main"], teammateNetwork)
        try "class Release2\n".write(to: teammateNetwork.appending(path: "src/Release2.kt"), atomically: true, encoding: .utf8)
        _ = try git(["add", "-A"], teammateNetwork)
        _ = try git(["commit", "-q", "-m", "Release 2"], teammateNetwork)
        _ = try git(["push", "-q", "origin", "release/2"], teammateNetwork)
        let release = try git(["rev-parse", "HEAD"], teammateNetwork)
        _ = try git(["fetch", "-q"], network)
        _ = try git(["config", "--file", ".gitmodules", "submodule.libs/network.branch", "release/2"], root)
        _ = try git(["-C", "libs/network", "-c", "advice.detachedHead=false", "checkout", "-q", "--detach", release], root)
        _ = try git(["add", ".gitmodules", "libs/network"], root)
        _ = try git(["commit", "-q", "-m", "Use network release/2"], root)
        _ = try git(["-C", "libs/network", "-c", "advice.detachedHead=false", "checkout", "-q", "--detach", "HEAD@{1}"], root)

        let draft = await SubmoduleSyncPlanner.draft(try await snapshot(root), runner: runner, action: sink.context(),
                                                     rootName: "android-app")

        #expect(draft.plan.steps.map(\.arguments) == [
            ["switch", "-c", "release/2", release],
            ["branch", "--set-upstream-to=origin/release/2", "release/2"],
        ])
        #expect(try await run(draft.plan).succeeded)
        #expect(try git(["branch", "--show-current"], network) == "release/2")
        #expect(try git(["rev-parse", "HEAD"], network) == release)
        #expect(try git(["rev-parse", "--abbrev-ref", "@{upstream}"], network) == "origin/release/2")
        // The local edit came along.
        #expect(try git(["status", "--porcelain"], network) == "M src/RetryInterceptor.kt")

        // Detached again at the same commit: Sync only puts it back on the branch.
        _ = try git(["-c", "advice.detachedHead=false", "switch", "-q", "--detach", "HEAD"], network)
        let again = await SubmoduleSyncPlanner.draft(try await snapshot(root), runner: runner, action: sink.context(),
                                                     rootName: "android-app", only: "libs/network")
        #expect(again.plan.steps.map(\.arguments) == [["switch", "release/2"]])
    }

    @Test func syncAddsTheAfterUpdateCommandOnlyWhenSomethingMoves() async throws {
        let fixtures = try await FreshFixtures.make()
        let root = fixtures.androidApp
        let tool = ToolCommand(program: "echo", arguments: ["pub", "get"])
        let nothing = await SubmoduleSyncPlanner.draft(try await snapshot(root), runner: runner, action: sink.context(),
                                                       rootName: "android-app", afterUpdate: tool)
        #expect(nothing.plan.steps.isEmpty)
        #expect(nothing.checks.contains { $0.kind == .nothingToDo })

        let designSystem = root.appending(path: "libs/design-system")
        _ = try git(["-c", "advice.detachedHead=false", "switch", "-q", "--detach", "HEAD~1"], designSystem)
        let moving = await SubmoduleSyncPlanner.draft(try await snapshot(root), runner: runner, action: sink.context(),
                                                      rootName: "android-app", afterUpdate: tool)
        #expect(moving.plan.steps.last?.tool == tool)
        #expect(moving.plan.steps.last?.commandLine == "echo pub get")
    }

    // MARK: Update

    @Test func updateFastForwardsToTheRemoteBranchAndStagesTheNewCommitInTheParent() async throws {
        let fixtures = try await FreshFixtures.make()
        let root = fixtures.androidApp
        let teammate = try fixtures.teammateClone()
        let teammateDesign = teammate.appending(path: "libs/design-system")
        _ = try git(["switch", "-q", "main"], teammateDesign)
        try "colors\n".write(to: teammateDesign.appending(path: "Colors.kt"), atomically: true, encoding: .utf8)
        _ = try git(["add", "Colors.kt"], teammateDesign)
        _ = try git(["commit", "-q", "-m", "Add colors"], teammateDesign)
        _ = try git(["push", "-q", "origin", "main"], teammateDesign)
        let newest = try git(["rev-parse", "HEAD"], teammateDesign)
        let graph = try await snapshot(root).graph
        _ = await Fetcher.fetchAll(graph.submodules.map(\.path), root: root, runner: runner, action: sink.context())

        let draft = await SubmoduleUpdatePlanner.draft(try await snapshot(root), runner: runner, action: sink.context(),
                                                       rootName: "android-app")

        #expect(draft.plan.stages.map(\.repository) == ["libs/design-system", ""])
        #expect(draft.plan.steps.map(\.arguments) == [
            ["merge", "--ff-only", "origin/main"],
            ["--literal-pathspecs", "add", "--", "libs/design-system"],
        ])
        #expect(draft.plan.stages[0].summary == "main: 1 new commit")
        // network is detached and .gitmodules names no branch for it.
        #expect(draft.checks.contains { $0.kind == .detachedHead(repository: "libs/network") })
        #expect(try await run(draft.plan).succeeded)
        #expect(try git(["rev-parse", "HEAD"], root.appending(path: "libs/design-system")) == newest)
        #expect(try git(["ls-files", "-s", "libs/design-system"], root).contains(newest))
        #expect(try git(["diff", "--cached", "--name-only"], root) == "libs/design-system")
    }

    @Test func updateLeavesASubmoduleOnAnotherBranchAlone() async throws {
        let fixtures = try await FreshFixtures.make()
        let root = fixtures.androidApp
        _ = try git(["config", "--file", ".gitmodules", "submodule.libs/core.branch", "main"], root)
        let draft = await SubmoduleUpdatePlanner.draft(try await snapshot(root), runner: runner, action: sink.context(),
                                                       rootName: "android-app", only: "libs/core")
        #expect(draft.plan.steps.isEmpty)
        let check = try #require(draft.checks.first { $0.kind == .cannotFastForward(repository: "libs/core") })
        #expect(check.title == "libs/core is on feature/login, not main")
    }

    // MARK: Set up

    @Test func setUpInitializesSubmodulesThatWereNeverCheckedOut() async throws {
        let fixtures = try await FreshFixtures.make()
        let root = fixtures.root.appending(path: "work/android-app-uninit")
        let graph = try await snapshot(root).graph
        let plan = SubmoduleSetupPlanner.plan(graph, rootName: "android-app")
        #expect(plan.steps.map(\.arguments) == [
            ["submodule", "update", "--init", "--recursive", "--", "libs/core", "libs/network", "libs/design-system"],
        ])
        #expect(try await run(plan).succeeded)
        let after = try await snapshot(root).graph
        #expect(after.submodules.allSatisfy { $0.isInitialized })
        #expect(after["libs/design-system/icons"]?.isInitialized == true)
    }

    // MARK: Tool steps

    @Test func runsAToolStepFromTheLoginPathAndRecordsIt() async throws {
        let folder = try TemporaryDirectory("gitfuse-tool")
        let plan = Plan(title: "Tool", projectRoot: folder.url, steps: [
            PlanStep(repository: "", tool: ToolCommand(commandLine: "echo 'pub get'")!, explanation: "Say it"),
        ])
        let summary = try await run(plan, title: "Tool")
        #expect(summary.succeeded)
        let record = try #require(await sink.records.last { $0.action.title == "Tool" })
        #expect(record.commandLine == "echo 'pub get'")
        #expect(record.stdout.text == "pub get\n")
        #expect(record.commandClass == nil)

        let missing = Plan(title: "Missing", projectRoot: folder.url, steps: [
            PlanStep(repository: "", tool: ToolCommand(program: "no-such-tool-gitfuse", arguments: ["pub", "get"]), explanation: "Fails"),
        ])
        let failed = try await run(missing, title: "Missing")
        #expect(!failed.succeeded)
        let refused = try #require(await sink.records.last { $0.action.title == "Missing" })
        if case .failedToLaunch(let message) = refused.status {
            #expect(message.contains("wasn't found on your login shell's PATH"))
        } else {
            Issue.record("expected failedToLaunch, got \(refused.status)")
        }
    }

    @Test func flutterProjectsRunPubGetByDefault() throws {
        let folder = try TemporaryDirectory("gitfuse-flutter")
        #expect(ProjectSettings().afterUpdateTool(projectRoot: folder.url) == nil)
        try "name: app\n".write(to: folder.url.appending(path: "pubspec.yaml"), atomically: true, encoding: .utf8)
        #expect(ProjectSettings().afterUpdateTool(projectRoot: folder.url) == ToolCommand(program: "flutter", arguments: ["pub", "get"]))
        #expect(ProjectSettings(afterUpdateCommand: "").afterUpdateTool(projectRoot: folder.url) == nil)
        #expect(ProjectSettings(afterUpdateCommand: "fvm flutter pub get").afterUpdateTool(projectRoot: folder.url)
            == ToolCommand(program: "fvm", arguments: ["flutter", "pub", "get"]))
    }

    // MARK: Scope

    @Test func pullingOnlyTheParentLeavesSubmodulesWhereTheyAre() async throws {
        let fixtures = try await FreshFixtures.make()
        let root = fixtures.androidApp
        let teammate = try fixtures.teammateClone()
        let network = teammate.appending(path: "libs/network")
        _ = try git(["switch", "-q", "main"], network)
        try "class Timeout\n".write(to: network.appending(path: "src/Timeout.kt"), atomically: true, encoding: .utf8)
        _ = try git(["add", "-A"], network)
        _ = try git(["commit", "-q", "-m", "Add timeout"], network)
        _ = try git(["push", "-q", "origin", "main"], network)
        _ = try git(["add", "libs/network"], teammate)
        _ = try git(["commit", "-q", "-m", "Bump network"], teammate)
        _ = try git(["push", "-q", "origin", "feature/login"], teammate)
        let graph = try await snapshot(root).graph
        _ = await Fetcher.fetchAll(graph.initialized.map(\.path), root: root, runner: runner, action: sink.context())

        let parentOnly = await PullPlanner.draft(try await snapshot(root), runner: runner, action: sink.context(),
                                                 rootName: "android-app", only: "")
        #expect(parentOnly.plan.title == "Pull android-app")
        #expect(parentOnly.plan.steps.map(\.arguments) == [["merge", "--ff-only", "@{upstream}"]])

        let everything = await PullPlanner.draft(try await snapshot(root), runner: runner, action: sink.context(),
                                                 rootName: "android-app")
        #expect(everything.plan.steps.count == 2)
    }
}
