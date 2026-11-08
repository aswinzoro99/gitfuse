import Foundation
import Testing
@testable import GitFuseCore

@Suite struct InteractiveRebaseTests {
    let runner = GitRunner(installation: testInstallation(extraEnvironment: [
        "GIT_AUTHOR_NAME": "Test", "GIT_AUTHOR_EMAIL": "test@gitfuse.invalid",
        "GIT_COMMITTER_NAME": "Test", "GIT_COMMITTER_EMAIL": "test@gitfuse.invalid",
    ]))
    let sink = RecordingSink()

    /// `work` on main: a is pushed; b, c, d, e aren't. Each commit adds its own file, so any order applies cleanly.
    private func makeRepo(pushFirst: Bool = true) throws -> (folder: TemporaryDirectory, work: URL) {
        let folder = try TemporaryDirectory()
        let work = folder.url.appending(path: "work")
        _ = try rawGit(["init", "-q", "-b", "main", work.path], in: folder.url)
        func commit(_ name: String, body: String? = nil) throws {
            try "\(name)\n".write(to: work.appending(path: "\(name).txt"), atomically: true, encoding: .utf8)
            _ = try rawGit(["add", "\(name).txt"], in: work)
            _ = try teammateGit(["commit", "-qm", name] + (body.map { ["-m", $0] } ?? []), in: work)
        }
        try commit("a")
        if pushFirst {
            let remote = folder.url.appending(path: "remote.git")
            _ = try rawGit(["init", "-q", "--bare", "-b", "main", remote.path], in: folder.url)
            _ = try rawGit(["remote", "add", "origin", remote.path], in: work)
            _ = try teammateGit(["push", "-q", "-u", "origin", "main"], in: work)
        }
        try commit("b", body: "Why b.")
        try commit("c")
        try commit("d")
        try commit("e")
        return (folder, work)
    }

    private func load(_ revision: String, _ work: URL) async throws -> Result<InteractiveRebase.Range, InteractiveRebase.LoadError> {
        let hash = try rawGit(["rev-parse", revision], in: work)
        return await InteractiveRebase.load(from: hash, repository: "", root: work, runner: runner, action: sink.context())
    }

    private func run(_ items: [InteractiveRebase.Item], _ range: InteractiveRebase.Range, _ folder: TemporaryDirectory,
                     _ work: URL) async throws -> (summary: PlanRunSummary, todo: String, plan: Plan) {
        let (plan, todo) = try InteractiveRebase.plan(items, base: range.base, original: range.items, repository: "", root: work,
                                                      repositoryName: "work", branch: "main",
                                                      folder: folder.url.appending(path: "rebase-\(UUID().uuidString.prefix(6))"))
        let summary = await PlanRunner(plan: try plan.approve(), runner: runner, action: sink.context("Rebase")).run()
        return (summary, todo, plan)
    }

    private func subjects(_ work: URL) throws -> [String] {
        try rawGit(["log", "--format=%s"], in: work).split(separator: "\n").map(String.init)
    }

    @Test func loadsOnlyUnpushedCommitsWithoutMerges() async throws {
        let (folder, work) = try makeRepo()
        _ = folder
        let range = try await load("HEAD~3", work).get()
        #expect(range.base == (try rawGit(["rev-parse", "HEAD~4"], in: work)))
        #expect(range.items.map(\.subject) == ["b", "c", "d", "e"])
        #expect(range.items[0].message == "b\n\nWhy b.")
        #expect(try await load("HEAD~4", work) == .failure(.pushed(1)))
        #expect(await sink.records.allSatisfy { $0.commandClass == .readOnly })

        _ = try rawGit(["switch", "-q", "-c", "side", "HEAD~1"], in: work)
        try "x\n".write(to: work.appending(path: "x.txt"), atomically: true, encoding: .utf8)
        _ = try rawGit(["add", "x.txt"], in: work)
        _ = try teammateGit(["commit", "-qm", "x"], in: work)
        _ = try rawGit(["switch", "-q", "main"], in: work)
        _ = try teammateGit(["merge", "-q", "--no-ff", "-m", "merge side", "side"], in: work)
        #expect(try await load("HEAD~4", work) == .failure(.containsMerge))
        _ = try rawGit(["switch", "-q", "-c", "lonely", "HEAD~2"], in: work)
        try "y\n".write(to: work.appending(path: "y.txt"), atomically: true, encoding: .utf8)
        _ = try rawGit(["add", "y.txt"], in: work)
        _ = try teammateGit(["commit", "-qm", "y"], in: work)
        _ = try rawGit(["switch", "-q", "main"], in: work)
        #expect(try await load("lonely", work) == .failure(.notOnCurrentBranch))
    }

    @Test func squashesFixesUpAndRewordsInOneGo() async throws {
        let (folder, work) = try makeRepo()
        let range = try await load("HEAD~3", work).get()
        var items = range.items
        items[1].action = .squash                               // c into b
        items[0].newMessage = "b and c together\n\nOne change."  // the combined commit's message
        items[3].action = .fixup                                // e into d, keeping d's message
        #expect(InteractiveRebase.problems(items).isEmpty)
        #expect(InteractiveRebase.summary(items, original: range.items) == "2 combined into older commits, 1 new message")
        let tree = try rawGit(["rev-parse", "HEAD^{tree}"], in: work)

        let (summary, todo, plan) = try await run(items, range, folder, work)
        #expect(summary.succeeded)
        let lines = todo.split(separator: "\n").map(String.init)
        #expect(lines.map { $0.split(separator: " ").first.map(String.init) ?? "" } == ["pick", "squash", "exec", "pick", "fixup"])
        #expect(lines[2].hasPrefix("exec git commit --amend --only --quiet --cleanup=strip -F "))
        #expect(plan.steps[0].arguments == ["rebase", "--interactive", range.base!])
        #expect(plan.steps[0].environment["GIT_EDITOR"] == "true")
        #expect(plan.steps[0].environment["GIT_SEQUENCE_EDITOR"]?.hasPrefix("cp ") == true)
        #expect(!plan.hasDestructiveSteps)
        #expect(UndoPlanner.repositories(changingHeadIn: plan) == [""])

        #expect(try subjects(work) == ["d", "b and c together", "a"])
        #expect(try rawGit(["log", "-1", "--format=%B", "HEAD~1"], in: work) == "b and c together\n\nOne change.")
        #expect(try rawGit(["rev-parse", "HEAD^{tree}"], in: work) == tree)  // same files, fewer commits
    }

