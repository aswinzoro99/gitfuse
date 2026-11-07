import Foundation
import Testing
@testable import GitFuseCore

@Suite struct PointerHealthTests {
    // MARK: - Deciding the state

    @Test func reportsTheMostSeriousFindingFirst() {
        let base = PointerReport(recorded: "a", checkedOut: "a", recordedOnRemote: true, movesBackwards: false)
        #expect(base.health == .inSync)

        var ahead = base
        ahead.commitsAhead = 2
        #expect(ahead.health == .submoduleAhead)
        #expect(ahead.needsRecording)

        var behind = base
        behind.commitsBehind = 1
        #expect(behind.health == .checkoutBehind)
        #expect(!behind.needsRecording)

        var diverged = ahead
        diverged.commitsBehind = 1
        #expect(diverged.health == .diverged)

        var unpushedAndAhead = ahead
        unpushedAndAhead.recordedOnRemote = false
        #expect(unpushedAndAhead.findings == [.pointerUnpushed, .submoduleAhead])
        #expect(unpushedAndAhead.needsRecording)

        var everything = unpushedAndAhead
        everything.movesBackwards = true
        everything.unknownReasons = [.upstreamCommitMissing]
        #expect(everything.findings == [.pointerBackwards, .pointerUnpushed, .submoduleAhead, .unknown])

        var unknown = base
        unknown.recordedOnRemote = nil
        unknown.unknownReasons = [.noRemoteTrackingRefs]
        #expect(unknown.health == .unknown)
        #expect(unknown.health.level == .unknown)
    }

    @Test func levelsMatchTheSemanticColors() {
        #expect(PointerHealth.inSync.level == .ok)
        #expect(PointerHealth.submoduleAhead.level == .attention)
        #expect(PointerHealth.checkoutBehind.level == .attention)
        #expect(PointerHealth.diverged.level == .attention)
        #expect(PointerHealth.pointerUnpushed.level == .blocked)
        #expect(PointerHealth.pointerBackwards.level == .blocked)
        #expect(HealthLevel.blocked > .attention && HealthLevel.attention > .unknown && HealthLevel.unknown > .ok)
    }

    // MARK: - Reading gitlinks

