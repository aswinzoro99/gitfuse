import Foundation
import Testing
@testable import GitFuseCore

/// Fetch, pull and push against private fixture remotes.
@Suite struct SyncTests {
    let runner = GitRunner(installation: testInstallation(extraEnvironment: [
        "GIT_AUTHOR_NAME": "Test", "GIT_AUTHOR_EMAIL": "test@gitfuse.invalid",
        "GIT_COMMITTER_NAME": "Test", "GIT_COMMITTER_EMAIL": "test@gitfuse.invalid",
        // Local-path submodules and remotes, as in the fixture repos' own config.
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

    /// Commits the fixture login feature the way the commit flow does.
    private func commitLoginFeature(_ root: URL) async throws {
        _ = try rawGit(["add", "app/src/main/java/LoginScreen.kt"], in: root)
        for repository in ["libs/core", "libs/network", "libs/design-system/icons"] {
            _ = try rawGit(["-C", repository, "add", "-A"], in: root)
        }
        let draft = CommitPlanner.draft(try await snapshot(root), facts: [:], request: CommitRequest(
            message: "Login", detachedFixes: ["libs/network": .createBranch("feature/login")]), rootName: "android-app")
        #expect(try await run(draft.plan).succeeded)
    }

    private func remoteHead(_ remote: String, _ branch: String, fixtures: FreshFixtures) throws -> String {
        try rawGit(["rev-parse", branch], in: fixtures.remotes.appending(path: remote))
    }

    @Test func fetchesEveryRepositoryWithARemote() async throws {
        let fixtures = try await FreshFixtures.make()
        let graph = try await snapshot(fixtures.androidApp).graph

        let failures = await Fetcher.fetchAll(graph.initialized.map(\.path), root: graph.root, runner: runner,
                                              action: sink.context("Fetch all"))

        #expect(failures.isEmpty)
        let fetches = await sink.records.filter { $0.action.title == "Fetch all" && $0.arguments.contains("fetch") }
        #expect(fetches.count == 5 && fetches.allSatisfy { $0.commandClass == .network && !$0.isFailure })
    }

    @Test func pushesChildrenFirstAndTheParentLast() async throws {
        let fixtures = try await FreshFixtures.make()
        let root = fixtures.androidApp
        try await commitLoginFeature(root)

        let draft = await PushPlanner.draft(try await snapshot(root), runner: runner, action: sink.context(), rootName: "android-app")

        #expect(!draft.isBlocked)
        #expect(draft.plan.stages.map(\.repository) == ["libs/design-system/icons", "libs/core", "libs/network", "libs/design-system", ""])
        #expect(draft.plan.stages[2].steps[0].arguments == ["push", "-u", "origin", "feature/login"])
        #expect(draft.plan.stages[3].steps[0].arguments == ["push", "--recurse-submodules=check", "origin", "main"])
        #expect(draft.plan.stages[4].steps[0].arguments == ["push", "--recurse-submodules=check", "origin", "feature/login"])
        #expect(draft.outgoing.first { $0.repository == "libs/network" }?.isNewBranch == true)
        #expect(draft.outgoing.first { $0.repository == "libs/core" }?.commits == 2)
        #expect(draft.checks.contains { $0.kind == .submodulesFirst })
        #expect(draft.checks.contains { $0.kind == .noSecrets })

        #expect(try await run(draft.plan, title: "Push").succeeded)
        #expect(try remoteHead("core.git", "feature/login", fixtures: fixtures) == rawGit(["-C", "libs/core", "rev-parse", "HEAD"], in: root))
        #expect(try remoteHead("network.git", "feature/login", fixtures: fixtures) == rawGit(["-C", "libs/network", "rev-parse", "HEAD"], in: root))
        #expect(try remoteHead("android-app.git", "feature/login", fixtures: fixtures) == rawGit(["rev-parse", "HEAD"], in: root))
        let pushes = await sink.records.filter { $0.action.title == "Push" }
        #expect(pushes.map(\.repository) == ["libs/design-system/icons", "libs/core", "libs/network", "libs/design-system", "android-app"])
    }

    @Test func reviewsWhatAPushSends() async throws {
        let fixtures = try await FreshFixtures.make()
        let root = fixtures.androidApp
        try await commitLoginFeature(root)
        let draft = await PushPlanner.draft(try await snapshot(root), runner: runner, action: sink.context(), rootName: "android-app")
        let reviewSink = RecordingSink()

        let review = await PushReview.load(draft.outgoing, root: root, runner: runner, action: reviewSink.context("Review"))

        #expect(review.map(\.id) == draft.outgoing.map(\.repository))
        let core = try #require(review.first { $0.id == "libs/core" })
        #expect(core.outgoing.base == "@{upstream}")
        #expect(core.commits.map(\.subject) == ["Login", "Add token refresh"])
        #expect(Set(core.files.compactMap(\.newPath)) == ["src/auth/Session.kt", "src/auth/TokenRefresher.kt"])
        // A branch new to the remote: its commits since it left the remote's history.
        let network = try #require(review.first { $0.id == "libs/network" })
        #expect(network.outgoing.isNewBranch && network.commits.map(\.subject) == ["Login"])
        #expect(network.files.compactMap(\.newPath) == ["src/RetryInterceptor.kt"])
        // The parent: its own file and the submodule commits it now records.
        let parent = try #require(review.first { $0.id == "" })
        #expect(parent.files.contains { $0.newPath == "app/src/main/java/LoginScreen.kt" })
        #expect(parent.files.contains { $0.isGitlink && $0.newPath == "libs/core" })
        #expect(await reviewSink.records.allSatisfy { $0.commandClass == .readOnly && !$0.isFailure })
    }

    @Test func blocksSecretsUntilMarkedAndWarnsAboutLargeFilesAndLeftovers() async throws {
        let fixtures = try await FreshFixtures.make()
        let core = fixtures.androidApp.appending(path: "libs/core")
        try "object Keys {\n    const val MAPS = \"AIzaSyA1234567890abcdefghijklmnopqrstuv\"\n}\n"
            .write(to: core.appending(path: "Keys.kt"), atomically: true, encoding: .utf8)
        try Data(count: 6 * 1024 * 1024).write(to: core.appending(path: "big.bin"))
        try "fun debug(items: List<String>) {\n    println(\"items: $items\")\n}\n"
            .write(to: core.appending(path: "Debug.kt"), atomically: true, encoding: .utf8)
        try "<<<<<<< HEAD\nours\n=======\ntheirs\n>>>>>>> feature\n".write(to: core.appending(path: "notes.txt"), atomically: true, encoding: .utf8)
        _ = try rawGit(["add", "Keys.kt", "big.bin", "Debug.kt", "notes.txt"], in: core)
        _ = try teammateGit(["commit", "-q", "-m", "Keys"], in: core)

        let draft = await PushPlanner.draft(try await snapshot(fixtures.androidApp), runner: runner, action: sink.context(),
                                            rootName: "android-app")

        let secret = try #require(draft.checks.first { if case .secret = $0.kind { true } else { false } })
        #expect(secret.level == .blocked && secret.detail.contains("Keys.kt line 2") && secret.detail.contains("Google API key"))
        #expect(secret.excerpt?.contains("AIzaSy") == true && secret.excerpt?.contains("•") == true)
        #expect(secret.excerpt?.contains("1234567890abcdef") == false)
        let large = try #require(draft.checks.first { $0.kind == .largeFile(repository: "libs/core", path: "big.bin") })
        #expect(large.level == .warning)
        #expect(draft.isBlocked)
        // Left-in debugging and conflict markers: warnings, never blocks.
        let prints = try #require(draft.checks.first { $0.kind == .debugLeftovers(repository: "libs/core") })
        #expect(prints.level == .warning && prints.title == "A debug print in libs/core" && prints.detail.contains("Debug.kt line 2"))
        let markers = try #require(draft.checks.first { $0.kind == .conflictMarkers(repository: "libs/core") })
        #expect(markers.level == .warning && markers.detail.contains("notes.txt line 1"))
        #expect(!draft.checks.contains { $0.kind == .noLeftovers })

        let marked = await PushPlanner.draft(try await snapshot(fixtures.androidApp), runner: runner, action: sink.context(),
                                             rootName: "android-app", notSecrets: [secret.kind])
        #expect(!marked.isBlocked)
        #expect(marked.hasWarnings)
    }

    @Test func explainsARejectedPushAndFixesItByRebasing() async throws {
        let fixtures = try await FreshFixtures.make()
        let root = fixtures.androidApp
        // A teammate pushes to the parent's feature/login first.
        let teammate = try fixtures.teammateClone()
        try "strings\n".write(to: teammate.appending(path: "strings.txt"), atomically: true, encoding: .utf8)
        _ = try teammateGit(["add", "strings.txt"], in: teammate)
        _ = try teammateGit(["commit", "-q", "-m", "Update login strings"], in: teammate)
        _ = try teammateGit(["push", "-q", "origin", "feature/login"], in: teammate)
        // Locally: a parent-only commit, pushed without fetching.
        _ = try rawGit(["add", "app/src/main/java/LoginScreen.kt"], in: root)
        _ = try teammateGit(["commit", "-q", "-m", "Screen"], in: root)

        let draft = await PushPlanner.draft(try await snapshot(root), runner: runner, action: sink.context(), rootName: "android-app")
        // libs/core already had an unpushed commit, so it goes first; the parent is rejected.
        #expect(draft.plan.stages.map(\.repository) == ["libs/core", ""])
        let summary = try await run(draft.plan, title: "Push")
        let failed = try #require(summary.failedStep)
        let step = try #require(draft.plan.steps.first { $0.id == failed })

        let rejection = try #require(await PushRejection.analyze(repository: "", pushStep: step, root: root, runner: runner,
                                                                  action: sink.context("Analyze")))
        #expect(rejection.incoming.map(\.subject) == ["Update login strings"])
        #expect(rejection.predictsClean == true)
        let fix = try #require(rejection.fixPlans[.rebase])
        #expect(fix.steps.map(\.arguments) == [["rebase", "@{upstream}"], ["push", "--recurse-submodules=check", "origin", "feature/login"]])
        #expect(try await run(fix, title: "Fix").succeeded)
        #expect(try remoteHead("android-app.git", "feature/login", fixtures: fixtures) == rawGit(["rev-parse", "HEAD"], in: root))
        #expect(try rawGit(["log", "--format=%s", "-2"], in: root) == "Screen\nUpdate login strings")
    }

    @Test func pullMovesSubmodulesToWhatTheParentRecordsAndKeepsLocalChanges() async throws {
        let fixtures = try await FreshFixtures.make()
        let root = fixtures.androidApp
        // A teammate commits in network (another file than the one changed locally) and records it in the parent.
        let teammate = try fixtures.teammateClone()
        let network = teammate.appending(path: "libs/network")
        _ = try teammateGit(["switch", "-q", "main"], in: network)
        try "class Timeout\n".write(to: network.appending(path: "src/Timeout.kt"), atomically: true, encoding: .utf8)
        _ = try teammateGit(["add", "-A"], in: network)
        _ = try teammateGit(["commit", "-q", "-m", "Add timeout"], in: network)
        _ = try teammateGit(["push", "-q", "origin", "main"], in: network)
        _ = try teammateGit(["add", "libs/network"], in: teammate)
        _ = try teammateGit(["commit", "-q", "-m", "Bump network"], in: teammate)
        _ = try teammateGit(["push", "-q", "origin", "feature/login"], in: teammate)
        let newNetwork = try rawGit(["rev-parse", "HEAD"], in: network)

        let graph = try await snapshot(root).graph
        _ = await Fetcher.fetchAll(graph.initialized.map(\.path), root: root, runner: runner, action: sink.context())
        let draft = await PullPlanner.draft(try await snapshot(root), runner: runner, action: sink.context(), rootName: "android-app")

        #expect(draft.plan.steps.map(\.arguments) == [["merge", "--ff-only", "@{upstream}"], ["switch", "--detach", newNetwork]])
        // libs/core has a local commit the parent doesn't record: it's left alone and said so.
        #expect(draft.checks.contains { $0.kind == .localCommitsKept(repository: "libs/core") })
        #expect(try await run(draft.plan, title: "Pull").succeeded)
        #expect(try rawGit(["-C", "libs/network", "rev-parse", "HEAD"], in: root) == newNetwork)
        #expect(try rawGit(["-C", "libs/network", "status", "--porcelain"], in: root) == "M src/RetryInterceptor.kt")
        #expect(try rawGit(["log", "-1", "--format=%s"], in: root) == "Bump network")
    }

    @Test func pullStopsInsteadOfOverwritingLocalChanges() async throws {
        let fixtures = try await FreshFixtures.make()
        let root = fixtures.androidApp
        let teammate = try fixtures.teammateClone()
        let network = teammate.appending(path: "libs/network")
        _ = try teammateGit(["switch", "-q", "main"], in: network)
        // The same file the local clone has edited.
        try "class RetryInterceptor\n".write(to: network.appending(path: "src/RetryInterceptor.kt"), atomically: true, encoding: .utf8)
        _ = try teammateGit(["commit", "-qam", "Simplify retry"], in: network)
        _ = try teammateGit(["push", "-q", "origin", "main"], in: network)
        _ = try teammateGit(["commit", "-qam", "Bump network"], in: teammate)
        _ = try teammateGit(["push", "-q", "origin", "feature/login"], in: teammate)
        let localEdit = try String(contentsOf: root.appending(path: "libs/network/src/RetryInterceptor.kt"), encoding: .utf8)

        let graph = try await snapshot(root).graph
        _ = await Fetcher.fetchAll(graph.initialized.map(\.path), root: root, runner: runner, action: sink.context())
        let draft = await PullPlanner.draft(try await snapshot(root), runner: runner, action: sink.context(), rootName: "android-app")
        let summary = try await run(draft.plan, title: "Pull")

        #expect(!summary.succeeded)
        #expect(try String(contentsOf: root.appending(path: "libs/network/src/RetryInterceptor.kt"), encoding: .utf8) == localEdit)
    }
}
