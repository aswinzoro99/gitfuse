import Foundation
import Testing
@testable import GitFuseCore

/// The help around git: failure explanations, commit summaries' prompts, incoming commits and push leftovers.
/// (Prefill without code is in PrefillTests, the leftover push checks in SyncTests: they reuse those fixtures.)
@Suite struct AssistTests {
    // MARK: - Why did this fail?

    @Test func explainsCommonFailures() {
        let rejected = """
            To github.com:team/app.git
             ! [rejected]        main -> main (fetch first)
            error: failed to push some refs to 'github.com:team/app.git'
            hint: Updates were rejected because the remote contains work that you do not have locally.
            """
        #expect(GitFailureCatalog.help(arguments: ["-C", "libs/core", "push", "origin", "main"], output: rejected)?.title
            == "The remote has commits you don't have")
        let protected = " ! [remote rejected] main -> main (pre-receive hook declined)\nerror: failed to push some refs"
        #expect(GitFailureCatalog.help(arguments: ["push"], output: protected)?.title == "The remote refused the push")
        #expect(GitFailureCatalog.help(arguments: ["fetch"], output: "git@github.com: Permission denied (publickey).\nfatal: Could not read from remote repository.")?
            .title == "git couldn't log in to the remote")
        #expect(GitFailureCatalog.help(arguments: ["commit", "-m", "x"],
                                       output: "fatal: Unable to create '/r/.git/index.lock': File exists.\n\nAnother git process seems to be running")?
            .title == "Another git command is using this repository")
        #expect(GitFailureCatalog.help(arguments: ["merge", "theirs"], output: "CONFLICT (content): Merge conflict in a.dart\nAutomatic merge failed")?
            .title == "Both sides changed the same lines")
        #expect(GitFailureCatalog.help(arguments: ["submodule", "update"],
                                       output: "fatal: remote error: upload-pack: not our ref 1234567")?
            .title == "A submodule commit was never pushed")
        // "nothing to commit" only explains a commit.
        #expect(GitFailureCatalog.help(arguments: ["status"], output: "nothing to commit, working tree clean") == nil)
        #expect(GitFailureCatalog.help(arguments: ["push"], output: "something nobody has seen before") == nil)
        #expect(GitFailureCatalog.subcommand(of: ["-C", "libs/core", "-c", "core.quotepath=false", "--literal-pathspecs", "log"]) == "log")
    }

    @Test func masksCredentialsBeforeAskingGemini() {
        let output = "fatal: unable to access 'https://aswin:ghp_abcdefghijklmnopqrstuvwxyz0123456789@github.com/team/app.git/': 403"
        let text = GitFailurePrompt.userText(arguments: ["push", "https://aswin:secret@github.com/team/app.git"], output: output)
        #expect(!text.contains("secret") && !text.contains("ghp_"))
        #expect(text.contains("https://***@github.com/team/app.git"))
        #expect(text.hasPrefix("Command:\ngit push "))
    }

    // MARK: - Summaries

    @Test func summarizesFromCommitMessagesOnly() {
        let commits = [CommitSummary(hash: String(repeating: "a", count: 40), shortHash: "aaaaaaa", subject: "New button style 2",
                                     author: "Meera Iyer", date: .now)]
        let text = CommitDigestPrompt.userText([CommitDigestGroup(name: "packages/ui_kit", note: "from origin/release/12_nov",
                                                                  commits: commits, total: 3)])
        #expect(text.contains("## packages/ui_kit (from origin/release/12_nov) · 3 commits"))
        #expect(text.contains("- New button style 2 (Meera Iyer)"))
        #expect(text.contains("2 older commits not listed"))
        #expect(!text.contains("aaaaaaa"))
    }

    @Test func listsWhatTheRemoteHasThatYouDont() async throws {
        let root = try await Fixtures.pointerLab  // shared and read-only: its parent is 1 commit behind origin/main
        let runner = GitRunner(installation: testInstallation())
        let sink = RecordingSink()
        let graph = try await RepoOpener(runner: runner).assess(root, action: sink.context()).get().graph
        // Status as the engine would report it (built by hand so this test runs only the commands it's about).
        var snapshot = ProjectStatusSnapshot(graph: graph)
        snapshot.statuses[""] = RepoStatus(branch: "main", headCommit: nil, upstream: "origin/main", ahead: 1, behind: 1)
        snapshot.statuses["libs/behind"] = RepoStatus(branch: nil, headCommit: nil, upstream: "origin/main", ahead: 0, behind: 3)
        snapshot.statuses["libs/unpushed"] = RepoStatus(branch: "main", headCommit: nil, upstream: "origin/main", ahead: 1, behind: 0)
        let expected = try rawGit(["log", "--format=%s", "HEAD..@{upstream}"], in: root)
            .split(separator: "\n").map(String.init)

        let incoming = await IncomingLoader.load(snapshot, root: root, runner: runner, action: sink.context())
        #expect(incoming.map(\.repository) == [""])  // a detached submodule has nothing to pull; one that isn't behind neither
        let parent = try #require(incoming.first)
        #expect(parent.repository == "" && parent.upstream == "origin/main")
        #expect(parent.total == 1 && parent.commits.map(\.subject) == expected)
        // Left-alone repositories are skipped.
        #expect(await IncomingLoader.load(snapshot, root: root, runner: runner, skipping: { $0.isEmpty }, action: sink.context())
            .allSatisfy { !$0.repository.isEmpty })
        #expect(await sink.records.allSatisfy { $0.commandClass == .readOnly })
    }

    // MARK: - Push leftovers

    @Test func findsDebugPrintsAndConflictMarkers() {
        func diff(_ path: String, _ added: [String]) -> FileDiff {
            let body = added.map { "+" + $0 }.joined(separator: "\n")
            let patch = "diff --git a/\(path) b/\(path)\n--- a/\(path)\n+++ b/\(path)\n@@ -0,0 +1,\(added.count) @@\n\(body)\n"
            return DiffParser.parse(Data(patch.utf8))[0]
        }
        let findings = LeftoverScanner.scan([
            diff("lib/cart.dart", ["  print('cart: $items');", "  debugPrint('kept: Flutter logging');", "  // print('commented out')",
                                   "  logger.print('a method, not print')"]),
            diff("web/app.ts", ["console.log(user)", "debugger;"]),
            diff("test/cart_test.dart", ["print('tests may print')"]),
            diff("README.md", ["<<<<<<< HEAD", "ours", "=======", "theirs", ">>>>>>> feature"]),
            diff("ios/Login.swift", ["        print(\"token\", token)"]),
        ])
        #expect(findings.filter { $0.kind == .debugPrint }.map(\.path) == ["lib/cart.dart", "web/app.ts", "web/app.ts", "ios/Login.swift"])
        #expect(findings.filter { $0.kind == .conflictMarker }.map(\.line) == [1, 5])
        #expect(LeftoverScanner.places(Array(findings.prefix(4))).contains("and 1 more"))
    }
}
