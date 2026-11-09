import Foundation
import Testing
@testable import GitFuseCore

/// History's commit actions (revert, reset, undo commit, edit message, push up to here, patches, checkout revision),
/// the extra branch actions (rename, tracking, checkout and rebase, remote delete), tags, filters and comparisons.
@Suite struct RefActionTests {
    let runner = GitRunner(installation: testInstallation(extraEnvironment: [
        "GIT_AUTHOR_NAME": "Test", "GIT_AUTHOR_EMAIL": "test@gitfuse.invalid",
        "GIT_COMMITTER_NAME": "Test", "GIT_COMMITTER_EMAIL": "test@gitfuse.invalid",
    ]))
    let sink = RecordingSink()

    private func run(_ action: BranchAction, in root: URL, confirm: Bool = false) async throws -> PlanRunSummary {
        let plan = BranchPlanner.plan(action, repository: "", root: root, repositoryName: "work")
        return await PlanRunner(plan: try plan.approve(confirmingDestructiveSteps: confirm), runner: runner,
                                action: sink.context("Run")).run()
    }

    /// `work` (a clone of `remote.git`) on main: a, b pushed; c, d local only. c and d each add a line to notes.txt.
    private func makeRepo() throws -> (folder: TemporaryDirectory, work: URL) {
        let folder = try TemporaryDirectory()
        let remote = folder.url.appending(path: "remote.git")
        let work = folder.url.appending(path: "work")
        _ = try rawGit(["init", "-q", "--bare", "-b", "main", remote.path], in: folder.url)
        _ = try rawGit(["init", "-q", "-b", "main", work.path], in: folder.url)
        _ = try rawGit(["remote", "add", "origin", remote.path], in: work)
        func commit(_ subject: String, _ line: String, author: String = "Teammate", date: String) throws {
            let notes = work.appending(path: "notes.txt")
            let existing = (try? String(contentsOf: notes, encoding: .utf8)) ?? ""
            try (existing + line + "\n").write(to: notes, atomically: true, encoding: .utf8)
            _ = try rawGit(["add", "notes.txt"], in: work)
            try datedGit(["-c", "user.name=\(author)", "-c", "user.email=\(author.lowercased())@gitfuse.invalid",
                          "commit", "-qm", subject], date: date, in: work)
        }
        try commit("a", "one", date: "2024-01-01T10:00:00Z")
        try commit("b: fix the login screen", "two", author: "Priya", date: "2024-02-01T10:00:00Z")
        _ = try teammateGit(["push", "-q", "-u", "origin", "main"], in: work)
        try commit("c", "three", date: "2026-01-01T10:00:00Z")
        try "other\n".write(to: work.appending(path: "other.txt"), atomically: true, encoding: .utf8)
        _ = try rawGit(["add", "other.txt"], in: work)
        _ = try rawGit(["-c", "user.name=Teammate", "-c", "user.email=mate@gitfuse.invalid", "commit", "-qm", "d"], in: work)
        return (folder, work)
    }

    /// git with fixed author and committer dates (`--since` filters by the committer date).
    private func datedGit(_ arguments: [String], date: String, in directory: URL) throws {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/git")
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.environment = testInstallation().environment.merging(["GIT_AUTHOR_DATE": date, "GIT_COMMITTER_DATE": date]) { _, new in new }
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }

    private func head(_ work: URL) throws -> String { try rawGit(["rev-parse", "HEAD"], in: work) }
    private func subject(_ work: URL, _ revision: String = "HEAD") throws -> String { try rawGit(["log", "-1", "--format=%s", revision], in: work) }

