import Foundation
import Testing
@testable import GitFuseCore

@Suite struct PullRequestTests {
    let sink = RecordingSink()

    // MARK: Remote URLs

    @Test(arguments: [
        ("git@github.com:acme/app.git", "acme/app"),
        ("git@github.com:acme/app", "acme/app"),
        ("https://github.com/acme/app.git", "acme/app"),
        ("https://github.com/acme/app/", "acme/app"),
        ("https://user@github.com/acme/my.app.git", "acme/my.app"),
        ("ssh://git@github.com/acme/app.git", "acme/app"),
        ("ssh://git@ssh.github.com:443/acme/app.git", "acme/app"),
        ("git@GitHub.com:acme/app.git\n", "acme/app"),
    ])
    func readsGitHubRemotes(url: String, slug: String) {
        #expect(GitHubRepository(remoteURL: url)?.slug == slug)
    }

    @Test(arguments: [
        "git@gitlab.com:acme/app.git", "https://bitbucket.org/acme/app.git", "/Users/me/remotes/app.git",
        "../remotes/app.git", "https://github.com/acme", "https://github.com/acme/app/extra", "", "github-work:acme/app.git",
    ])
    func refusesOtherRemotes(url: String) {
        #expect(GitHubRepository(remoteURL: url) == nil)
    }

    // MARK: Decoding gh's JSON

    static let listJSON = """
    [
      {"author":{"id":"U_1","is_bot":false,"login":"asha","name":"Asha"},"baseRefName":"main","headRefName":"feature/login",
       "isCrossRepository":false,"isDraft":false,"number":42,"reviewDecision":"APPROVED","state":"OPEN",
       "statusCheckRollup":[
         {"__typename":"CheckRun","name":"build","workflowName":"CI","status":"COMPLETED","conclusion":"FAILURE"},
         {"__typename":"CheckRun","name":"build","workflowName":"CI","status":"COMPLETED","conclusion":"SUCCESS"},
         {"__typename":"StatusContext","context":"ci/legacy","state":"SUCCESS"}],
       "title":"Add login","updatedAt":"2026-11-10T09:12:33Z","url":"https://github.com/acme/app/pull/42"},
      {"author":{"login":"guest"},"baseRefName":"main","headRefName":"patch-1","isCrossRepository":true,"isDraft":true,
       "number":7,"reviewDecision":"","state":"OPEN",
       "statusCheckRollup":[{"__typename":"CheckRun","name":"build","status":"IN_PROGRESS","conclusion":""}],
       "title":"Fix typo","updatedAt":"2026-11-09T18:00:00Z","url":"https://github.com/acme/app/pull/7"},
      {"author":{"login":"asha"},"baseRefName":"main","headRefName":"old","isCrossRepository":false,"isDraft":false,
       "number":3,"reviewDecision":"CHANGES_REQUESTED","state":"MERGED","statusCheckRollup":null,
       "title":"Old one","updatedAt":"2026-10-01T00:00:00Z","url":"https://github.com/acme/app/pull/3"}
    ]
    """

    @Test func decodesTheList() throws {
        let list = try PullRequests.decodeList(Data(Self.listJSON.utf8))
        #expect(list.map(\.number) == [42, 7, 3])
        let first = list[0]
        #expect(first.title == "Add login")
        #expect(first.author == "asha")
        #expect(first.headBranch == "feature/login")
        #expect(first.baseBranch == "main")
        #expect(first.review == .approved)
        // The re-run of "build" passed, so the earlier failure doesn't count.
        #expect(first.checks == .passing)
        #expect(first.localBranch == "feature/login")
        #expect(first.url?.absoluteString == "https://github.com/acme/app/pull/42")
        #expect(first.updatedAt == ISO8601DateFormatter().date(from: "2026-11-10T09:12:33Z"))

        #expect(list[1].isDraft)
        #expect(list[1].isFromFork)
        #expect(list[1].review == nil)
        #expect(list[1].checks == .pending)
        #expect(list[1].localBranch == "pr/7")

        #expect(list[2].state == .merged)
        #expect(list[2].review == .changesRequested)
        #expect(list[2].checks == PullRequest.Checks.none)
    }

