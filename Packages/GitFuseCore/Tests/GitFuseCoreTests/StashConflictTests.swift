import Foundation
import Testing
@testable import GitFuseCore

@Suite struct StashConflictTests {
    let runner = GitRunner(installation: testInstallation(extraEnvironment: [
        "GIT_AUTHOR_NAME": "Test", "GIT_AUTHOR_EMAIL": "test@gitfuse.invalid",
        "GIT_COMMITTER_NAME": "Test", "GIT_COMMITTER_EMAIL": "test@gitfuse.invalid",
    ]))
    let sink = RecordingSink()

    private func run(_ plan: Plan, confirm: Bool = false) async throws -> PlanRunSummary {
        await PlanRunner(plan: try plan.approve(confirmingDestructiveSteps: confirm), runner: runner, action: sink.context("Run")).run()
    }

    /// main: a; ours (checked out): edits line 2; theirs: edits line 2 differently.
    private func conflictingRepo() throws -> TemporaryDirectory {
        let folder = try TemporaryDirectory()
        let url = folder.url
        _ = try rawGit(["init", "-q", "-b", "main"], in: url)
        try "one\ntwo\nthree\n".write(to: url.appending(path: "f.txt"), atomically: true, encoding: .utf8)
        _ = try teammateGit(["add", "-A"], in: url)
        _ = try teammateGit(["commit", "-qm", "a"], in: url)
        _ = try teammateGit(["switch", "-qc", "theirs"], in: url)
        try "one\nTHEIRS\nthree\n".write(to: url.appending(path: "f.txt"), atomically: true, encoding: .utf8)
        _ = try teammateGit(["commit", "-qam", "theirs change"], in: url)
        _ = try teammateGit(["switch", "-q", "main"], in: url)
        try "one\nOURS\nthree\n".write(to: url.appending(path: "f.txt"), atomically: true, encoding: .utf8)
        _ = try teammateGit(["commit", "-qam", "ours change"], in: url)
        return folder
    }

    @Test func parsesAndResolvesConflictMarkers() throws {
        let text = "keep\n<<<<<<< HEAD\nours 1\nours 2\n=======\ntheirs\n>>>>>>> feature\nmiddle\n<<<<<<< HEAD\na\n||||||| base\nb\n=======\nc\n>>>>>>> feature\nend"
        let file = try #require(ConflictFile.parse(text))
        #expect(file.conflicts.count == 2)
        #expect(file.conflicts[0].oursLabel == "HEAD" && file.conflicts[0].theirsLabel == "feature")
        #expect(file.conflicts[0].ours == "ours 1\nours 2\n" && file.conflicts[0].theirs == "theirs\n")
        #expect(file.conflicts[1].base == "b\n")
        #expect(file.resolved([0: .ours]) == nil)
        #expect(file.resolved([0: .theirs, 1: .both]) == "keep\ntheirs\nmiddle\na\nc\nend")
        #expect(file.resolved([0: .custom("mine and theirs"), 1: .ours]) == "keep\nmine and theirs\nmiddle\na\nend")
        #expect(ConflictFile.parse("<<<<<<< HEAD\nno end\n") == nil)
        let crlf = try #require(ConflictFile.parse("x\r\n<<<<<<< HEAD\r\no\r\n=======\r\nt\r\n>>>>>>> b\r\ny\r\n"))
        #expect(crlf.resolved([0: .ours]) == "x\r\no\r\ny\r\n")
    }

    @Test func resolvesAMergeConflictAndContinues() async throws {
        let repo = try conflictingRepo()
        let merge = BranchPlanner.plan(.merge(source: "theirs"), repository: "", root: repo.url, repositoryName: "repo")
        #expect(try await !run(merge).succeeded)
        let gitDirectory = repo.url.appending(path: ".git").path
        #expect(RepoOperation.detect(gitDirectory: gitDirectory) == .merge)

        let file = try #require(ConflictFile.parse(try String(contentsOf: repo.url.appending(path: "f.txt"), encoding: .utf8)))
        try #require(file.resolved([0: .both])).write(to: repo.url.appending(path: "f.txt"), atomically: true, encoding: .utf8)
        try await Stager(runner: runner, root: repo.url, patchDirectory: repo.url).stage(["f.txt"], in: "", action: sink.context()).get()
        #expect(try await run(RepoOperation.merge.continuePlan(repository: "", root: repo.url, name: "repo")).succeeded)

        #expect(RepoOperation.detect(gitDirectory: gitDirectory) == nil)
        #expect(try String(contentsOf: repo.url.appending(path: "f.txt"), encoding: .utf8) == "one\nOURS\nTHEIRS\nthree\n")
        #expect(try rawGit(["log", "-1", "--format=%P"], in: repo.url).split(separator: " ").count == 2)  // a merge commit
    }

