import Foundation
import Testing
@testable import GitFuseCore

/// Cascade commits on throwaway copies of the fixtures (they write).
@Suite struct CommitTests {
    /// Commit identity comes from the environment, so the fixture copies need no config changes.
    let runner = GitRunner(installation: testInstallation(extraEnvironment: [
        "GIT_AUTHOR_NAME": "Test", "GIT_AUTHOR_EMAIL": "test@gitfuse.invalid",
        "GIT_COMMITTER_NAME": "Test", "GIT_COMMITTER_EMAIL": "test@gitfuse.invalid",
    ]))
    let sink = RecordingSink()

    private func copy(_ fixture: URL) throws -> (TemporaryDirectory, URL) {
        let folder = try TemporaryDirectory()
        let destination = folder.url.appending(path: fixture.lastPathComponent)
        try FileManager.default.copyItem(at: fixture, to: destination)
        return (folder, destination)
    }

    /// Stages the login feature's files as the owner would with the checkboxes.
    private func stageLoginFeature(_ root: URL) throws {
        _ = try rawGit(["add", "app/src/main/java/LoginScreen.kt"], in: root)
        _ = try rawGit(["-C", "libs/core", "add", "-A"], in: root)
        _ = try rawGit(["-C", "libs/network", "add", "-A"], in: root)
        _ = try rawGit(["-C", "libs/design-system/icons", "add", "-A"], in: root)
    }

    private func snapshot(_ root: URL) async throws -> ProjectStatusSnapshot {
        let assessment = try await RepoOpener(runner: runner).assess(root, action: sink.context()).get()
        let engine = ProjectStatusEngine(runner: runner, graph: assessment.graph, recorder: sink)
        await engine.refresh(.everything)
        await engine.waitUntilIdle()
        return await engine.current
    }

    private func draft(_ root: URL, _ request: CommitRequest) async throws -> CommitDraft {
        let snapshot = try await snapshot(root)
        let included = CommitPlanner.includedRepositories(snapshot, request: request)
        let facts = await CommitProbe.facts(for: included, snapshot: snapshot, runner: runner, action: sink.context())
        return CommitPlanner.draft(snapshot, facts: facts, request: request, rootName: root.lastPathComponent)
    }

    private func head(_ path: String, in root: URL) throws -> String {
        try rawGit(["-C", path, "rev-parse", "HEAD"], in: root)
    }

    private func recorded(_ path: String, in parent: String, root: URL) throws -> String {
        let line = try rawGit(["-C", parent, "ls-tree", "HEAD", "--", path], in: root)
        return String(line.split(separator: "\t")[0].split(separator: " ")[2])
    }