    @Test func revertsAndCherryPicksCommits() async throws {
        let (folder, work) = try makeRepo()
        _ = folder
        let b = try rawGit(["rev-parse", "HEAD~2"], in: work)
        // Reverting b (it added line two) clashes with c, which added a line right after it…
        #expect(await BranchPlanner.predict(.revert(commit: b, subject: "b", isMerge: false), repository: "", root: work, runner: runner,
                                            context: sink.context()) == .conflicts(files: 1))
        let plan = BranchPlanner.plan(.revert(commit: b, subject: "b", isMerge: false), repository: "", root: work, repositoryName: "work")
        #expect(plan.steps.map(\.arguments) == [["revert", "--no-edit", b]])
        #expect(!plan.hasDestructiveSteps)
        // …while reverting c (nothing came after it in notes.txt) is clean.
        #expect(await BranchPlanner.predict(.revert(commit: try rawGit(["rev-parse", "HEAD~1"], in: work), subject: "c", isMerge: false),
                                            repository: "", root: work, runner: runner, context: sink.context()) == .clean)
        let d = try head(work)
        #expect(try await run(.revert(commit: d, subject: "d", isMerge: false), in: work).succeeded)
        #expect(try subject(work) == "Revert \"d\"")
        #expect(!FileManager.default.fileExists(atPath: work.appending(path: "other.txt").path))

        // A merge commit is cherry-picked and reverted against its first parent.
        let merge = BranchPlanner.plan(.cherryPick(commit: d, subject: "d", isMerge: true), repository: "", root: work, repositoryName: "work")
        #expect(merge.steps[0].arguments == ["cherry-pick", "-m", "1", d])
        #expect(BranchPlanner.plan(.revert(commit: d, subject: "d", isMerge: true), repository: "", root: work, repositoryName: "work")
            .steps[0].arguments == ["revert", "--no-edit", "-m", "1", d])
        #expect(try await run(.cherryPick(commit: d, subject: "d"), in: work).succeeded)
        #expect(FileManager.default.fileExists(atPath: work.appending(path: "other.txt").path))
        #expect(await sink.records.allSatisfy { !$0.isFailure })
    }

    @Test func resetsInEveryModeAndOnlyHardIsDestructive() async throws {
        let (folder, work) = try makeRepo()
        _ = folder
        let b = try rawGit(["rev-parse", "HEAD~2"], in: work)
        for mode in ResetMode.allCases {
            let plan = BranchPlanner.plan(.reset(commit: b, label: "b", mode: mode), repository: "", root: work, repositoryName: "work")
            #expect(plan.steps.map(\.arguments) == [["reset", "--\(mode.rawValue)", b]])
            #expect(plan.hasDestructiveSteps == (mode == .hard))
            #expect(UndoPlanner.repositories(changingHeadIn: plan) == [""])
        }
        let d = try head(work)
        #expect(try await run(.reset(commit: b, label: "b", mode: .mixed), in: work).succeeded)
        #expect(try head(work) == b)
        // Nothing lost: c's and d's changes are still in the files, unstaged.
        #expect(try rawGit(["status", "--porcelain"], in: work).contains("M notes.txt"))
        #expect(try rawGit(["status", "--porcelain"], in: work).contains("?? other.txt"))
        _ = try rawGit(["reset", "-q", "--hard", d], in: work)

        #expect(try await run(.reset(commit: b, label: "b", mode: .soft), in: work).succeeded)
        #expect(try rawGit(["diff", "--cached", "--name-only"], in: work) == "notes.txt\nother.txt")
        _ = try rawGit(["reset", "-q", "--hard", d], in: work)

        try "local edit\n".write(to: work.appending(path: "mine.txt"), atomically: true, encoding: .utf8)
        #expect(try await run(.reset(commit: b, label: "b", mode: .keep), in: work).succeeded)
        #expect(try rawGit(["status", "--porcelain"], in: work) == "?? mine.txt")  // the commits' changes are gone, mine stays

        _ = try rawGit(["reset", "-q", "--hard", d], in: work)
        let hard = BranchPlanner.plan(.reset(commit: b, label: "b", mode: .hard), repository: "", root: work, repositoryName: "work")
        #expect(throws: PlanApprovalError.self) { try hard.approve() }
        #expect(try await run(.reset(commit: b, label: "b", mode: .hard), in: work, confirm: true).succeeded)
        #expect(try head(work) == b)
    }

    @Test func undoesTheLastCommitAndEditsItsMessage() async throws {
        let (folder, work) = try makeRepo()
        _ = folder
        let c = try rawGit(["rev-parse", "HEAD~1"], in: work)
        #expect(try await run(.undoCommit(subject: "d"), in: work).succeeded)
        #expect(try head(work) == c)
        #expect(try rawGit(["diff", "--cached", "--name-only"], in: work) == "other.txt")  // d's changes, staged

        // Editing the message leaves staged changes out (--only) and keeps the tree.
        let tree = try rawGit(["rev-parse", "HEAD^{tree}"], in: work)
        #expect(try await run(.editMessage(message: "c, better worded\n\nWith a body."), in: work).succeeded)
        #expect(try subject(work) == "c, better worded")
        #expect(try rawGit(["log", "-1", "--format=%b"], in: work) == "With a body.")
        #expect(try rawGit(["rev-parse", "HEAD^{tree}"], in: work) == tree)
        #expect(try rawGit(["diff", "--cached", "--name-only"], in: work) == "other.txt")
    }

    @Test func checksWhetherRewritingTouchesPushedCommits() async throws {
        let (folder, work) = try makeRepo()
        _ = folder
        func pushed(after base: String?) async -> Int? {
            await HistoryRewriteCheck.pushedCommits(after: base, repository: "", root: work, runner: runner, action: sink.context())
        }
        #expect(await pushed(after: "HEAD~1") == 0)   // undo / edit d
        #expect(await pushed(after: "HEAD~2") == 0)   // reset to b: only c and d go
        #expect(await pushed(after: "HEAD~3") == 1)   // reset to a: b is pushed
        #expect(await pushed(after: nil) == 2)

        let marks = await HistoryLoader.marks(repository: "", root: work, runner: runner, action: sink.context())
        #expect(marks.head == (try head(work)))
        #expect(marks.onHead.count == 4)
        #expect(marks.unpushed == Set([try head(work), try rawGit(["rev-parse", "HEAD~1"], in: work)]))
        #expect(await sink.records.allSatisfy { $0.commandClass == .readOnly })
    }

    @Test func pushesUpToACommitAndSavesPatches() async throws {
        let (folder, work) = try makeRepo()
        let c = try rawGit(["rev-parse", "HEAD~1"], in: work)
        let plan = BranchPlanner.plan(.pushUpTo(commit: c, remote: "origin", remoteBranch: "main"), repository: "", root: work,
                                      repositoryName: "work")
        #expect(plan.steps[0].arguments == ["push", "origin", "\(c):refs/heads/main"])
        #expect(!plan.hasDestructiveSteps)
        #expect(try await run(.pushUpTo(commit: c, remote: "origin", remoteBranch: "main"), in: work).succeeded)
        #expect(try rawGit(["rev-parse", "main"], in: folder.url.appending(path: "remote.git")) == c)

        let patches = folder.url.appending(path: "patches")
        #expect(try await run(.savePatch(commit: c, folder: patches.path), in: work).succeeded)
        let files = try FileManager.default.contentsOfDirectory(atPath: patches.path)
        #expect(files == ["0001-c.patch"])
    }

    @Test func checksOutRevisionsAndResolvesWhatWasTyped() async throws {
        let (folder, work) = try makeRepo()
        _ = folder
        let resolved = try #require(await RevisionResolver.resolve("HEAD~2", repository: "", root: work, runner: runner, action: sink.context()))
        #expect(resolved.subject == "b: fix the login screen")
        #expect(await RevisionResolver.resolve("--all", repository: "", root: work, runner: runner, action: sink.context()) == nil)
        #expect(await RevisionResolver.resolve("nope", repository: "", root: work, runner: runner, action: sink.context()) == nil)
        #expect(await sink.records.allSatisfy { $0.commandClass == .readOnly })

        #expect(try await run(.checkoutRevision(revision: resolved.hash, label: "b"), in: work).succeeded)
        #expect(try rawGit(["rev-parse", "HEAD"], in: work) == resolved.hash)
        #expect(try rawGit(["branch", "--show-current"], in: work).isEmpty)  // detached
        #expect(try await run(.create(name: "look", startPoint: resolved.hash, switchToIt: true, alsoIn: []), in: work).succeeded)
        #expect(try rawGit(["branch", "--show-current"], in: work) == "look")
    }

    @Test func renamesTracksRebasesAndDeletesRemoteBranches() async throws {
        let (folder, work) = try makeRepo()
        let remote = folder.url.appending(path: "remote.git")
        _ = try rawGit(["branch", "topic", "HEAD~3"], in: work)
        #expect(try await run(.rename(branch: "topic", to: "feature/topic"), in: work).succeeded)
        #expect(try rawGit(["branch", "--list", "feature/topic"], in: work).contains("feature/topic"))
        #expect(BranchPlanner.plan(.rename(branch: "a", to: "b"), repository: "", root: work, repositoryName: "w").hasDestructiveSteps == false)

        #expect(try await run(.setUpstream(branch: "feature/topic", upstream: "origin/main"), in: work).succeeded)
        #expect(try rawGit(["rev-parse", "--abbrev-ref", "feature/topic@{upstream}"], in: work) == "origin/main")
        #expect(try await run(.setUpstream(branch: "feature/topic", upstream: nil), in: work).succeeded)
        #expect(try rawGit(["config", "--get", "branch.feature/topic.merge"], in: work).isEmpty)

        // Checkout and rebase: topic (at a) gets a commit, then is replayed onto main.
        _ = try rawGit(["switch", "-q", "feature/topic"], in: work)
        try "t\n".write(to: work.appending(path: "topic.txt"), atomically: true, encoding: .utf8)
        _ = try rawGit(["add", "topic.txt"], in: work)
        _ = try teammateGit(["commit", "-qm", "topic work"], in: work)
        _ = try rawGit(["switch", "-q", "main"], in: work)
        #expect(await BranchPlanner.predict(.checkoutAndRebase(branch: "feature/topic", onto: "main"), repository: "", root: work,
                                            runner: runner, context: sink.context()) == .clean)
        #expect(try await run(.checkoutAndRebase(branch: "feature/topic", onto: "main"), in: work).succeeded)
        #expect(try rawGit(["branch", "--show-current"], in: work) == "feature/topic")
        #expect(try rawGit(["rev-parse", "HEAD~1"], in: work) == rawGit(["rev-parse", "main"], in: work))

        _ = try teammateGit(["push", "-q", "origin", "feature/topic"], in: work)
        let delete = BranchPlanner.plan(.deleteRemoteBranch(remote: "origin", branch: "feature/topic"), repository: "", root: work,
                                        repositoryName: "work")
        #expect(delete.steps[0].arguments == ["push", "origin", "--delete", "feature/topic"])
        #expect(delete.hasDestructiveSteps)
        #expect(try await run(.deleteRemoteBranch(remote: "origin", branch: "feature/topic"), in: work, confirm: true).succeeded)
        #expect(try rawGit(["branch", "--list", "feature/topic"], in: remote).isEmpty)
    }

    @Test func createsPushesListsAndDeletesTags() async throws {
        let (folder, work) = try makeRepo()
        let remote = folder.url.appending(path: "remote.git")
        let b = try rawGit(["rev-parse", "HEAD~2"], in: work)
        #expect(try await run(.createTag(name: "v1.0", commit: b, label: "b", message: nil, pushTo: nil), in: work).succeeded)
        let annotated = BranchPlanner.plan(.createTag(name: "v2.0", commit: "HEAD", label: "HEAD", message: "Release 2\n", pushTo: "origin"),
                                           repository: "", root: work, repositoryName: "work")
        #expect(annotated.steps.map(\.arguments) == [["tag", "-a", "v2.0", "-m", "Release 2", "HEAD"], ["push", "origin", "refs/tags/v2.0"]])
        #expect(try await run(.createTag(name: "v2.0", commit: "HEAD", label: "HEAD", message: "Release 2", pushTo: "origin"), in: work).succeeded)
        #expect(try rawGit(["tag", "--list"], in: remote) == "v2.0")

        let tags = await TagLoader.load(repository: "", root: work, runner: runner, action: sink.context())
        let v1 = try #require(tags.first { $0.name == "v1.0" })
        #expect(v1.commit == b && !v1.isAnnotated && v1.subject == "b: fix the login screen")
        let v2 = try #require(tags.first { $0.name == "v2.0" })
        #expect(v2.commit == (try head(work)) && v2.isAnnotated && v2.subject == "Release 2")

        #expect(try await run(.pushTag(name: "v1.0", remote: "origin"), in: work).succeeded)
        #expect(try await run(.deleteTag(name: "v1.0"), in: work).succeeded)
        #expect(try rawGit(["tag", "--list"], in: work) == "v2.0")
        let deleteRemote = BranchPlanner.plan(.deleteRemoteTag(name: "v1.0", remote: "origin"), repository: "", root: work, repositoryName: "w")
        #expect(deleteRemote.hasDestructiveSteps)
        #expect(try await run(.deleteRemoteTag(name: "v1.0", remote: "origin"), in: work, confirm: true).succeeded)
        #expect(try rawGit(["tag", "--list"], in: remote) == "v2.0")
    }

    @Test func filtersHistoryWithGit() async throws {
        let (folder, work) = try makeRepo()
        _ = folder
        func subjects(_ query: HistoryQuery) async throws -> [String] {
            try await HistoryLoader.load(repository: "", root: work, runner: runner, query: query, action: sink.context()).get().map(\.subject)
        }
        #expect(try await subjects(HistoryQuery()) == ["d", "c", "b: fix the login screen", "a"])
        #expect(try await subjects(HistoryQuery(author: "priya")) == ["b: fix the login screen"])
        #expect(try await subjects(HistoryQuery(text: "LOGIN")) == ["b: fix the login screen"])
        #expect(try await subjects(HistoryQuery(author: "priya", text: "nothing like this")).isEmpty)  // filters combine
        #expect(try await subjects(HistoryQuery(paths: ["other.txt"])) == ["d"])
        #expect(try await subjects(HistoryQuery(since: ISO8601DateFormatter().date(from: "2025-01-01T00:00:00Z"))).starts(with: ["d", "c"]))
        #expect(try await subjects(HistoryQuery(since: ISO8601DateFormatter().date(from: "2025-01-01T00:00:00Z"))).count == 2)
        #expect(try await subjects(HistoryQuery(revisions: .ref("origin/main"))) == ["b: fix the login screen", "a"])
        // A hash typed into the search finds that commit even though its message doesn't contain it.
        let a = try rawGit(["rev-parse", "--short=8", "HEAD~3"], in: work)
        #expect(try await subjects(HistoryQuery(text: a)) == ["a"])
        #expect(!HistoryQuery().hidesCommits && HistoryQuery(paths: ["x"]).hidesCommits)
        #expect(await sink.records.allSatisfy { $0.commandClass == .readOnly && !$0.isFailure })
    }

    @Test func comparesBranchesAndTheWorkingTree() async throws {
        let (folder, work) = try makeRepo()
        _ = folder
        let comparison = try await RefComparison.load(.revisions(base: "HEAD", other: "origin/main"), repository: "", root: work,
                                                      runner: runner, action: sink.context()).get()
        #expect(comparison.onlyInOther.isEmpty)
        #expect(comparison.onlyInBase.map(\.subject) == ["d", "c"])
        #expect(Set(comparison.files.compactMap { $0.newPath ?? $0.oldPath }) == ["notes.txt", "other.txt"])

        try "edited\n".write(to: work.appending(path: "other.txt"), atomically: true, encoding: .utf8)
        let working = try await RefComparison.load(.workingTree(revision: "HEAD"), repository: "", root: work, runner: runner,
                                                   action: sink.context()).get()
        #expect(working.files.map(\.newPath) == ["other.txt"])
        #expect(await sink.records.allSatisfy { $0.commandClass == .readOnly })
    }

    @Test func undoesResetsTheWayTheyWereMade() async throws {
        let (folder, work) = try makeRepo()
        _ = folder
        let graph = try await RepoOpener(runner: runner).assess(work, action: sink.context()).get().graph
        let d = try head(work)
        for mode in [ResetMode.mixed, .keep, .soft] {
            let plan = BranchPlanner.plan(mode == .soft ? .undoCommit(subject: "d") : .reset(commit: "HEAD~2", label: "b", mode: mode),
                                          repository: "", root: work, repositoryName: "work")
            let id = UndoPlanner.makeID() + mode.rawValue
            var point = try #require(await UndoPlanner.capture(plan: plan, id: id, title: plan.title, graph: graph, runner: runner,
                                                               action: sink.context()))
            #expect(point.repos[0].commitOnly == (mode == .soft))
            #expect(point.repos[0].undoResetMode == (mode == .mixed ? "--mixed" : nil))
            #expect(await PlanRunner(plan: try plan.approve(), runner: runner, action: sink.context()).run().succeeded)
            point = await UndoPlanner.complete(point, root: work, runner: runner, action: sink.context())
            let undo = UndoPlanner.undoPlan(point, root: work, rootName: "work")
            #expect(undo.steps.map(\.arguments) == [["reset", mode == .soft ? "--soft" : mode == .mixed ? "--mixed" : "--keep", String(d.prefix(7))]])
            #expect(await PlanRunner(plan: try undo.approve(), runner: runner, action: sink.context()).run().succeeded)
            #expect(try head(work) == d)
            #expect(try rawGit(["status", "--porcelain"], in: work).isEmpty)  // exactly as before
        }
    }

    @Test(arguments: [
        (["revert", "--no-edit", "abc"], CommandClass.historyOrRemote, false),
        (["reset", "--soft", "HEAD~1"], .historyOrRemote, false),
        (["reset", "--hard", "abc"], .historyOrRemote, true),
        (["commit", "--amend", "--only", "-m", "x"], .historyOrRemote, false),
        (["tag", "-a", "v1", "-m", "x", "abc"], .historyOrRemote, false),
        (["tag", "-d", "v1"], .historyOrRemote, false),
        (["push", "origin", "--delete", "refs/tags/v1"], .historyOrRemote, true),
        (["push", "origin", "abc:refs/heads/main"], .historyOrRemote, false),
        (["branch", "-m", "a", "b"], .historyOrRemote, false),
        (["branch", "--unset-upstream", "a"], .historyOrRemote, false),
        (["format-patch", "-1", "abc", "-o", "/tmp/x"], .historyOrRemote, false),
        (["--literal-pathspecs", "log", "--author=x", "--grep=y", "--", "a.txt"], .readOnly, false),
        (["rev-parse", "--verify", "--quiet", "--end-of-options", "x^{commit}"], .readOnly, false),
    ] as [([String], CommandClass, Bool)])
    func newCommandsAreClassified(arguments: [String], expected: CommandClass, destructive: Bool) {
        let classification = CommandClassifier.classify(arguments)
        #expect(classification.commandClass == expected)
        #expect(classification.isDestructive == destructive)
    }
}