    @Test func dropsReordersAndRewordsAnOlderCommit() async throws {
        let (folder, work) = try makeRepo()
        let range = try await load("HEAD~3", work).get()

        var dropped = range.items
        dropped[1].action = .drop
        #expect(try await run(dropped, range, folder, work).summary.succeeded)
        #expect(try subjects(work) == ["e", "d", "b", "a"])
        #expect(!FileManager.default.fileExists(atPath: work.appending(path: "c.txt").path))

        let again = try await load("HEAD~2", work).get()   // b, d, e
        var reordered = again.items
        reordered.swapAt(0, 2)                                // e, d, b (oldest first)
        reordered[1].newMessage = "d, said better"
        #expect(InteractiveRebase.summary(reordered, original: again.items) == "1 new message, order changed")
        #expect(try await run(reordered, again, folder, work).summary.succeeded)
        #expect(try subjects(work) == ["b", "d, said better", "e", "a"])
        #expect(try rawGit(["status", "--porcelain"], in: work).isEmpty)
    }

    @Test func rebasesFromTheFirstCommitWithRoot() async throws {
        let (folder, work) = try makeRepo(pushFirst: false)
        let range = try await load("HEAD~4", work).get()
        #expect(range.base == nil)
        #expect(range.items.count == 5)
        var items = range.items
        items[1].action = .fixup   // b into a
        let (summary, _, plan) = try await run(items, range, folder, work)
        #expect(plan.steps[0].arguments == ["rebase", "--interactive", "--root"])
        #expect(summary.succeeded)
        #expect(try subjects(work) == ["e", "d", "c", "a"])
    }

    @Test func refusesListsThatCantRun() {
        func item(_ name: String, _ action: InteractiveRebase.Action) -> InteractiveRebase.Item {
            InteractiveRebase.Item(hash: String(repeating: name, count: 40), subject: name, message: name, author: "A", date: .now, action: action)
        }
        #expect(InteractiveRebase.problems([item("a", .squash), item("b", .pick)]).count == 1)
        #expect(InteractiveRebase.problems([item("a", .drop), item("b", .fixup)]).count == 1)
        #expect(InteractiveRebase.problems([item("a", .drop), item("b", .drop)]).count == 1)
        var empty = item("a", .pick)
        empty.newMessage = "  "
        #expect(InteractiveRebase.problems([empty]).count == 1)
        #expect(InteractiveRebase.problems([item("a", .pick), item("b", .squash), item("c", .drop), item("d", .fixup)]).isEmpty)

        // A dropped commit inside a group doesn't end it: the new message is applied after the last fixup.
        var head = item("a", .pick)
        head.newMessage = "new"
        let todo = InteractiveRebase.todo([head, item("b", .drop), item("c", .fixup)], messageFiles: [head.hash: URL(filePath: "/tmp/m s.txt")])
        #expect(todo.split(separator: "\n").map { String($0.prefix(5)) } == ["pick ", "drop ", "fixup", "exec "])
        #expect(todo.contains("-F '/tmp/m s.txt'"))
        let items = [head, item("b", .squash), item("c", .fixup)]
        #expect(InteractiveRebase.groupHead(of: items[2], in: items)?.id == head.id)
        #expect(InteractiveRebase.resultingMessage(of: head, in: items) == "new")
        head.newMessage = nil
        #expect(InteractiveRebase.resultingMessage(of: head, in: [head, item("b", .squash), item("c", .fixup)]) == "a\n\nb")
    }

    @Test func undoesARebase() async throws {
        let (folder, work) = try makeRepo()
        let before = try rawGit(["rev-parse", "HEAD"], in: work)
        let range = try await load("HEAD~3", work).get()
        var items = range.items
        items[2].action = .drop
        let (plan, _) = try InteractiveRebase.plan(items, base: range.base, original: range.items, repository: "", root: work,
                                                   repositoryName: "work", branch: "main", folder: folder.url.appending(path: "r"))
        let graph = try await RepoOpener(runner: runner).assess(work, action: sink.context()).get().graph
        var point = try #require(await UndoPlanner.capture(plan: plan, id: "t1", title: plan.title, graph: graph, runner: runner,
                                                           action: sink.context()))
        #expect(await PlanRunner(plan: try plan.approve(), runner: runner, action: sink.context()).run().succeeded)
        point = await UndoPlanner.complete(point, root: work, runner: runner, action: sink.context())
        let undo = UndoPlanner.undoPlan(point, root: work, rootName: "work")
        #expect(undo.steps.map(\.arguments) == [["reset", "--keep", String(before.prefix(7))]])
        #expect(await PlanRunner(plan: try undo.approve(), runner: runner, action: sink.context()).run().succeeded)
        #expect(try rawGit(["rev-parse", "HEAD"], in: work) == before)
    }
}
