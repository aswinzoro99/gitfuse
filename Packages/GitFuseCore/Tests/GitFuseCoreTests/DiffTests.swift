import Foundation
import Testing
@testable import GitFuseCore

@Suite struct DiffParserTests {
    private func parse(_ text: String) -> [FileDiff] { DiffParser.parse(Data(text.utf8)) }

    @Test func parsesHunksWithLineNumbers() throws {
        let diff = try #require(parse("""
            diff --git a/src/A.kt b/src/A.kt
            index 1111111..2222222 100644
            --- a/src/A.kt
            +++ b/src/A.kt
            @@ -1,3 +1,4 @@ class A {
             one
            -two
            +TWO
            +two and a half
             three
            @@ -10,2 +11,2 @@
             ten
            -eleven
            +ELEVEN

            """).first)

        #expect(diff.oldPath == "src/A.kt" && diff.newPath == "src/A.kt")
        #expect(diff.hunks.count == 2)
        let first = diff.hunks[0]
        #expect(first.header == "@@ -1,3 +1,4 @@")
        #expect(first.context == "class A {")
        #expect(first.lines.map(\.kind) == [.context, .removed, .added, .added, .context])
        #expect(first.lines.map(\.oldNumber) == [1, 2, nil, nil, 3])
        #expect(first.lines.map(\.newNumber) == [1, nil, 2, 3, 4])
        #expect(diff.hunks[1].lines.last?.newNumber == 12)
        #expect(diff.additions == 3 && diff.deletions == 2)
        #expect(String(decoding: diff.patch(for: diff.hunks[1]), as: UTF8.self) == """
            diff --git a/src/A.kt b/src/A.kt
            index 1111111..2222222 100644
            --- a/src/A.kt
            +++ b/src/A.kt
            @@ -10,2 +11,2 @@
             ten
            -eleven
            +ELEVEN

            """)
    }

    @Test func parsesNewDeletedRenamedBinaryAndModeChanges() {
        let diffs = parse("""
            diff --git a/new.txt b/new.txt
            new file mode 100644
            index 0000000..e69de29
            --- /dev/null
            +++ b/new.txt
            @@ -0,0 +1 @@
            +hello
            diff --git a/gone.txt b/gone.txt
            deleted file mode 100644
            index e69de29..0000000
            --- a/gone.txt
            +++ /dev/null
            @@ -1 +0,0 @@
            -bye
            diff --git a/old name.kt b/new name.kt
            similarity index 87%
            rename from old name.kt
            rename to new name.kt
            diff --git a/logo.png b/logo.png
            index 1234567..89abcde 100644
            Binary files a/logo.png and b/logo.png differ
            diff --git a/run.sh b/run.sh
            old mode 100644
            new mode 100755

            """)

        #expect(diffs.count == 5)
        #expect(diffs[0].isNewFile && diffs[0].oldPath == nil && diffs[0].newPath == "new.txt" && diffs[0].newMode == "100644")
        #expect(diffs[0].hunks.first?.lines.first?.newNumber == 1)
        #expect(diffs[1].isDeletedFile && diffs[1].newPath == nil && diffs[1].deletions == 1)
        #expect(diffs[2].isRename && diffs[2].similarity == 87 && diffs[2].oldPath == "old name.kt" && diffs[2].newPath == "new name.kt")
        #expect(diffs[2].hunks.isEmpty)
        #expect(diffs[3].isBinary && diffs[3].hunks.isEmpty && diffs[3].newPath == "logo.png")
        #expect(diffs[4].modeChanged && diffs[4].oldMode == "100644" && diffs[4].newMode == "100755")
        #expect(diffs[4].newPath == "run.sh")
    }

    @Test func keepsNoNewlineMarkersCarriageReturnsAndInvalidUTF8() throws {
        var bytes = Data("""
            diff --git a/w.txt b/w.txt
            --- a/w.txt
            +++ b/w.txt
            @@ -1 +1 @@
            -crlf\r
            +caf\u{E9} \u{1F680}\r
            \\ No newline at end of file
            @@ -5 +5 @@
            -x
            +
            """.utf8)
        bytes.append(contentsOf: [0xFF, 0x0A])  // a byte that isn't UTF-8 on the last added line
        let diff = try #require(DiffParser.parse(bytes).first)

        #expect(diff.hunks[0].lines.map(\.kind) == [.removed, .added, .noNewlineMarker])
        #expect(diff.hunks[0].lines[0].text == "crlf")
        #expect(diff.hunks[0].lines[1].text == "café 🚀")
        #expect(diff.hunks[0].raw.contains(0x0D))  // the patch keeps the \r
        #expect(diff.hunks[1].raw.suffix(2) == Data([0xFF, 0x0A]))
        #expect(diff.hunks[1].lines.last?.text == "\u{FFFD}")
    }

    @Test func unquotesGitPaths() {
        #expect(DiffParser.unquote(#"caf\303\251 \"x\"\tb"#) == "café \"x\"\tb")
        let diff = parse("""
            diff --git "a/caf\\303\\251.txt" "b/caf\\303\\251.txt"
            --- "a/caf\\303\\251.txt"
            +++ "b/caf\\303\\251.txt"
            @@ -1 +1 @@
            -a
            +b

            """)
        #expect(diff.first?.newPath == "café.txt")
    }

    @Test func parsesNumstat() {
        let output = Data("3\t1\tsrc/A.kt\0-\t-\tlogo.png\0002\t0\t\0old.kt\0new.kt\0".utf8)
        let counts = NumstatParser.parse(output)
        #expect(counts["src/A.kt"] == .init(additions: 3, deletions: 1))
        #expect(counts["logo.png"] == .init(additions: nil, deletions: nil))
        #expect(counts["new.kt"] == .init(additions: 2, deletions: 0))
        #expect(counts.count == 3)
    }

    @Test func parsesStatusEntriesIntoChanges() throws {
        let blob = "c0b33dbc65466875d438bff1f6018954aee9c6ea"
        let output = [
            "# branch.oid \(blob)", "# branch.head main",
            "1 .M N... 100644 100644 100644 \(blob) \(blob) src/A.kt",
            "1 M. N... 100644 100755 100755 \(blob) \(blob) run.sh",
            "1 A. N... 000000 100644 100644 \(blob) \(blob) added.kt",
            "1 .D N... 100644 100644 000000 \(blob) \(blob) gone.kt",
            "2 R. N... 100644 100644 100644 \(blob) \(blob) R100 new name.kt", "old name.kt",
            "u UU N... 100644 100644 100644 100644 \(blob) \(blob) \(blob) both.kt",
            "? fresh.kt",
        ].joined(separator: "\0") + "\0"
        let changes = try RepoStatus.parse(Data(output.utf8)).changes

        #expect(changes.map(\.kind) == [.modified, .modified, .added, .deleted, .renamed, .conflicted, .untracked])
        #expect(changes.map(\.staging) == [.none, .full, .full, .none, .full, .none, .none])
        #expect(changes[1].modeChanged)
        #expect(changes[4].originalPath == "old name.kt" && changes[4].path == "new name.kt")
        #expect(changes[0].directory == "src/" && changes[0].fileName == "A.kt")
        #expect(changes[6].isUntracked && changes[6].hasUnstagedChanges && !changes[6].hasStagedChanges)
    }
}

/// Real git on throwaway repositories.
@Suite struct ChangeOperationTests {
    let runner = GitRunner(installation: testInstallation())
    let sink = RecordingSink()

    private func makeRepo(_ files: [String: String] = [:]) throws -> TemporaryDirectory {
        let folder = try TemporaryDirectory()
        _ = try rawGit(["init", "-q", "-b", "main"], in: folder.url)
        _ = try rawGit(["config", "user.email", "t@t"], in: folder.url)
        _ = try rawGit(["config", "user.name", "T"], in: folder.url)
        for (name, content) in files {
            try write(content, to: folder.url.appending(path: name))
        }
        if !files.isEmpty {
            _ = try rawGit(["add", "-A"], in: folder.url)
            _ = try rawGit(["commit", "-q", "-m", "init"], in: folder.url)
        }
        return folder
    }

    private func write(_ content: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: url, atomically: true, encoding: .utf8)
    }

    private func status(_ folder: URL) async throws -> RepoStatus {
        let result = try await runner.run(RepoStatus.arguments(inRepository: ""), in: folder, action: sink.context())
        return try RepoStatus.parse(try result.requireSuccess().stdout)
    }

    private func diff(_ change: FileChange, _ side: DiffLoader.Side, in folder: URL) async throws -> FileDiff? {
        switch try await DiffLoader(runner: runner, root: folder).load(change, in: "", side: side, action: sink.context()).get() {
        case .diff(let diff):
            return diff
        case .empty:
            return nil
        case .tooLarge:
            Issue.record("unexpectedly large")
            return nil
        }
    }

    @Test func stagesAndUnstagesSingleHunks() async throws {
        let lines = (1...30).map { "line \($0)" }
        let repo = try makeRepo(["notes.txt": lines.joined(separator: "\n") + "\n"])
        var changed = lines
        changed[1] = "LINE 2"
        changed[27] = "LINE 28"
        try write(changed.joined(separator: "\n") + "\n", to: repo.url.appending(path: "notes.txt"))
        let patches = repo.url.appending(path: ".patches-outside-repo-in-real-use")
        let stager = Stager(runner: runner, root: repo.url, patchDirectory: patches)

        let change = try #require(try await status(repo.url).changes.first)
        let unstaged = try #require(try await diff(change, .unstaged, in: repo.url))
        #expect(unstaged.hunks.count == 2)

        // Stage only the second hunk.
        try await stager.apply(unstaged.hunks[1], of: unstaged, in: "", reverse: false, action: sink.context("Stage hunk")).get()
        let afterStage = try #require(try await status(repo.url).changes.first)
        #expect(afterStage.staging == .partial)
        let staged = try #require(try await diff(afterStage, .staged, in: repo.url))
        #expect(staged.hunks.count == 1)
        #expect(staged.hunks[0].lines.contains { $0.kind == .added && $0.text == "LINE 28" })
        #expect(try #require(try await diff(afterStage, .unstaged, in: repo.url)).hunks.count == 1)

        // And unstage it again.
        try await stager.apply(staged.hunks[0], of: staged, in: "", reverse: true, action: sink.context("Unstage hunk")).get()
        #expect(try await status(repo.url).changes.first?.staging == Optional(FileChange.Staging.none))

        let commands = await sink.records.filter { $0.action.title.hasSuffix("hunk") }
        #expect(commands.allSatisfy { $0.commandClass == .indexOnly })
        #expect(commands.first?.arguments.prefix(2) == ["apply", "--cached"])
        #expect(commands.last?.arguments.contains("--reverse") == true)
        #expect(FileManager.default.fileExists(atPath: try #require(commands.first?.arguments.last)))
    }

    @Test func stagesAndUnstagesSelectedLines() async throws {
        let repo = try makeRepo(["notes.txt": "one\ntwo\nthree\nfour\n"])
        try write("one\nTWO\nthree\nFOUR\nfive\n", to: repo.url.appending(path: "notes.txt"))
        let stager = Stager(runner: runner, root: repo.url, patchDirectory: repo.url.appending(path: ".p"))
        let change = try #require(try await status(repo.url).changes.first)
        let unstaged = try #require(try await diff(change, .unstaged, in: repo.url))
        let hunk = try #require(unstaged.hunks.first)
        #expect(unstaged.hunks.count == 1)
        // Select "-two" and "+TWO" only: four→FOUR and the new "five" stay unstaged.
        let selected = Set(hunk.lines.indices.filter { ["two", "TWO"].contains(hunk.lines[$0].text) && hunk.lines[$0].kind != .context })
        #expect(selected.count == 2)
        #expect(unstaged.patch(for: hunk, selecting: [], reverse: false) == nil)
        let patch = try #require(unstaged.patch(for: hunk, selecting: selected, reverse: false))
        try await stager.apply(patch: patch, in: "", reverse: false, action: sink.context("Stage lines")).get()
        #expect(try rawGit(["show", ":notes.txt"], in: repo.url) == "one\nTWO\nthree\nfour")
        #expect(try String(contentsOf: repo.url.appending(path: "notes.txt"), encoding: .utf8) == "one\nTWO\nthree\nFOUR\nfive\n")

        // Stage the rest, then unstage just "+five" again.
        _ = try rawGit(["add", "notes.txt"], in: repo.url)
        let afterAdd = try #require(try await status(repo.url).changes.first)
        let staged = try #require(try await diff(afterAdd, .staged, in: repo.url))
        let stagedHunk = try #require(staged.hunks.first)
        let five = Set(stagedHunk.lines.indices.filter { stagedHunk.lines[$0].text == "five" })
        let reverse = try #require(staged.patch(for: stagedHunk, selecting: five, reverse: true))
        try await stager.apply(patch: reverse, in: "", reverse: true, action: sink.context("Unstage lines")).get()
        #expect(try rawGit(["show", ":notes.txt"], in: repo.url) == "one\nTWO\nthree\nFOUR")
        let commands = await sink.records.filter { $0.action.title.hasSuffix("lines") }
        #expect(commands.allSatisfy { $0.commandClass == .indexOnly && !$0.isFailure })
        #expect(commands.first?.arguments.prefix(3) == ["apply", "--cached", "--recount"])
    }

    @Test func hunkStagingKeepsCarriageReturns() async throws {
        let repo = try makeRepo()
        try Data("a\r\nb\r\nc\r\n".utf8).write(to: repo.url.appending(path: "w.txt"))
        _ = try rawGit(["add", "-A"], in: repo.url)
        _ = try rawGit(["-c", "core.autocrlf=false", "commit", "-q", "-m", "init"], in: repo.url)
        try Data("a\r\nB\r\nc\r\n".utf8).write(to: repo.url.appending(path: "w.txt"))

        let change = try #require(try await status(repo.url).changes.first)
        let unstaged = try #require(try await diff(change, .unstaged, in: repo.url))
        try await Stager(runner: runner, root: repo.url, patchDirectory: repo.url.appending(path: ".p"))
            .apply(unstaged.hunks[0], of: unstaged, in: "", reverse: false, action: sink.context()).get()

        #expect(try await status(repo.url).changes.first?.staging == .full)
    }

    @Test func stagesAndUnstagesFilesIncludingBeforeTheFirstCommit() async throws {
        let empty = try makeRepo()
        try write("x", to: empty.url.appending(path: "first.txt"))
        let stager = Stager(runner: runner, root: empty.url, patchDirectory: empty.url)

        try await stager.stage(["first.txt"], in: "", action: sink.context()).get()
        #expect(try await status(empty.url).changes.first?.staging == .full)
        try await stager.unstage(["first.txt"], in: "", hasCommits: false, action: sink.context()).get()
        #expect(try await status(empty.url).changes.first?.isUntracked == true)

        let repo = try makeRepo(["a.txt": "1\n"])
        try write("2\n", to: repo.url.appending(path: "a.txt"))
        let other = Stager(runner: runner, root: repo.url, patchDirectory: repo.url)
        try await other.stage(["a.txt"], in: "", action: sink.context()).get()
        #expect(try await status(repo.url).changes.first?.staging == .full)
        try await other.unstage(["a.txt"], in: "", hasCommits: true, action: sink.context()).get()
        #expect(try await status(repo.url).changes.first?.staging == Optional(FileChange.Staging.none))
    }

    @Test func loadsDiffsOfUntrackedRenamedAndDeletedFiles() async throws {
        let repo = try makeRepo(["old.kt": "a\nb\nc\nd\ne\n", "gone.kt": "bye\n"])
        _ = try rawGit(["mv", "old.kt", "new.kt"], in: repo.url)
        try FileManager.default.removeItem(at: repo.url.appending(path: "gone.kt"))
        try write("fresh\nfile\n", to: repo.url.appending(path: "fresh.kt"))

        let changes = try await status(repo.url).changes
        let renamed = try #require(changes.first { $0.kind == .renamed })
        let renamedDiff = try #require(try await diff(renamed, .staged, in: repo.url))
        #expect(renamedDiff.isRename && renamedDiff.oldPath == "old.kt" && renamedDiff.newPath == "new.kt")

        let untracked = try #require(changes.first { $0.isUntracked })
        let newDiff = try #require(try await diff(untracked, .unstaged, in: repo.url))
        #expect(newDiff.isNewFile && newDiff.additions == 2 && newDiff.newPath == "fresh.kt")

        let deleted = try #require(changes.first { $0.kind == .deleted })
        #expect(try #require(try await diff(deleted, .unstaged, in: repo.url)).deletions == 1)
        #expect(try await diff(deleted, .staged, in: repo.url) == nil)
        #expect(await sink.records.allSatisfy { $0.commandClass == .readOnly && !$0.isFailure })
    }

    @Test func discardsAfterKeepingACopy() async throws {
        let repo = try makeRepo(["keep.txt": "original\n", "staged.txt": "original\n"])
        try write("edited\n", to: repo.url.appending(path: "keep.txt"))
        try write("staged edit\n", to: repo.url.appending(path: "staged.txt"))
        _ = try rawGit(["add", "staged.txt"], in: repo.url)
        try write("brand new\n", to: repo.url.appending(path: "dir/new.txt"))
        let changes = try await status(repo.url).changes
        let items = changes.map { Discarder.Item(repository: "", change: $0) }

        let plan = Discarder.plan(items, projectRoot: repo.url, rootName: "repo")
        #expect(plan.steps.map { Array($0.arguments.prefix(3)) } == [
            ["--literal-pathspecs", "restore", "--source=HEAD"], ["--literal-pathspecs", "clean", "-f"],
        ])
        #expect(plan.hasDestructiveSteps)
        #expect(throws: PlanApprovalError.self) { try plan.approve() }

        let trash = try TemporaryDirectory()
        let backup = try #require(try Discarder.backUp(items, projectRoot: repo.url, rootName: "repo", trash: { url in
            let destination = trash.url.appending(path: url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: destination)
            return destination
        }))
        let result = try await plan.approve(confirmingDestructiveSteps: true).run(with: runner, action: sink.context("Discard"))

        #expect(result.succeeded)
        #expect(try await status(repo.url).isClean)
        #expect(try String(contentsOf: repo.url.appending(path: "keep.txt"), encoding: .utf8) == "original\n")
        #expect(try String(contentsOf: backup.appending(path: "repo/keep.txt"), encoding: .utf8) == "edited\n")
        #expect(try String(contentsOf: backup.appending(path: "repo/staged.txt"), encoding: .utf8) == "staged edit\n")
        #expect(try String(contentsOf: backup.appending(path: "repo/dir/new.txt"), encoding: .utf8) == "brand new\n")
        let discard = await sink.records.filter { $0.action.title == "Discard" }
        #expect(discard.allSatisfy { $0.commandClass == .historyOrRemote && !$0.isFailure })
    }

    @Test func discardBeforeTheFirstCommitUnstagesThenDeletes() async throws {
        let repo = try makeRepo()
        try write("x", to: repo.url.appending(path: "a.txt"))
        _ = try rawGit(["add", "a.txt"], in: repo.url)
        let items = try await status(repo.url).changes.map { Discarder.Item(repository: "", change: $0) }

        let plan = Discarder.plan(items, projectRoot: repo.url, repositoriesWithoutCommits: [""], rootName: "repo")
        let result = try await plan.approve(confirmingDestructiveSteps: true).run(with: runner, action: sink.context())

        #expect(result.succeeded)
        #expect(try await status(repo.url).isClean)
    }

    @Test func pointerRowsGetCommitSummaries() async throws {
        let runner = GitRunner(installation: testInstallation())
        let assessment = try await RepoOpener(runner: runner).assess(try await Fixtures.androidApp, action: sink.context()).get()
        let engine = ProjectStatusEngine(runner: runner, graph: assessment.graph, recorder: sink)
        await engine.refresh(.everything)
        await engine.waitUntilIdle()
        let snapshot = await engine.current

        let core = try #require(snapshot.pointers["libs/core"])
        #expect(core.aheadCommits.map(\.subject) == ["Add token refresh"])
        #expect(core.behindCommits.isEmpty)
        #expect(snapshot.lineCounts[""]?["app/src/main/java/LoginScreen.kt"]?.additions == 2)
        #expect(snapshot.revisions["libs/core"] == 1)

        let labAssessment = try await RepoOpener(runner: runner).assess(try await Fixtures.pointerLab, action: sink.context()).get()
        let lab = ProjectStatusEngine(runner: runner, graph: labAssessment.graph, recorder: sink)
        await lab.refresh(.everything)
        await lab.waitUntilIdle()
        let behind = try #require(await lab.current.pointers["libs/behind"])
        #expect(behind.behindCommits.map(\.subject) == ["behind: change 2"])
        let diverged = try #require(await lab.current.pointers["libs/diverged"])
        #expect(diverged.aheadCommits.map(\.subject) == ["diverged: local change"])
        #expect(diverged.behindCommits.map(\.subject) == ["diverged: change 2"])
    }
}