    @Test func sameJobNameInAnotherWorkflowIsAnotherCheck() throws {
        let json = """
        {"statusCheckRollup":[{"__typename":"CheckRun","name":"build","workflowName":"CI","status":"COMPLETED","conclusion":"FAILURE"},
                              {"__typename":"CheckRun","name":"build","workflowName":"Release","status":"COMPLETED","conclusion":"SUCCESS"}]}
        """
        let details = try PullRequests.decodeDetails(Data(json.utf8))
        #expect(details.checks.map(\.name) == ["CI / build", "Release / build"])
        #expect(details.checks.map(\.state) == [.failing, .passing])
        let rollup = try JSONDecoder().decode([String: [PullRequests.RollupItem]].self, from: Data(json.utf8))["statusCheckRollup"]!
        #expect(PullRequests.summary(rollup) == .failing)
    }

    @Test func onlyReadOnlyToolCommandsRunDirectly() async throws {
        let gh = try fakeGH(stdout: "[]")
        let folder = try TemporaryDirectory()
        let result = await runner(gh: gh).runNetworkTool(ToolCommand(program: "gh", arguments: ["pr", "merge", "42"]), in: folder.url,
                                                         repository: "app", action: sink.context())
        #expect(!result.succeeded)
        #expect(!FileManager.default.fileExists(atPath: gh.url.appending(path: "args").path))
    }

    @Test func decodesDetails() throws {
        let json = """
        {"additions":12,"deletions":3,"body":"Adds the **login** screen.",
         "commits":[{"authoredDate":"2026-11-08T10:00:00Z","committedDate":"2026-11-08T10:05:00Z",
                     "authors":[{"email":"a@x.invalid","id":"U_1","login":"asha","name":"Asha R"}],
                     "messageBody":"","messageHeadline":"Add login form","oid":"1111111111111111111111111111111111111111"},
                    {"authors":[{"login":"asha","name":""}],"messageHeadline":"Fix review notes",
                     "oid":"2222222222222222222222222222222222222222"}],
         "files":[{"path":"lib/login.dart","additions":10,"deletions":1},{"path":"lib/sp ace.dart","additions":2,"deletions":2}],
         "statusCheckRollup":[{"__typename":"CheckRun","name":"test","status":"COMPLETED","conclusion":"TIMED_OUT"},
                              {"__typename":"StatusContext","context":"ci/legacy","state":"PENDING"}]}
        """
        let details = try PullRequests.decodeDetails(Data(json.utf8))
        #expect(details.body == "Adds the **login** screen.")
        #expect(details.additions == 12)
        #expect(details.deletions == 3)
        #expect(details.commits.map(\.subject) == ["Add login form", "Fix review notes"])
        #expect(details.commits.map(\.author) == ["Asha R", "asha"])
        #expect(details.commits[0].date == ISO8601DateFormatter().date(from: "2026-11-08T10:05:00Z"))
        #expect(details.commits[1].date == nil)
        #expect(details.files.map(\.path) == ["lib/login.dart", "lib/sp ace.dart"])
        #expect(details.checks.map(\.name) == ["test", "ci/legacy"])
        #expect(details.checks.map(\.state) == [.failing, .pending])
    }

