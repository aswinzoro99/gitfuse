import Foundation
import Testing
@testable import GitFuseCore

@Suite struct BranchTests {
    let runner = GitRunner(installation: testInstallation(extraEnvironment: [
        "GIT_AUTHOR_NAME": "Test", "GIT_AUTHOR_EMAIL": "test@gitfuse.invalid",
        "GIT_COMMITTER_NAME": "Test", "GIT_COMMITTER_EMAIL": "test@gitfuse.invalid",
    ]))
    let sink = RecordingSink()

    private func run(_ plan: Plan, confirm: Bool = false) async throws -> PlanRunSummary {
        await PlanRunner(plan: try plan.approve(confirmingDestructiveSteps: confirm), runner: runner, action: sink.context("Run")).run()
    }

    /// main: a; feature: a → f (edits shared.txt line 1); other: a → o (edits shared.txt line 1 differently).
    private func makeRepo() throws -> TemporaryDirectory {
        let folder = try TemporaryDirectory()
        let url = folder.url
        _ = try rawGit(["init", "-q", "-b", "main"], in: url)
        try "one\ntwo\n".write(to: url.appending(path: "shared.txt"), atomically: true, encoding: .utf8)
        _ = try teammateGit(["add", "-A"], in: url)
        _ = try teammateGit(["commit", "-qm", "a"], in: url)
        _ = try teammateGit(["switch", "-qc", "feature"], in: url)
        try "ONE\ntwo\n".write(to: url.appending(path: "shared.txt"), atomically: true, encoding: .utf8)
        _ = try teammateGit(["commit", "-qam", "f"], in: url)
        _ = try teammateGit(["switch", "-qc", "other", "main"], in: url)
        try "uno\ntwo\n".write(to: url.appending(path: "shared.txt"), atomically: true, encoding: .utf8)
        _ = try teammateGit(["commit", "-qam", "o"], in: url)
        try "new\n".write(to: url.appending(path: "extra.txt"), atomically: true, encoding: .utf8)
        _ = try teammateGit(["add", "extra.txt"], in: url)
        _ = try teammateGit(["commit", "-qm", "Add extra"], in: url)
        _ = try teammateGit(["switch", "-q", "main"], in: url)
        return folder
    }

    @Test func loadsBranchesWithUpstreamCounts() async throws {
        let root = try await Fixtures.androidApp
        let branches = await BranchLoader.load(repository: "libs/core", root: root, runner: runner, action: sink.context())

        let local = try #require(branches.first { $0.kind == .local && $0.name == "feature/login" })
        #expect(local.isHead && local.upstream == "origin/feature/login" && local.ahead == 1 && local.behind == 0)
        #expect(local.subject == "Add token refresh")
        let remote = try #require(branches.first { $0.kind == .remote && $0.name == "origin/main" })
        #expect(remote.remoteName == "origin" && remote.nameOnRemote == "main")
        #expect(!branches.contains { $0.name.hasSuffix("/HEAD") })
        #expect(await sink.records.allSatisfy { $0.commandClass == .readOnly })
    }

    @Test func predictsFastForwardsCleanMergesAndConflicts() async throws {
        let repo = try makeRepo()
        func predict(_ action: BranchAction) async -> ActionPrediction {
            await BranchPlanner.predict(action, repository: "", root: repo.url, runner: runner, context: sink.context())
        }
        #expect(await predict(.merge(source: "feature")) == .fastForward)         // main is behind feature
        #expect(await predict(.fastForward(to: "feature")) == .fastForward)
        #expect(await predict(.switchAndMerge(source: "other", target: "feature")) == .conflicts(files: 1))
        #expect(await predict(.switchAndMerge(source: "main", target: "feature")) == .upToDate)
        #expect(await predict(.update(branch: "main", from: "other", isCurrent: true)) == .fastForward)
        let extra = try rawGit(["rev-parse", "other"], in: repo.url)
        #expect(await predict(.cherryPick(commit: extra, subject: "Add extra")) == .clean)
        #expect(await sink.records.allSatisfy { $0.commandClass == .readOnly })
    }

    @Test func runsBranchPlans() async throws {
        let repo = try makeRepo()
        let plan = { (action: BranchAction) in BranchPlanner.plan(action, repository: "", root: repo.url, repositoryName: "repo") }

        #expect(try await run(plan(.create(name: "topic", startPoint: nil, switchToIt: true, alsoIn: []))).succeeded)
        #expect(try rawGit(["symbolic-ref", "--short", "HEAD"], in: repo.url) == "topic")

        let extra = try rawGit(["rev-parse", "other"], in: repo.url)
        #expect(try await run(plan(.cherryPick(commit: extra, subject: "Add extra"))).succeeded)
        #expect(try rawGit(["log", "-1", "--format=%s"], in: repo.url) == "Add extra")

        #expect(try await run(plan(.switchTo(branch: "main"))).succeeded)
        // Updating a branch that's behind, without switching to it, is a fast-forward…
        _ = try rawGit(["branch", "stale", "main"], in: repo.url)
        #expect(try await run(plan(.update(branch: "stale", from: "feature", isCurrent: false))).succeeded)
        #expect(try rawGit(["rev-parse", "stale"], in: repo.url) == rawGit(["rev-parse", "feature"], in: repo.url))
        // …and git refuses to move one backwards (topic has a commit main doesn't).
        #expect(try await !run(plan(.update(branch: "topic", from: "main", isCurrent: false))).succeeded)
        #expect(try await run(plan(.merge(source: "feature"))).succeeded)
        #expect(try rawGit(["rev-parse", "main"], in: repo.url) == rawGit(["rev-parse", "feature"], in: repo.url))  // fast-forward

        // Deleting an unmerged branch: -d refuses, -D needs confirmation.
        let safeDelete = try await run(plan(.delete(branch: "other", force: false)))
        #expect(!safeDelete.succeeded)
        let force = plan(.delete(branch: "other", force: true))
        #expect(force.hasDestructiveSteps)
        #expect(throws: PlanApprovalError.self) { try force.approve() }
        #expect(try await run(force, confirm: true).succeeded)
        #expect(try rawGit(["branch", "--list", "other"], in: repo.url).isEmpty)
    }

    @Test(arguments: [
        (["fetch", ".", "origin/main:main"], CommandClass.historyOrRemote, false),
        (["branch", "-d", "x"], .historyOrRemote, false),
        (["branch", "-D", "x"], .historyOrRemote, true),
        (["merge-tree", "--write-tree", "--name-only", "-z", "HEAD", "x"], .readOnly, false),
        (["for-each-ref", "--sort=-committerdate", "--format=%(refname)", "refs/heads"], .readOnly, false),
        (["switch", "-c", "x", "--track", "origin/x"], .historyOrRemote, false),
        (["cherry-pick", "abc"], .historyOrRemote, false),
    ] as [([String], CommandClass, Bool)])
    func branchCommandsAreClassified(arguments: [String], expected: CommandClass, destructive: Bool) {
        let classification = CommandClassifier.classify(arguments)
        #expect(classification.commandClass == expected)
        #expect(classification.isDestructive == destructive)
    }
}