    @Test func parsesGitlinksFromTreeAndIndexListings() {
        let tree = Data(("160000 commit 97ee6b6329d339010f203517da45fddbd4765465\tlibs/core\0"
            + "100644 blob c0b33dbc65466875d438bff1f6018954aee9c6ea\tlibs/README\0"
            + "160000 commit 0ee96c56afe9496609e5820c92537f0a06340c77\tlibs/with space\0").utf8)
        #expect(ParentPointers.parseTree(tree) == [
            "libs/core": "97ee6b6329d339010f203517da45fddbd4765465",
            "libs/with space": "0ee96c56afe9496609e5820c92537f0a06340c77",
        ])

        let index = Data(("160000 97ee6b6329d339010f203517da45fddbd4765465 0\tlibs/core\0"
            + "160000 0ee96c56afe9496609e5820c92537f0a06340c77 2\tlibs/conflicted\0"
            + "100644 c0b33dbc65466875d438bff1f6018954aee9c6ea 0\tfile.txt\0").utf8)
        #expect(ParentPointers.parseIndex(index) == ["libs/core": "97ee6b6329d339010f203517da45fddbd4765465"])
    }

    // MARK: - Fixtures

    /// Every initialized submodule's report, keyed by path, worked out the way the status engine does.
    private func reports(for root: URL) async throws -> [String: PointerReport] {
        let runner = GitRunner(installation: testInstallation())
        let sink = RecordingSink()
        let assessment = try await RepoOpener(runner: runner).assess(root, action: sink.context()).get()
        let graph = assessment.graph
        let checker = PointerChecker(runner: runner, root: graph.root, cache: PointerFactsCache())
        var statuses: [String: RepoStatus] = [:]
        for node in graph.initialized {
            let result = try await runner.run(RepoStatus.arguments(inRepository: node.path), in: graph.root, action: sink.context())
            statuses[node.path] = try RepoStatus.parse(try result.requireSuccess().stdout)
        }
        var reports: [String: PointerReport] = [:]
        for parent in graph.initialized where !parent.children.isEmpty {
            let status = statuses[parent.path]!
            let pointers = try await ParentPointers.read(
                parent: parent.path, submodules: parent.children.compactMap { graph[$0]?.pathInParent },
                upstream: status.upstreamIsGone ? nil : status.upstream, root: graph.root, runner: runner, action: sink.context()
            ).get()
            for child in parent.children.compactMap({ graph[$0] }) where child.isInitialized {
                reports[child.path] = await checker.check(
                    submodule: child.path, pathInParent: child.pathInParent, checkedOut: statuses[child.path]?.headCommit,
                    pointers: pointers, action: sink.context()
                )
            }
        }
        let records = await sink.records
        #expect(records.allSatisfy { $0.commandClass == .readOnly })
        return reports
    }

    @Test func androidAppStates() async throws {
        let reports = try await reports(for: try await Fixtures.androidApp)

        let core = try #require(reports["libs/core"])
        #expect(core.health == .submoduleAhead)
        #expect(core.commitsAhead == 1)
        #expect(core.recordedOnRemote == true)
        #expect(core.movesBackwards == false)
        #expect(core.needsRecording)

        // Detached, but exactly at the recorded commit: in sync (the detached HEAD is shown separately).
        #expect(reports["libs/network"]?.health == .inSync)
        #expect(reports["libs/design-system"]?.health == .inSync)
        #expect(reports["libs/design-system/icons"]?.health == .inSync)
    }

    @Test func pointerLabStates() async throws {
        let reports = try await reports(for: try await Fixtures.pointerLab)

        let unpushed = try #require(reports["libs/unpushed"])
        #expect(unpushed.health == .pointerUnpushed)
        #expect(unpushed.recordedOnRemote == false)
        #expect(unpushed.commitsAhead == 0)

        let backwards = try #require(reports["libs/backwards"])
        #expect(backwards.health == .pointerBackwards)
        #expect(backwards.movesBackwards == true)
        #expect(backwards.parentUpstream == "origin/main")
        #expect(backwards.upstreamRecorded != nil)

        let behind = try #require(reports["libs/behind"])
        #expect(behind.health == .checkoutBehind)
        #expect(behind.commitsBehind == 1 && behind.commitsAhead == 0)

        let diverged = try #require(reports["libs/diverged"])
        #expect(diverged.health == .diverged)
        #expect(diverged.commitsBehind == 1 && diverged.commitsAhead == 1)

        let missing = try #require(reports["libs/missing"])
        #expect(missing.health == .unknown)
        #expect(missing.unknownReasons == [.recordedCommitMissing])

        let unfetched = try #require(reports["libs/unfetched"])
        #expect(unfetched.health == .unknown)
        #expect(unfetched.unknownReasons == [.noRemoteTrackingRefs])
        #expect(unfetched.recordedOnRemote == nil)
    }

    @Test func reportsAStagedPointer() async throws {
        // Writes, so it works on a copy (the submodules' git directories live inside the project's .git).
        let folder = try TemporaryDirectory()
        let copy = folder.url.appending(path: "pointer-lab")
        try FileManager.default.copyItem(at: try await Fixtures.pointerLab, to: copy)
        _ = try rawGit(["add", "libs/behind"], in: copy)

        let behind = try #require(try await reports(for: copy)["libs/behind"])

        #expect(behind.staged == behind.checkedOut)
        #expect(behind.staged != behind.recorded)
        #expect(behind.health == .checkoutBehind)
    }

    @Test func remembersCommitFactsButNotRemoteFactsAfterInvalidation() async throws {
        let root = try await Fixtures.androidApp
        let runner = GitRunner(installation: testInstallation())
        let cache = PointerFactsCache()
        let checker = PointerChecker(runner: runner, root: root, cache: cache)
        let sink = RecordingSink()
        let pointers = try await ParentPointers.read(parent: "", submodules: ["libs/core"], upstream: "origin/feature/login",
                                                     root: root, runner: runner, action: sink.context()).get()
        let head = try rawGit(["-C", "libs/core", "rev-parse", "HEAD"], in: root)

        let first = await checker.check(submodule: "libs/core", pathInParent: "libs/core", checkedOut: head,
                                         pointers: pointers, action: sink.context("first"))
        let second = await checker.check(submodule: "libs/core", pathInParent: "libs/core", checkedOut: head,
                                          pointers: pointers, action: sink.context("second"))
        await cache.invalidateRemoteFacts(["libs/core"])
        _ = await checker.check(submodule: "libs/core", pathInParent: "libs/core", checkedOut: head,
                                pointers: pointers, action: sink.context("third"))

        #expect(first == second)
        let records = await sink.records
        let subcommands = { (title: String) in
            records.filter { $0.action.title == title }.compactMap { CommandClassifier.classify($0.arguments).subcommand }
        }
        #expect(subcommands("first").contains("rev-list"))
        #expect(subcommands("second").isEmpty)  // everything was already known
        #expect(subcommands("third").filter { $0 == "for-each-ref" }.count == 2)
        #expect(subcommands("third").contains("rev-parse"))
        #expect(!subcommands("third").contains("rev-list"))
    }
}

@Suite struct PointerExplanationTests {
    private func explain(_ report: PointerReport) -> String {
        PointerExplanation(submodule: "libs/core", parent: "android-app", report: report, submoduleLastFetched: nil).text
    }

    @Test func explainsEachStateInPlainEnglish() {
        let recorded = "97ee6b6329d339010f203517da45fddbd4765465"
        #expect(explain(PointerReport(recorded: recorded, checkedOut: recorded, recordedOnRemote: true))
            == "android-app records the commit libs/core has checked out (97ee6b6), and it's on libs/core's remote.")
        #expect(explain(PointerReport(recorded: recorded, checkedOut: "c1", commitsAhead: 1, recordedOnRemote: true))
            == "libs/core has 1 commit that android-app doesn't record yet. Commit android-app to record it.")
        #expect(explain(PointerReport(recorded: recorded, checkedOut: recorded, recordedOnRemote: false))
            .hasPrefix("android-app records 97ee6b6, which isn't on libs/core's remote (as of its last fetch)."))
        #expect(explain(PointerReport(recorded: recorded, checkedOut: recorded, parentUpstream: "origin/main",
                                      upstreamRecorded: "1234567890", movesBackwards: true))
            .contains("older than 1234567 recorded on origin/main"))
        #expect(explain(PointerReport(recorded: recorded, checkedOut: "c", unknownReasons: [.noRemoteTrackingRefs]))
            .hasPrefix("libs/core has never been fetched"))
    }

    @Test func mentionsAStagedPointer() {
        let report = PointerReport(recorded: "aaaaaaaa", staged: "bbbbbbbb", checkedOut: "bbbbbbbb", commitsAhead: 2)
        #expect(explain(report).hasSuffix("android-app has bbbbbbb staged as libs/core's new commit (not committed yet)."))
    }

    @Test func everyStateHasALabelAndLegend() {
        for health in PointerHealth.allCases {
            #expect(!PointerExplanation.label(health).isEmpty)
            #expect(PointerExplanation.legend(health).contains("—"))
        }
    }
}
