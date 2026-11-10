import Foundation
import Testing
@testable import GitFuseCore

@Suite struct PointerMoveTests {
    @Test func summarizesInPlainWords() {
        #expect(PointerMove(submodule: "p", from: "a", to: "b", addedCount: 1).summary == "1 new commit")
        #expect(PointerMove(submodule: "p", from: "a", to: "b", addedCount: 3).summary == "3 new commits")
        #expect(PointerMove(submodule: "p", from: "a", to: "b", removedCount: 1).summary == "goes back 1 commit")
        #expect(PointerMove(submodule: "p", from: "a", to: "b", removedCount: 2).dropsCommits)
        #expect(PointerMove(submodule: "p", from: "a", to: "b", addedCount: 2, removedCount: 1).summary == "2 new, 1 removed")
        #expect(PointerMove(submodule: "p", from: nil, to: "b").summary == "new submodule")
        #expect(PointerMove(submodule: "p", from: "a", to: nil).summary == "removed")
        #expect(PointerMove(submodule: "p", from: "a", to: "b", problem: .commitMissing("a")).summary == "commit not fetched")
    }

    @Test func readsTheWorkingTreeMoveFromStatus() {
        var report = PointerReport(recorded: "a", checkedOut: "b", commitsAhead: 2)
        #expect(PointerMove(report: report, submodule: "libs/core").summary == "2 new commits")
        report = PointerReport(recorded: "a", checkedOut: "b", unknownReasons: [.recordedCommitMissing])
        #expect(PointerMove(report: report, submodule: "libs/core").problem == .commitMissing("a"))
    }

    @Test func listsTheCommitsEitherWay() async throws {
        let runner = GitRunner(installation: testInstallation())
        let sink = RecordingSink()
        let root = try await Fixtures.androidApp
        let recorded = try rawGit(["rev-parse", "HEAD:libs/core"], in: root).trimmingCharacters(in: .whitespacesAndNewlines)
        let checkout = try rawGit(["-C", "libs/core", "rev-parse", "HEAD"], in: root).trimmingCharacters(in: .whitespacesAndNewlines)

        // libs/core has one commit ("Add token refresh") the parent doesn't use yet.
        let forward = await PointerMoveLoader.load(submodule: "libs/core", from: recorded, to: checkout, root: root,
                                                   runner: runner, action: sink.context())
        #expect(forward.summary == "1 new commit")
        #expect(forward.added.map(\.subject) == ["Add token refresh"])
        #expect(forward.removed.isEmpty)

        // The other way round, the parent would no longer include it.
        let backward = await PointerMoveLoader.load(submodule: "libs/core", from: checkout, to: recorded, root: root,
                                                    runner: runner, action: sink.context())
        #expect(backward.summary == "goes back 1 commit")
        #expect(backward.removed.map(\.subject) == ["Add token refresh"])
        #expect(backward.added.isEmpty)

        let unknown = String(repeating: "1", count: 40)
        let missing = await PointerMoveLoader.load(submodule: "libs/core", from: recorded, to: unknown, root: root,
                                                   runner: runner, action: sink.context())
        #expect(missing.problem == .commitMissing(unknown))
        #expect(await sink.records.allSatisfy { $0.commandClass == .readOnly })
    }

    @Test func doesNotRunGitInAnUninitializedSubmodule() async throws {
        let runner = GitRunner(installation: testInstallation())
        let sink = RecordingSink()
        let root = try await Fixtures.androidAppUninit
        let recorded = try rawGit(["rev-parse", "HEAD:libs/core"], in: root).trimmingCharacters(in: .whitespacesAndNewlines)
        // `git -C libs/core` would run in the parent here, so nothing may run at all.
        let move = await PointerMoveLoader.load(submodule: "libs/core", from: recorded, to: String(repeating: "2", count: 40),
                                                root: root, runner: runner, action: sink.context())
        #expect(move.problem == .notInitialized)
        #expect(await sink.records.isEmpty)
    }
}