    @Test func continuesARebaseWithoutAnEditorAndAbortsAnother() async throws {
        let repo = try conflictingRepo()
        let rebase = BranchPlanner.plan(.rebase(onto: "theirs"), repository: "", root: repo.url, repositoryName: "repo")
        #expect(try await !run(rebase).succeeded)
        let gitDirectory = repo.url.appending(path: ".git").path
        #expect(RepoOperation.detect(gitDirectory: gitDirectory) == .rebase)

        let file = try #require(ConflictFile.parse(try String(contentsOf: repo.url.appending(path: "f.txt"), encoding: .utf8)))
        try #require(file.resolved([0: .theirs])).write(to: repo.url.appending(path: "f.txt"), atomically: true, encoding: .utf8)
        _ = try rawGit(["add", "f.txt"], in: repo.url)
        let continuePlan = RepoOperation.rebase.continuePlan(repository: "", root: repo.url, name: "repo")
        #expect(continuePlan.script().contains("GIT_EDITOR=true git rebase --continue"))
        let summary = try await run(continuePlan)
        #expect(summary.succeeded)
        #expect(RepoOperation.detect(gitDirectory: gitDirectory) == nil)
        let record = try #require(await sink.records.last { $0.arguments.contains("--continue") })
        #expect(record.commandEnvironment == ["GIT_EDITOR": "true"])
        #expect(record.commandLine == "GIT_EDITOR=true git rebase --continue")

        // A second conflicting merge, aborted.
        _ = try teammateGit(["switch", "-qc", "again", "main"], in: repo.url)
        try "one\nAGAIN\nthree\n".write(to: repo.url.appending(path: "f.txt"), atomically: true, encoding: .utf8)
        _ = try teammateGit(["commit", "-qam", "again"], in: repo.url)
        _ = try teammateGit(["switch", "-q", "main"], in: repo.url)
        try "one\nMAIN\nthree\n".write(to: repo.url.appending(path: "f.txt"), atomically: true, encoding: .utf8)
        _ = try teammateGit(["commit", "-qam", "main again"], in: repo.url)
        #expect(try await !run(BranchPlanner.plan(.merge(source: "again"), repository: "", root: repo.url, repositoryName: "repo")).succeeded)
        let abort = RepoOperation.merge.abortPlan(repository: "", root: repo.url, name: "repo")
        #expect(abort.hasDestructiveSteps)
        #expect(try await run(abort, confirm: true).succeeded)
        #expect(RepoOperation.detect(gitDirectory: gitDirectory) == nil)
        #expect(try rawGit(["status", "--porcelain"], in: repo.url).isEmpty)
    }

    @Test func stashesSeveralReposAndBringsChangesBack() async throws {
        let fixtures = try await FreshFixtures.make()
        let root = fixtures.androidApp
        let plan = Stasher.stashPlan(["", "libs/core"], message: "WIP login", includeUntracked: true, root: root, rootName: "android-app")
        #expect(try await run(plan).succeeded)
        #expect(try rawGit(["status", "--porcelain", "--ignore-submodules=all"], in: root).isEmpty)
        #expect(try rawGit(["-C", "libs/core", "status", "--porcelain"], in: root).isEmpty)

        let stashes = await Stasher.list(repository: "libs/core", root: root, runner: runner, action: sink.context())
        let entry = try #require(stashes.first)
        #expect(entry.reference == "stash@{0}" && entry.title.contains("WIP login"))
        #expect(try await run(Stasher.plan(.pop, entry, repository: "libs/core", root: root, name: "libs/core")).succeeded)
        #expect(try rawGit(["-C", "libs/core", "status", "--porcelain"], in: root).split(separator: "\n").count == 2)
        #expect(await Stasher.list(repository: "libs/core", root: root, runner: runner, action: sink.context()).isEmpty)

        let rootEntry = try #require(await Stasher.list(repository: "", root: root, runner: runner, action: sink.context()).first)
        let drop = Stasher.plan(.drop, rootEntry, repository: "", root: root, name: "android-app")
        #expect(drop.hasDestructiveSteps)
        #expect(try await run(drop, confirm: true).succeeded)
    }

    @Test(arguments: [
        (["stash", "list", "-z", "--format=%gd"], CommandClass.readOnly, false),
        (["stash", "push", "--include-untracked", "-m", "x"], .historyOrRemote, false),
        (["stash", "drop", "stash@{0}"], .historyOrRemote, true),
        (["merge", "--abort"], .historyOrRemote, false),
        (["rebase", "--continue"], .historyOrRemote, false),
        (["commit", "--no-edit"], .historyOrRemote, false),
    ] as [([String], CommandClass, Bool)])
    func stashAndConflictCommandsAreClassified(arguments: [String], expected: CommandClass, destructive: Bool) {
        #expect(CommandClassifier.classify(arguments).commandClass == expected)
        #expect(CommandClassifier.classify(arguments).isDestructive == destructive)
    }
}