/// New branches behave like VS Code's (no tracking unless asked), not like plain `git switch -c x origin/main`.
@Suite struct NewBranchTrackingTests {
    let runner = GitRunner(installation: testInstallation(extraEnvironment: [
        "GIT_AUTHOR_NAME": "Test", "GIT_AUTHOR_EMAIL": "test@gitfuse.invalid",
        "GIT_COMMITTER_NAME": "Test", "GIT_COMMITTER_EMAIL": "test@gitfuse.invalid",
    ]))

    @Test func newBranchesFromARemoteBranchDontTrackItUnlessAsked() async throws {
        let folder = try TemporaryDirectory()
        let remote = folder.url.appending(path: "remote.git")
        let work = folder.url.appending(path: "work")
        _ = try rawGit(["init", "-q", "--bare", "-b", "main", remote.path], in: folder.url)
        _ = try rawGit(["init", "-q", "-b", "main", work.path], in: folder.url)
        _ = try rawGit(["remote", "add", "origin", remote.path], in: work)
        _ = try teammateGit(["commit", "-q", "--allow-empty", "-m", "a"], in: work)
        _ = try teammateGit(["push", "-q", "-u", "origin", "main"], in: work)
        func run(_ action: BranchAction) async throws -> Plan {
            let plan = BranchPlanner.plan(action, repository: "", root: work, repositoryName: "work")
            #expect(await PlanRunner(plan: try plan.approve(), runner: runner, action: RecordingSink().context()).run().succeeded)
            return plan
        }
        func upstream(_ branch: String) throws -> String { try rawGit(["for-each-ref", "--format=%(upstream:short)", "refs/heads/\(branch)"], in: work) }

        let plain = try await run(.create(name: "feat/change", startPoint: "origin/main", switchToIt: true, alsoIn: []))
        #expect(plain.steps[0].arguments == ["switch", "-c", "feat/change", "--no-track", "origin/main"])
        #expect(try upstream("feat/change").isEmpty)   // no ↑/↓ against origin/main

        let tracked = try await run(.create(name: "follow", startPoint: "origin/main", switchToIt: false, alsoIn: [], track: true))
        #expect(tracked.steps[0].arguments == ["branch", "follow", "--track", "origin/main"])
        #expect(try upstream("follow") == "origin/main")

        let fromHead = try await run(.create(name: "here", startPoint: nil, switchToIt: false, alsoIn: []))
        #expect(fromHead.steps[0].arguments == ["branch", "here"])
        // Checking out a remote branch as a local one of the same name still tracks it, as in every client.
        #expect(BranchPlanner.plan(.checkoutRemote(remoteBranch: "origin/main", localName: "main"), repository: "", root: work,
                                   repositoryName: "work").steps[0].arguments == ["switch", "-c", "main", "--track", "origin/main"])
    }
}