    @Test func commandsAreReadOnlyAndNameTheRepository() {
        let repo = GitHubRepository(owner: "acme", name: "app")
        #expect(PullRequests.listCommand(.mine, in: repo).commandLine
            == "gh pr list --repo acme/app --state open --author @me --limit 100 --json \(PullRequests.listFields)")
        #expect(PullRequests.detailsCommand(42, in: repo).commandLine
            == "gh pr view 42 --repo acme/app --json \(PullRequests.detailFields)")
    }

    // MARK: Running gh (a stand-in script)

    /// A folder with an executable `gh` that prints `stdout`, `stderr` and exits with `code`.
    private func fakeGH(stdout: String = "", stderr: String = "", exit code: Int = 0) throws -> TemporaryDirectory {
        let folder = try TemporaryDirectory()
        try stdout.write(to: folder.url.appending(path: "out"), atomically: true, encoding: .utf8)
        try stderr.write(to: folder.url.appending(path: "err"), atomically: true, encoding: .utf8)
        let script = "#!/bin/sh\necho \"$@\" > \"$(dirname \"$0\")/args\"\ncat \"$(dirname \"$0\")/out\"\ncat \"$(dirname \"$0\")/err\" >&2\nexit \(code)\n"
        let file = folder.url.appending(path: "gh")
        try script.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return folder
    }

    private func runner(gh folder: TemporaryDirectory? = nil) -> GitRunner {
        GitRunner(installation: testInstallation(extraEnvironment: [
            "PATH": (folder.map { "\($0.url.path):" } ?? "") + "/usr/bin:/bin:/usr/sbin:/sbin",
        ]))
    }

    private func repo(remote url: String?) throws -> TemporaryDirectory {
        let folder = try TemporaryDirectory()
        _ = try rawGit(["init", "-q", "-b", "main"], in: folder.url)
        if let url { _ = try rawGit(["remote", "add", "origin", url], in: folder.url) }
        return folder
    }

    @Test func findsWhereToAsk() async throws {
        let gh = try fakeGH()
        let github = try repo(remote: "git@github.com:acme/app.git")
        let expected = GitHubRepository(owner: "acme", name: "app")
        #expect(await PullRequests.source(repository: "", root: github.url, runner: runner(gh: gh), action: sink.context())
            == .ready(repository: expected, remote: "origin"))
        #expect(await PullRequests.source(repository: "", root: github.url, runner: runner(), action: sink.context())
            == .ghMissing(repository: expected))

        let local = try repo(remote: "/tmp/somewhere/app.git")
        #expect(await PullRequests.source(repository: "", root: local.url, runner: runner(gh: gh), action: sink.context())
            == .notGitHub(remote: "origin", url: "/tmp/somewhere/app.git"))

        #expect(await PullRequests.source(repository: "", root: gh.url, runner: runner(gh: gh), action: sink.context())
            .isUnreadable)

        let none = try repo(remote: nil)
        #expect(await PullRequests.source(repository: "", root: none.url, runner: runner(gh: gh), action: sink.context())
            == .noRemote)
    }

    @Test func listsThroughGHAndRecordsTheCommand() async throws {
        let gh = try fakeGH(stdout: Self.listJSON)
        let folder = try TemporaryDirectory()
        let result = await PullRequests.list(.open, in: GitHubRepository(owner: "acme", name: "app"), directory: folder.url,
                                             repositoryLabel: "app", runner: runner(gh: gh), action: sink.context("Pull requests"))
        #expect(try result.get().count == 3)
        let args = try String(contentsOf: gh.url.appending(path: "args"), encoding: .utf8)
        #expect(args.hasPrefix("pr list --repo acme/app --state open --limit 100 --json "))

        let record = try #require(await sink.records.last)
        #expect(record.commandLine.hasPrefix("gh pr list --repo acme/app"))
        #expect(record.commandClass == .network)
        #expect(record.environment["GH_PROMPT_DISABLED"] == "1")
        #expect(!record.isFailure)
    }

    @Test func tellsSignedOutFromOtherFailures() async throws {
        let repo = GitHubRepository(owner: "acme", name: "app")
        let folder = try TemporaryDirectory()
        func list(_ gh: TemporaryDirectory?) async -> Result<[PullRequest], PullRequestError> {
            await PullRequests.list(.open, in: repo, directory: folder.url, repositoryLabel: "app", runner: runner(gh: gh),
                                    action: sink.context())
        }
        #expect(await list(try fakeGH(stderr: "To get started with GitHub CLI, please run:  gh auth login\n", exit: 4)) == .failure(.signedOut))
        #expect(await list(try fakeGH(stderr: "GraphQL: Could not resolve to a Repository\n", exit: 1))
            == .failure(.failed("GraphQL: Could not resolve to a Repository")))
        guard case .failure(.failed(let unreadable)) = await list(try fakeGH(stdout: "not json")) else {
            Issue.record("expected a failure for unreadable output")
            return
        }
        #expect(unreadable.contains("couldn't read gh's answer"))
        guard case .failure(.failed(let missing)) = await list(nil) else {
            Issue.record("expected a failure without gh")
            return
        }
        #expect(missing.contains("wasn't found"))
    }

    // MARK: Checkout

    private func pullRequest(_ number: Int, head: String, fork: Bool) -> PullRequest {
        PullRequest(number: number, title: "t", author: "a", headBranch: head, baseBranch: "main", isDraft: false, state: .open,
                    review: nil, checks: .none, isFromFork: fork, updatedAt: .now, url: nil)
    }

    private func lines(_ plan: Plan) -> [String] { plan.steps.map(\.commandLine) }

    @Test func checkoutPlansSpellOutPlainGit() {
        let root = URL(filePath: "/tmp/app")
        let own = pullRequest(42, head: "feature/login", fork: false)
        #expect(lines(PullRequests.checkoutPlan(own, remote: "origin", currentBranch: "main", localBranchExists: false, repository: "libs/core", root: root))
            == ["git -C libs/core fetch origin +refs/heads/feature/login:refs/remotes/origin/feature/login",
                "git -C libs/core switch -c feature/login --track origin/feature/login"])
        #expect(lines(PullRequests.checkoutPlan(own, remote: "origin", currentBranch: "main", localBranchExists: true, repository: "", root: root))
            == ["git fetch origin +refs/heads/feature/login:refs/remotes/origin/feature/login", "git switch feature/login", "git merge --ff-only origin/feature/login"])
        #expect(lines(PullRequests.checkoutPlan(own, remote: "origin", currentBranch: "feature/login", localBranchExists: true, repository: "", root: root))
            == ["git fetch origin +refs/heads/feature/login:refs/remotes/origin/feature/login", "git merge --ff-only origin/feature/login"])

        let fork = pullRequest(7, head: "patch-1", fork: true)
        #expect(lines(PullRequests.checkoutPlan(fork, remote: "upstream", currentBranch: "main", localBranchExists: false, repository: "", root: root))
            == ["git fetch upstream refs/pull/7/head:pr/7", "git switch pr/7"])
        #expect(lines(PullRequests.checkoutPlan(fork, remote: "origin", currentBranch: "pr/7", localBranchExists: true, repository: "", root: root))
            == ["git fetch origin refs/pull/7/head", "git merge --ff-only FETCH_HEAD"])
        let plan = PullRequests.checkoutPlan(fork, remote: "origin", currentBranch: nil, localBranchExists: false, repository: "", root: root)
        #expect(!plan.hasDestructiveSteps)
        #expect(plan.title == "Check out pull request #7")
    }

    /// A bare "GitHub" with `main`, a branch `feature/login` one commit ahead, and a fork's pull request under
    /// refs/pull/7/head; plus a clone of it on `main`.
    private func remoteAndClone() throws -> (folder: TemporaryDirectory, clone: URL, seed: URL) {
        let folder = try TemporaryDirectory()
        let remote = folder.url.appending(path: "remote.git"), seed = folder.url.appending(path: "seed")
        let clone = folder.url.appending(path: "clone")
        _ = try rawGit(["init", "-q", "--bare", "-b", "main", remote.path], in: folder.url)
        _ = try rawGit(["init", "-q", "-b", "main", seed.path], in: folder.url)
        func commit(_ text: String) throws {
            try text.write(to: seed.appending(path: "file.txt"), atomically: true, encoding: .utf8)
            _ = try teammateGit(["add", "-A"], in: seed)
            _ = try teammateGit(["commit", "-qm", text], in: seed)
        }
        try commit("base")
        _ = try teammateGit(["remote", "add", "origin", remote.path], in: seed)
        _ = try teammateGit(["push", "-q", "origin", "main"], in: seed)
        _ = try teammateGit(["switch", "-qc", "feature/login"], in: seed)
        try commit("login")
        _ = try teammateGit(["push", "-q", "origin", "feature/login"], in: seed)
        _ = try teammateGit(["switch", "-qc", "fork-work", "main"], in: seed)
        try commit("typo")
        _ = try teammateGit(["push", "-q", "origin", "fork-work:refs/pull/7/head"], in: seed)
        _ = try teammateGit(["clone", "-q", remote.path, clone.path], in: folder.url)
        return (folder, clone, seed)
    }

    private func run(_ plan: Plan, _ runner: GitRunner) async throws -> PlanRunSummary {
        await PlanRunner(plan: try plan.approve(), runner: runner, action: sink.context("Run")).run()
    }

    private func head(_ url: URL) throws -> (branch: String, subject: String) {
        (try rawGit(["branch", "--show-current"], in: url).trimmingCharacters(in: .whitespacesAndNewlines),
         try rawGit(["log", "-1", "--format=%s"], in: url).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    @Test func checksOutABranchOfTheRepositoryAndFollowsNewCommits() async throws {
        let (folder, clone, seed) = try remoteAndClone()
        _ = folder
        let runner = runner()
        let own = pullRequest(42, head: "feature/login", fork: false)
        #expect(await PullRequests.localBranchExists("feature/login", repository: "", root: clone, runner: runner, action: sink.context()) == false)
        var plan = PullRequests.checkoutPlan(own, remote: "origin", currentBranch: "main", localBranchExists: false, repository: "", root: clone)
        #expect(try await run(plan, runner).succeeded)
        #expect(try head(clone) == ("feature/login", "login"))
        #expect(try rawGit(["rev-parse", "--abbrev-ref", "@{upstream}"], in: clone).contains("origin/feature/login"))
        #expect(await PullRequests.localBranchExists("feature/login", repository: "", root: clone, runner: runner, action: sink.context()))

        // The author pushes another commit; checking out again (from main) brings it.
        _ = try teammateGit(["switch", "-q", "feature/login"], in: seed)
        try "more".write(to: seed.appending(path: "file.txt"), atomically: true, encoding: .utf8)
        _ = try teammateGit(["commit", "-qam", "more"], in: seed)
        _ = try teammateGit(["push", "-q", "origin", "feature/login"], in: seed)
        _ = try rawGit(["switch", "-q", "main"], in: clone)
        plan = PullRequests.checkoutPlan(own, remote: "origin", currentBranch: "main", localBranchExists: true, repository: "", root: clone)
        #expect(try await run(plan, runner).succeeded)
        #expect(try head(clone) == ("feature/login", "more"))
    }

    @Test func checksOutAForksPullRequest() async throws {
        let (folder, clone, seed) = try remoteAndClone()
        _ = folder
        let runner = runner()
        let fork = pullRequest(7, head: "patch-1", fork: true)
        var plan = PullRequests.checkoutPlan(fork, remote: "origin", currentBranch: "main", localBranchExists: false, repository: "", root: clone)
        #expect(try await run(plan, runner).succeeded)
        #expect(try head(clone) == ("pr/7", "typo"))

        // New commit on the pull request while pr/7 is checked out.
        _ = try teammateGit(["switch", "-q", "fork-work"], in: seed)
        try "typo fixed twice".write(to: seed.appending(path: "file.txt"), atomically: true, encoding: .utf8)
        _ = try teammateGit(["commit", "-qam", "again"], in: seed)
        _ = try teammateGit(["push", "-q", "origin", "fork-work:refs/pull/7/head"], in: seed)
        plan = PullRequests.checkoutPlan(fork, remote: "origin", currentBranch: "pr/7", localBranchExists: true, repository: "", root: clone)
        #expect(try await run(plan, runner).succeeded)
        #expect(try head(clone) == ("pr/7", "again"))
    }
}

private extension PullRequestSource {
    var isUnreadable: Bool {
        if case .unreadable = self { return true }
        return false
    }
}