    @Test func plansDeepestFirstWithPointerOnlyParents() async throws {
        let (folder, root) = try copy(try await Fixtures.androidApp)
        defer { _ = folder }
        try stageLoginFeature(root)

        let blocked = try await draft(root, CommitRequest(message: "Login: token refresh + retry on 401"))
        #expect(blocked.stages.map(\.repository) == ["libs/design-system/icons", "libs/core", "libs/network", "libs/design-system", ""])
        #expect(blocked.isBlocked)
        let detached = try #require(blocked.items.first { if case .detachedHead = $0.kind { true } else { false } })
        #expect(detached.level == .blocked)
        #expect(detached.kind == .detachedHead(repository: "libs/network", branchesAtHead: ["main"]))

        let ready = try await draft(root, CommitRequest(message: "Login: token refresh + retry on 401",
                                                         detachedFixes: ["libs/network": .createBranch("feature/login")]))
        #expect(!ready.isBlocked)
        let designSystem = try #require(ready.stages.first { $0.repository == "libs/design-system" })
        #expect(designSystem.isPointerOnly && designSystem.message == "Bump icons")
        #expect(designSystem.planStage.steps.map(\.arguments) == [
            ["--literal-pathspecs", "add", "--", "icons"], ["commit", "-m", "Bump icons"],
        ])
        let network = try #require(ready.stages.first { $0.repository == "libs/network" })
        #expect(network.planStage.steps.first?.arguments == ["switch", "-c", "feature/login"])
        let parent = try #require(ready.stages.last)
        #expect(parent.planStage.steps.map(\.arguments) == [
            ["--literal-pathspecs", "add", "--", "libs/core", "libs/network", "libs/design-system"],
            ["commit", "-m", "Login: token refresh + retry on 401"],
        ])
        #expect(parent.stagedFiles == 1 && !parent.isPointerOnly)
        #expect(ready.items.contains { $0.kind == .allForward && $0.level == .passed })
        #expect(ready.commandCount == 8)  // files are already staged; only pointers are added
        #expect(ready.plan.script().contains("git -C libs/network switch -c feature/login"))
    }

    @Test func commitsAcrossFiveReposAndRecordsEveryPointer() async throws {
        let (folder, root) = try copy(try await Fixtures.androidApp)
        defer { _ = folder }
        try stageLoginFeature(root)
        let before = try ["libs/core", "libs/network", "libs/design-system", "libs/design-system/icons", "."].map { try head($0, in: root) }

        let draft = try await draft(root, CommitRequest(message: "Login: token refresh + retry on 401",
                                                         messages: ["libs/core": "Fix null session in token refresh"],
                                                         detachedFixes: ["libs/network": .createBranch("feature/login")]))
        let planRunner = PlanRunner(plan: try draft.plan.approve(), runner: runner, action: sink.context("Commit"))
        let summary = await planRunner.run()

        #expect(summary.succeeded)
        let after = try ["libs/core", "libs/network", "libs/design-system", "libs/design-system/icons", "."].map { try head($0, in: root) }
        #expect(zip(before, after).allSatisfy { $0 != $1 })
        // Each parent records exactly the submodule's new commit.
        #expect(try recorded("icons", in: "libs/design-system", root: root) == head("libs/design-system/icons", in: root))
        for submodule in ["libs/core", "libs/network", "libs/design-system"] {
            #expect(try recorded(submodule, in: ".", root: root) == head(submodule, in: root))
        }
        #expect(try rawGit(["-C", "libs/network", "symbolic-ref", "--short", "HEAD"], in: root) == "feature/login")
        #expect(try rawGit(["-C", "libs/core", "log", "-1", "--format=%s"], in: root) == "Fix null session in token refresh")
        #expect(try rawGit(["-C", "libs/design-system", "log", "-1", "--format=%s"], in: root) == "Bump icons")
        #expect(try rawGit(["log", "-1", "--format=%s"], in: root) == "Login: token refresh + retry on 401")
        // Only what was staged was committed; the parent is clean apart from nothing.
        #expect(try rawGit(["status", "--porcelain"], in: root).isEmpty)
        let commands = await sink.records.filter { $0.action.title == "Commit" }
        #expect(commands.count == 8 && commands.allSatisfy { !$0.isFailure })
    }

    @Test func aFailingHookStopsThePlanAndRetryFinishesIt() async throws {
        let (folder, root) = try copy(try await Fixtures.androidApp)
        defer { _ = folder }
        try stageLoginFeature(root)
        let hook = root.appending(path: ".git/modules/libs/core/hooks/pre-commit")
        try FileManager.default.createDirectory(at: hook.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\necho 'ktlint found 2 issues' >&2\nexit 1\n".write(to: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        let coreBefore = try head("libs/core", in: root)
        let parentBefore = try head(".", in: root)

        let draft = try await draft(root, CommitRequest(message: "Login",
                                                         detachedFixes: ["libs/network": .createBranch("feature/login")]))
        #expect(draft.items.contains { $0.kind == .hooks(repository: "libs/core") })
        let planRunner = PlanRunner(plan: try draft.plan.approve(), runner: runner, action: sink.context("Commit"))
        let summary = await planRunner.run()

        let steps = draft.plan.steps
        let failed = try #require(summary.failedStep)
        let failedIndex = try #require(steps.firstIndex { $0.id == failed })
        #expect(steps[failedIndex].repository == "libs/core" && steps[failedIndex].arguments.first == "commit")
        guard case .failed(let error, let exitCode)? = summary.states[failed] else { Issue.record("not failed"); return }
        #expect(exitCode == 1 && error.message.contains("ktlint found 2 issues"))
        #expect(steps[(failedIndex + 1)...].allSatisfy { summary.states[$0.id] == .notRun })
        #expect(try head("libs/core", in: root) == coreBefore)        // nothing committed there
        #expect(try head(".", in: root) == parentBefore)              // the parent didn't run
        #expect(try rawGit(["-C", "libs/design-system/icons", "log", "-1", "--format=%s"], in: root) == "Login")  // kept
        #expect(await planRunner.retryIndex == failedIndex)

        try FileManager.default.removeItem(at: hook)
        let retried = await planRunner.run(from: failedIndex)
        #expect(retried.succeeded)
        #expect(try recorded("libs/core", in: ".", root: root) == head("libs/core", in: root))
    }

    @Test func blocksAPointerThatWouldMoveBackwards() async throws {
        let (folder, root) = try copy(try await Fixtures.pointerLab)
        defer { _ = folder }
        try "new\n".write(to: root.appending(path: "libs/behind/extra.txt"), atomically: true, encoding: .utf8)
        _ = try rawGit(["-C", "libs/behind", "add", "extra.txt"], in: root)

        let draft = try await draft(root, CommitRequest(message: "Add extra"))

        #expect(draft.stages.map(\.repository) == ["libs/behind", ""])
        #expect(draft.isBlocked)
        let item = try #require(draft.items.first { $0.kind == .pointerWouldGoBack(submodule: "libs/behind") })
        #expect(item.level == .blocked)
        #expect(!draft.items.contains { $0.kind == .allForward })
    }

    @Test func leavingReposOutAndRecordingExistingCommits() async throws {
        let (folder, root) = try copy(try await Fixtures.androidApp)
        defer { _ = folder }
        _ = try rawGit(["add", "app/src/main/java/LoginScreen.kt"], in: root)

        // Only the parent: libs/core's existing commit isn't recorded, and its edits aren't included.
        let parentOnly = try await draft(root, CommitRequest(message: "Screen"))
        #expect(parentOnly.stages.map(\.repository) == [""])
        #expect(parentOnly.items.contains { $0.kind == .unrecordedCommits(submodule: "libs/core") && $0.level == .attention })
        #expect(parentOnly.items.contains { $0.kind == .changesLeftOut(repository: "libs/core") })

        let recordToo = try await draft(root, CommitRequest(message: "Screen", extraPointers: ["libs/core"]))
        #expect(recordToo.stages.first?.planStage.steps.first?.arguments == ["--literal-pathspecs", "add", "--", "libs/core"])
        #expect(!recordToo.items.contains { $0.kind == .unrecordedCommits(submodule: "libs/core") })

        // Leaving the parent out of a submodule commit.
        _ = try rawGit(["-C", "libs/core", "add", "-A"], in: root)
        let noParent = try await draft(root, CommitRequest(message: "Core", excluded: [""]))
        #expect(noParent.stages.map(\.repository) == ["libs/core"])
        #expect(noParent.items.contains { $0.kind == .parentLeftOut(repository: "libs/core", parent: "") })
        #expect(noParent.candidates.contains(""))
    }

    @Test func probesHooksOperationsAndBranches() async throws {
        let (folder, root) = try copy(try await Fixtures.androidApp)
        defer { _ = folder }
        _ = try rawGit(["-C", "libs/core", "add", "-A"], in: root)
        try "x".write(to: root.appending(path: ".git/modules/libs/core/MERGE_HEAD"), atomically: true, encoding: .utf8)

        let draft = try await draft(root, CommitRequest(message: "Core"))

        #expect(draft.items.contains { $0.kind == .operationInProgress(repository: "libs/core") && $0.level == .blocked })
        #expect(draft.isBlocked)
        #expect(await sink.records.allSatisfy { $0.commandClass == .readOnly })
    }

    @Test func explainsCommandParts() {
        let explanations = CommandExplanation.explanations(for: ["-C", "libs/network", "switch", "-c", "feature/login"])
        #expect(explanations[0]?.contains("libs/network") == true)
        #expect(explanations[2]?.contains("Create a branch") == true)
        #expect(explanations[3] == "Create the branch first.")
        #expect(CommandExplanation.explanations(for: ["commit", "-m", "x"])[1] == "The commit message follows.")
    }
}
