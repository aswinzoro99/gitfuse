import Foundation
import Testing
@testable import GitFuseCore

@Suite struct HistoryTests {
    private func commit(_ hash: String, _ parents: [String]) -> HistoryCommit {
        HistoryCommit(hash: hash, parents: parents, author: "A", email: "a@a", date: .now, subject: hash, refs: [])
    }

    @Test func laysOutAStraightLine() {
        let rows = HistoryGraph.layout([commit("c", ["b"]), commit("b", ["a"]), commit("a", [])])
        #expect(rows.map(\.lane) == [0, 0, 0])
        #expect(rows.map(\.out) == [[0], [0], []])
        #expect(rows.allSatisfy { $0.through.isEmpty && $0.into.isEmpty })
    }

    @Test func laysOutABranchAndItsMerge() {
        // m merges f into d; f and d both come from a.
        let rows = HistoryGraph.layout([commit("m", ["d", "f"]), commit("d", ["a"]), commit("f", ["a"]), commit("a", [])])
        #expect(rows[0].lane == 0 && rows[0].out == [0, 1])
        #expect(rows[1].lane == 0 && rows[1].through == [1])
        #expect(rows[2].lane == 1 && rows[2].through == [0])
        #expect(rows[3].lane == 0 && rows[3].into == [1])  // the branch lane ends in the shared parent
        #expect(rows.map(\.width).max() == 2)
    }

    @Test func loadsHistoryWithRefsAndPointerBumps() async throws {
        let runner = GitRunner(installation: testInstallation())
        let sink = RecordingSink()
        let root = try await Fixtures.androidApp

        let commits = try await HistoryLoader.load(repository: "", root: root, runner: runner, allBranches: false,
                                                   action: sink.context()).get()
        #expect(commits.map(\.subject) == ["Start login feature: core on feature/login",
                                           "Add core, network and design-system submodules", "Initial app"])
        #expect(commits[0].refs.contains(HistoryRef(name: "feature/login", kind: .head)))
        #expect(commits[0].refs.contains(HistoryRef(name: "origin/feature/login", kind: .remote)))
        #expect(commits[1].refs.contains(HistoryRef(name: "origin/main", kind: .remote)))
        #expect(commits.last?.parents.isEmpty == true)

        let details = try await HistoryLoader.details(of: commits[0], repository: "", root: root, runner: runner,
                                                      action: sink.context()).get()
        #expect(details.files.isEmpty)  // only the pointer moved
        let bump = try #require(details.pointerBumps.first)
        #expect(bump.path == "libs/core")
        #expect(bump.added.map(\.subject) == ["Add login request model"])
        #expect(bump.removed.isEmpty)

        let initial = try await HistoryLoader.details(of: commits[2], repository: "", root: root, runner: runner,
                                                      action: sink.context()).get()
        #expect(initial.files.map(\.newPath) == ["app/src/main/java/LoginScreen.kt", "settings.gradle"])
        #expect(await sink.records.allSatisfy { $0.commandClass == .readOnly && !$0.isFailure })

        let all = try await HistoryLoader.load(repository: "libs/core", root: root, runner: runner, allBranches: true,
                                               action: sink.context()).get()
        #expect(all.first?.subject == "Add token refresh")
        #expect(all.contains { $0.refs.contains(HistoryRef(name: "origin/main", kind: .remote)) })
    }
}
