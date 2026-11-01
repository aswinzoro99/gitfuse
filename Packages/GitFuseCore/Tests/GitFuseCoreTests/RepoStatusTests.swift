import Foundation
import Testing
@testable import GitFuseCore

@Suite struct RepoStatusTests {
    private func parse(_ fields: [String]) throws -> RepoStatus {
        try RepoStatus.parse(Data((fields.joined(separator: "\0") + "\0").utf8))
    }

    private let oid = "bed3276f7b43c00cf22b54dd5b813ca69e5260bd"
    private let blob = "c0b33dbc65466875d438bff1f6018954aee9c6ea"

    @Test func parsesBranchUpstreamAndCounts() throws {
        let status = try parse([
            "# branch.oid \(oid)",
            "# branch.head feature/login",
            "# branch.upstream origin/feature/login",
            "# branch.ab +2 -1",
            "1 .M N... 100644 100644 100644 \(blob) \(blob) app/src/main/java/LoginScreen.kt",
            "1 M. N... 100644 100644 100644 \(blob) \(blob) staged only.kt",
            "1 MM N... 100644 100644 100644 \(blob) \(blob) both.kt",
            "2 R. N... 100644 100644 100644 \(blob) \(blob) R100 new name.kt",
            "old name.kt",
            "u UU N... 100644 100644 100644 100644 \(blob) \(blob) \(blob) conflict.kt",
            "? new folder/",
            "? ünïcode file.txt",
            "! ignored.log",
        ])

        #expect(status.branch == "feature/login")
        #expect(status.headCommit == oid)
        #expect(status.head == .branch("feature/login"))
        #expect(status.upstream == "origin/feature/login")
        #expect(status.ahead == 2)
        #expect(status.behind == 1)
        #expect(!status.upstreamIsGone)
        #expect(status.staged == 3)
        #expect(status.unstaged == 2)
        #expect(status.conflicted == 1)
        #expect(status.untracked == 2)
        #expect(status.changedPaths == 7)
        #expect(!status.isClean)
    }

    @Test func parsesADetachedHeadWithoutUpstream() throws {
        let status = try parse(["# branch.oid \(oid)", "# branch.head (detached)"])

        #expect(status.isDetached)
        #expect(status.head == .detached("bed3276"))
        #expect(status.upstream == nil)
        #expect(status.ahead == nil)
        #expect(status.isClean)
    }

    @Test func parsesARepositoryWithoutCommits() throws {
        let status = try parse(["# branch.oid (initial)", "# branch.head main", "? README.md"])

        #expect(status.headCommit == nil)
        #expect(status.branch == "main")
        #expect(status.untracked == 1)
    }

    @Test func notesAnUpstreamThatIsGone() throws {
        let status = try parse(["# branch.oid \(oid)", "# branch.head main", "# branch.upstream origin/main"])

        #expect(status.upstreamIsGone)
        #expect(status.ahead == nil)
    }

    @Test func pathsMayContainNewlinesAndSpaces() throws {
        let status = try parse([
            "# branch.oid \(oid)", "# branch.head main",
            "1 .M N... 100644 100644 100644 \(blob) \(blob) line\nbreak and space.txt",
            "2 R. N... 100644 100644 100644 \(blob) \(blob) R90 to\nnew.txt",
            "from\nold.txt",
        ])

        #expect(status.changedPaths == 2)
        #expect(status.staged == 1)
        #expect(status.unstaged == 1)
    }

    @Test func rejectsUnexpectedOutput() {
        #expect(throws: RepoStatusParseError.missingBranchHeader) { try parse(["? file"]) }
        #expect(throws: RepoStatusParseError.self) { try parse(["# branch.head main", "x what"]) }
        #expect(throws: RepoStatusParseError.self) { try parse(["# branch.head main", "# branch.ab 1 2"]) }
        #expect(throws: RepoStatusParseError.self) {
            try parse(["# branch.head main", "2 R. N... 100644 100644 100644 \(blob) \(blob) R100 renamed.kt"])
        }
    }

    @Test func readsTheFixtureRepositories() async throws {
        let root = try await Fixtures.androidApp
        let runner = GitRunner(installation: testInstallation())
        let sink = RecordingSink()

        func status(_ path: String) async throws -> RepoStatus {
            let result = try await runner.run(RepoStatus.arguments(inRepository: path), in: root, action: sink.context())
            return try RepoStatus.parse(try result.requireSuccess().stdout)
        }

        let parent = try await status("")
        #expect(parent.branch == "feature/login")
        #expect(parent.unstaged == 1)
        #expect(parent.changedPaths == 1)  // submodules are counted in their own status
        #expect(parent.ahead == 0 && parent.behind == 0)

        let core = try await status("libs/core")
        #expect(core.branch == "feature/login")
        #expect(core.ahead == 1)
        #expect(core.unstaged == 2)

        let network = try await status("libs/network")
        #expect(network.isDetached)
        #expect(network.changedPaths == 1)

        let icons = try await status("libs/design-system/icons")
        #expect(icons.untracked == 3)

        #expect(try await status("libs/design-system").isClean)
        let records = await sink.records
        #expect(records.allSatisfy { $0.commandClass == .readOnly && $0.environment["GIT_OPTIONAL_LOCKS"] == "0" })
        #expect(records.contains {
            $0.commandLine == "git -C libs/core status --porcelain=v2 --branch -z --untracked-files=normal --ignore-submodules=all"
        })
    }

    @Test func readsPathsWithUnusualCharactersFromRealGit() async throws {
        let folder = try TemporaryDirectory()
        _ = try rawGit(["init", "-q", "-b", "main"], in: folder.url)
        for name in ["plain.txt", "ünïcode.txt", "line\nbreak.txt", "with space.txt"] {
            try "x\n".write(to: folder.url.appending(path: name), atomically: true, encoding: .utf8)
        }
        _ = try rawGit(["add", "plain.txt", "ünïcode.txt"], in: folder.url)

        let result = try await GitRunner(installation: testInstallation())
            .run(RepoStatus.arguments(inRepository: ""), in: folder.url, action: RecordingSink().context())
        let status = try RepoStatus.parse(try result.requireSuccess().stdout)

        #expect(status.headCommit == nil)
        #expect(status.staged == 2)
        #expect(status.untracked == 2)
        #expect(status.changedPaths == 4)
    }
}
