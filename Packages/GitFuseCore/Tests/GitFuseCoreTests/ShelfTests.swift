import Foundation
import Testing
@testable import GitFuseCore

@Suite struct ShelfTests {
    let runner = GitRunner(installation: testInstallation(extraEnvironment: [
        "GIT_AUTHOR_NAME": "Test", "GIT_AUTHOR_EMAIL": "test@gitfuse.invalid",
        "GIT_COMMITTER_NAME": "Test", "GIT_COMMITTER_EMAIL": "test@gitfuse.invalid",
    ]))
    let sink = RecordingSink()

    private func run(_ plan: Plan) async throws -> PlanRunSummary {
        await PlanRunner(plan: try plan.approve(), runner: runner, action: sink.context("Run")).run()
    }

    private func write(_ text: String, _ path: String, in url: URL) throws {
        let file = url.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
    }

    private func read(_ path: String, in url: URL) -> String? {
        try? String(contentsOf: url.appending(path: path), encoding: .utf8)
    }

    /// a.txt, b.txt and "dir/sp ace.txt" committed; then a.txt edited (and staged), b.txt edited, new.txt added,
    /// "dir/sp ace.txt" deleted.
    private func repo() throws -> TemporaryDirectory {
        let folder = try TemporaryDirectory()
        let url = folder.url
        _ = try rawGit(["init", "-q", "-b", "main"], in: url)
        try write("one\ntwo\n", "a.txt", in: url)
        try write("keep\n", "b.txt", in: url)
        try write("gone\n", "dir/sp ace.txt", in: url)
        _ = try teammateGit(["add", "-A"], in: url)
        _ = try teammateGit(["commit", "-qm", "first"], in: url)
        try write("one\nTWO\n", "a.txt", in: url)
        _ = try teammateGit(["add", "a.txt"], in: url)
        try write("one\nTWO\nthree\n", "a.txt", in: url)
        try write("keep\nedited\n", "b.txt", in: url)
        try write("brand new\n", "new.txt", in: url)
        try FileManager.default.removeItem(at: url.appending(path: "dir/sp ace.txt"))
        return folder
    }

    private func status(_ url: URL) throws -> String {
        try rawGit(["status", "--porcelain"], in: url).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @Test func shelvesSomeFilesAndBringsThemBack() async throws {
        let repo = try repo()
        let shelves = try TemporaryDirectory()
        let store = ShelfStore(directory: shelves.url.appending(path: "Application Support/shelves"))
        let (shelf, plan) = Shelver.shelve([Shelver.Item(repository: "", paths: ["a.txt", "new.txt", "dir/sp ace.txt"], files: 3)],
                                           name: "WIP", store: store, root: repo.url, rootName: "repo")
        #expect(!plan.hasDestructiveSteps)
        try store.prepare(shelf.id)
        let summary = try await run(plan)
        #expect(summary.succeeded)
        let done = try #require(Shelver.completed(shelf, plan: plan, summary: summary))
        try store.save(done)

        // The shelved files are back at the last commit; b.txt (not shelved) keeps its edit.
        #expect(read("a.txt", in: repo.url) == "one\ntwo\n")
        #expect(read("new.txt", in: repo.url) == nil)
        #expect(read("dir/sp ace.txt", in: repo.url) == "gone\n")
        #expect(try status(repo.url) == "M b.txt")

        let listed = store.list()
        #expect(listed.map(\.name) == ["WIP"] && listed[0].fileCount == 3)
        let files = try #require(store.files(listed[0], listed[0].parts[0]))
        #expect(Set(files.compactMap { $0.newPath ?? $0.oldPath }) == ["a.txt", "new.txt", "dir/sp ace.txt"])

        // Unshelve: everything comes back (unstaged), next to the edit made meanwhile.
        #expect(try await run(Shelver.unshelve(listed[0], store: store, root: repo.url, rootName: "repo")).succeeded)
        #expect(read("a.txt", in: repo.url) == "one\nTWO\nthree\n")
        #expect(read("new.txt", in: repo.url) == "brand new\n")
        #expect(read("dir/sp ace.txt", in: repo.url) == nil)
        #expect(read("b.txt", in: repo.url) == "keep\nedited\n")

        try store.delete(listed[0])
        #expect(store.list().isEmpty)
    }

    @Test func unshelvingOntoChangedFilesChangesNothingUnlessMerged() async throws {
        let repo = try repo()
        let shelves = try TemporaryDirectory()
        let store = ShelfStore(directory: shelves.url)
        let (shelf, plan) = Shelver.shelve([Shelver.Item(repository: "", paths: ["a.txt"], files: 1)], name: "A",
                                           store: store, root: repo.url, rootName: "repo")
        try store.prepare(shelf.id)
        #expect(try await run(plan).succeeded)
        // The same line changes in a commit made meanwhile.
        try write("one\nother\n", "a.txt", in: repo.url)
        _ = try teammateGit(["commit", "-qm", "other", "a.txt"], in: repo.url)

        #expect(try await !run(Shelver.unshelve(shelf, store: store, root: repo.url, rootName: "repo")).succeeded)
        #expect(read("a.txt", in: repo.url) == "one\nother\n")

        _ = try await run(Shelver.unshelve(shelf, threeWay: true, store: store, root: repo.url, rootName: "repo"))
        #expect(read("a.txt", in: repo.url)?.contains("<<<<<<<") == true)
    }

    @Test func aStoppedShelveKeepsTheRepositoriesThatFinished() async throws {
        let repo = try repo()
        let shelves = try TemporaryDirectory()
        let store = ShelfStore(directory: shelves.url)
        let (shelf, plan) = Shelver.shelve([Shelver.Item(repository: "", paths: ["b.txt"], files: 1),
                                            Shelver.Item(repository: "missing", paths: ["x"], files: 1)],
                                           name: "Two", store: store, root: repo.url, rootName: "repo")
        try store.prepare(shelf.id)
        let summary = try await run(plan)
        #expect(!summary.succeeded)
        let done = try #require(Shelver.completed(shelf, plan: plan, summary: summary))
        #expect(done.parts.map(\.repository) == [""])
        #expect(read("b.txt", in: repo.url) == "keep\n")
    }

    @Test func showsWhatAStashHolds() async throws {
        let repo = try repo()
        #expect(try await run(Stasher.stashPlan([""], message: "wip", includeUntracked: true, root: repo.url, rootName: "repo")).succeeded)
        let entry = try #require(await Stasher.list(repository: "", root: repo.url, runner: runner, action: sink.context()).first)
        let files = try #require(await Stasher.files(of: entry, repository: "", root: repo.url, runner: runner, action: sink.context()))
        let paths = files.compactMap { $0.newPath ?? $0.oldPath }
        #expect(Set(paths) == ["a.txt", "b.txt", "new.txt", "dir/sp ace.txt"], "\(paths)")
    }
}
