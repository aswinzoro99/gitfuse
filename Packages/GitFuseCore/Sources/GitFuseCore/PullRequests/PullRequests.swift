import Foundation

/// Pull requests of a repository on GitHub, read through the owner's own GitHub CLI (`gh`).
///
/// GitFuse has no GitHub account, token or API client: `gh` holds the login (in the Keychain) and does the talking.
/// GitFuse only runs `gh pr list` / `gh pr view` (read-only, recorded like every other command) and decodes their
/// `--json` output. Checking a pull request out is plain git, from a plan.

/// `owner/name` on github.com, read from a remote's URL.
public struct GitHubRepository: Hashable, Sendable {
    public var owner: String
    public var name: String

    public init(owner: String, name: String) {
        self.owner = owner
        self.name = name
    }

    /// What `gh --repo` takes.
    public var slug: String { "\(owner)/\(name)" }

    /// Reads `git@github.com:owner/name.git`, `https://github.com/owner/name(.git)` and `ssh://git@github.com/owner/name`.
    /// nil for any other host (GitFuse only knows github.com) or a path that isn't `owner/name`.
    public init?(remoteURL: String) {
        let text = remoteURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let host: String
        var path: String
        if text.contains("://") {
            guard let components = URLComponents(string: text), let urlHost = components.host else { return nil }
            host = urlHost
            path = components.path
        } else if let colon = text.firstIndex(of: ":"), !text.hasPrefix("/") {
            // scp-like: [user@]host:path
            let authority = text[..<colon]
            host = String(authority.split(separator: "@").last ?? "")
            path = String(text[text.index(after: colon)...])
        } else {
            return nil
        }
        guard ["github.com", "www.github.com", "ssh.github.com"].contains(host.lowercased()) else { return nil }
        if path.hasSuffix("/") { path.removeLast() }
        if path.hasSuffix(".git") { path.removeLast(4) }
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count == 2 else { return nil }
        self.init(owner: String(parts[0]), name: String(parts[1]))
    }
}

/// One pull request, as `gh pr list --json` describes it.
public struct PullRequest: Identifiable, Hashable, Sendable {
    public enum State: String, Sendable { case open = "OPEN", closed = "CLOSED", merged = "MERGED" }
    public enum Review: String, Sendable {
        case approved = "APPROVED", changesRequested = "CHANGES_REQUESTED", required = "REVIEW_REQUIRED"
    }
    /// All of a pull request's CI checks in one word.
    public enum Checks: Sendable { case none, pending, passing, failing }

    public var number: Int
    public var title: String
    /// The author's GitHub login.
    public var author: String
    /// The branch the changes are on.
    public var headBranch: String
    /// The branch they'd be merged into.
    public var baseBranch: String
    public var isDraft: Bool
    public var state: State
    public var review: Review?
    public var checks: Checks
    /// The head branch lives in a fork, not in this repository.
    public var isFromFork: Bool
    public var updatedAt: Date
    public var url: URL?

    public var id: Int { number }

    /// The local branch Checkout uses: the head branch's own name, or `pr/<number>` for a fork's.
    public var localBranch: String { isFromFork ? "pr/\(number)" : headBranch }
}

/// What the detail pane adds, from `gh pr view --json`.
public struct PullRequestDetails: Hashable, Sendable {
    public struct Commit: Identifiable, Hashable, Sendable {
        public var hash: String
        public var subject: String
        public var author: String
        public var date: Date?
        public var id: String { hash }
    }

    public struct File: Identifiable, Hashable, Sendable {
        public var path: String
        public var additions: Int
        public var deletions: Int
        public var id: String { path }
    }

    public struct Check: Identifiable, Hashable, Sendable {
        /// The check's name, with its workflow in front when there is one ("CI / build").
        public var name: String
        public var state: PullRequest.Checks
        public var id: String { name }
    }

    public var body: String
    public var additions: Int
    public var deletions: Int
    public var commits: [Commit]
    public var files: [File]
    public var checks: [Check]
}

/// Which pull requests the list shows.
public enum PullRequestFilter: String, CaseIterable, Identifiable, Sendable {
    case open, mine, all

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .open: "Open"
        case .mine: "Mine"
        case .all: "All"
        }
    }

    var arguments: [String] {
        switch self {
        case .open: ["--state", "open"]
        case .mine: ["--state", "open", "--author", "@me"]
        case .all: ["--state", "all"]
        }
    }
}

/// Whether GitFuse can ask for a repository's pull requests at all.
public enum PullRequestSource: Hashable, Sendable {
    /// `remote` (e.g. `origin`) points at `repository` on github.com and `gh` is installed.
    case ready(repository: GitHubRepository, remote: String)
    /// The repository has no remote.
    case noRemote
    /// The remote isn't on github.com (its URL is shown).
    case notGitHub(remote: String, url: String)
    /// On GitHub, but there's no `gh` on the login shell's PATH.
    case ghMissing(repository: GitHubRepository)
    /// git couldn't say what the remotes are (its message).
    case unreadable(String)
}

public enum PullRequestError: Error, Hashable, Sendable {
    /// `gh` has no login for github.com (its exit code 4).
    case signedOut
    /// Anything else, with what `gh` printed.
    case failed(String)
}

public enum PullRequests {
    /// The program GitFuse runs. Always `gh` from the login shell's PATH.
    public static let program = "gh"
    /// How many pull requests one list asks for.
    public static let listLimit = 100

    /// Never ask questions, no colours, no "new version" notice in the output.
    static let environment = ["GH_PROMPT_DISABLED": "1", "NO_COLOR": "1", "GH_NO_UPDATE_NOTIFIER": "1"]

    static let listFields = "number,title,author,headRefName,baseRefName,isDraft,state,reviewDecision,"
        + "statusCheckRollup,isCrossRepository,updatedAt,url"
    static let detailFields = "body,additions,deletions,commits,files,statusCheckRollup"

    // MARK: Commands

    public static func listCommand(_ filter: PullRequestFilter, in repository: GitHubRepository) -> ToolCommand {
        ToolCommand(program: program, arguments: ["pr", "list", "--repo", repository.slug] + filter.arguments
            + ["--limit", "\(listLimit)", "--json", listFields])
    }

    public static func detailsCommand(_ number: Int, in repository: GitHubRepository) -> ToolCommand {
        ToolCommand(program: program, arguments: ["pr", "view", "\(number)", "--repo", repository.slug, "--json", detailFields])
    }

    /// What the Sign In button runs in the terminal: GitHub's browser login with a one-time code. `--git-protocol ssh
    /// --skip-ssh-key` keeps gh from asking about (or changing) how git itself signs in: it touches no git config and
    /// uploads no key. The login only serves gh.
    public static let signInCommand = "gh auth login --hostname github.com --git-protocol ssh --skip-ssh-key --web"
    public static let signOutCommand = "gh auth logout --hostname github.com"
    public static let installCommand = "brew install gh"

    // MARK: Reading

    /// Looks at the repository's remote (`origin`, or the only/first one) and for `gh`. Two read-only git commands.
    public static func source(repository: String, root: URL, runner: GitRunner, action: ActionContext) async -> PullRequestSource {
        func git(_ arguments: [String]) async -> Result<String, PullRequestError> {
            guard let result = try? await runner.run(GitRunner.arguments(inRepository: repository, arguments), in: root, action: action)
            else { return .failure(.failed("git \(arguments.joined(separator: " ")) didn't run.")) }
            guard result.succeeded else {
                let message = result.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
                return .failure(.failed(message.isEmpty ? "git \(arguments.joined(separator: " ")) didn't finish." : message))
            }
            return .success(result.trimmedStdout)
        }
        let names: [String]
        switch await git(["remote"]) {
        case .success(let text): names = text.split(separator: "\n").map(String.init)
        case .failure(.failed(let message)): return .unreadable(message)
        case .failure(.signedOut): return .unreadable("")
        }
        guard let remote = names.contains("origin") ? "origin" : names.first else { return .noRemote }
        let url: String
        switch await git(["remote", "get-url", remote]) {
        case .success(let text): url = text
        case .failure(.failed(let message)): return .unreadable(message)
        case .failure(.signedOut): return .unreadable("")
        }
        guard let github = GitHubRepository(remoteURL: url) else { return .notGitHub(remote: remote, url: url) }
        guard runner.findTool(program) != nil else { return .ghMissing(repository: github) }
        return .ready(repository: github, remote: remote)
    }

    public static func list(
        _ filter: PullRequestFilter, in github: GitHubRepository, directory: URL, repositoryLabel: String,
        runner: GitRunner, action: ActionContext
    ) async -> Result<[PullRequest], PullRequestError> {
        let result = await runner.runNetworkTool(listCommand(filter, in: github), in: directory, repository: repositoryLabel,
                                                 action: action, environment: environment)
        return decode(result) { try decodeList($0) }
    }

    public static func details(
        of number: Int, in github: GitHubRepository, directory: URL, repositoryLabel: String,
        runner: GitRunner, action: ActionContext
    ) async -> Result<PullRequestDetails, PullRequestError> {
        let result = await runner.runNetworkTool(detailsCommand(number, in: github), in: directory, repository: repositoryLabel,
                                                 action: action, environment: environment)
        return decode(result) { try decodeDetails($0) }
    }

    private static func decode<Value>(_ result: CommandResult, _ parse: (Data) throws -> Value) -> Result<Value, PullRequestError> {
        guard result.succeeded else {
            // gh's documented exit codes: 4 = "authentication required".
            if result.exitCode == 4 { return .failure(.signedOut) }
            if case .failedToLaunch(let message) = result.status { return .failure(.failed(message)) }
            let message = result.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(.failed(message.isEmpty ? "gh stopped without a message." : message))
        }
        do {
            return .success(try parse(result.stdout))
        } catch {
            return .failure(.failed("GitFuse couldn't read gh's answer (\(error.localizedDescription)). Is gh up to date?"))
        }
    }

    // MARK: Decoding

    public static func decodeList(_ data: Data) throws -> [PullRequest] {
        try decoder.decode([ListItem].self, from: data).map(\.pullRequest)
    }

    public static func decodeDetails(_ data: Data) throws -> PullRequestDetails {
        let item = try decoder.decode(DetailItem.self, from: data)
        return PullRequestDetails(
            body: item.body ?? "", additions: item.additions ?? 0, deletions: item.deletions ?? 0,
            commits: (item.commits ?? []).map {
                .init(hash: $0.oid, subject: $0.messageHeadline ?? "",
                      author: $0.authors?.first.map { $0.name?.isEmpty == false ? $0.name! : ($0.login ?? "") } ?? "",
                      date: $0.committedDate ?? $0.authoredDate)
            },
            files: (item.files ?? []).map { .init(path: $0.path, additions: $0.additions ?? 0, deletions: $0.deletions ?? 0) },
            checks: uniqueChecks(item.statusCheckRollup ?? [])
        )
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// One entry per check, in gh's order. Jobs with the same name in different workflows are different checks
    /// ("CI / build", "Release / build"); the same check listed twice (a re-run) counts by its last entry.
    private static func uniqueChecks(_ rollup: [RollupItem]) -> [PullRequestDetails.Check] {
        var order: [String] = []
        var states: [String: PullRequest.Checks] = [:]
        for item in rollup {
            let job = item.name ?? item.context ?? "check"
            let name = item.workflowName.map { $0.isEmpty ? job : "\($0) / \(job)" } ?? job
            if states[name] == nil { order.append(name) }
            states[name] = item.outcome
        }
        return order.map { .init(name: $0, state: states[$0] ?? .none) }
    }

    /// Failing if any check failed, else pending if any is still running, else passing; `none` without checks.
    static func summary(_ rollup: [RollupItem]) -> PullRequest.Checks {
        let states = uniqueChecks(rollup).map(\.state)
        if states.contains(.failing) { return .failing }
        if states.contains(.pending) { return .pending }
        return states.contains(.passing) ? .passing : .none
    }

    struct RollupItem: Decodable {
        // A check run (GitHub Actions…)
        var name: String?
        var workflowName: String?
        var status: String?
        var conclusion: String?
        // A commit status (older CI services)
        var context: String?
        var state: String?

        var outcome: PullRequest.Checks {
            if let state {
                switch state {
                case "SUCCESS": return .passing
                case "PENDING", "EXPECTED": return .pending
                default: return .failing
                }
            }
            guard status == "COMPLETED" else { return .pending }
            switch conclusion {
            case "SUCCESS", "NEUTRAL", "SKIPPED": return .passing
            default: return .failing
            }
        }
    }

    private struct ListItem: Decodable {
        struct Author: Decodable { var login: String? }
        var number: Int
        var title: String
        var author: Author?
        var headRefName: String
        var baseRefName: String
        var isDraft: Bool?
        var state: String
        var reviewDecision: String?
        var statusCheckRollup: [RollupItem]?
        var isCrossRepository: Bool?
        var updatedAt: Date
        var url: String?

        var pullRequest: PullRequest {
            PullRequest(
                number: number, title: title, author: author?.login ?? "", headBranch: headRefName, baseBranch: baseRefName,
                isDraft: isDraft ?? false, state: PullRequest.State(rawValue: state) ?? .open,
                review: reviewDecision.flatMap(PullRequest.Review.init(rawValue:)),
                checks: PullRequests.summary(statusCheckRollup ?? []), isFromFork: isCrossRepository ?? false,
                updatedAt: updatedAt, url: url.flatMap(URL.init(string:))
            )
        }
    }

    private struct DetailItem: Decodable {
        struct Commit: Decodable {
            struct Author: Decodable {
                var login: String?
                var name: String?
            }
            var oid: String
            var messageHeadline: String?
            var authoredDate: Date?
            var committedDate: Date?
            var authors: [Author]?
        }
        struct File: Decodable {
            var path: String
            var additions: Int?
            var deletions: Int?
        }
        var body: String?
        var additions: Int?
        var deletions: Int?
        var commits: [Commit]?
        var files: [File]?
        var statusCheckRollup: [RollupItem]?
    }

    // MARK: Checkout

    /// Whether the repository already has a local branch called `name` (read-only).
    public static func localBranchExists(_ name: String, repository: String, root: URL, runner: GitRunner,
                                         action: ActionContext) async -> Bool {
        let result = try? await runner.run(
            GitRunner.arguments(inRepository: repository, ["rev-parse", "--verify", "--quiet", "refs/heads/\(name)"]),
            in: root, action: action, acceptedExitCodes: [0, 1])
        return result?.succeeded ?? false
    }

    /// Plain git to get a pull request onto this Mac and switch to it (what `gh pr checkout` does, spelled out).
    ///
    /// - A branch of this repository: fetch it, then switch to it (creating a tracking branch the first time) and
    ///   fast-forward it.
    /// - A fork's branch: GitHub publishes it as `refs/pull/<n>/head`; fetch that into `pr/<n>` and switch to it.
    ///
    /// Nothing is forced: if the local branch has other commits (or the pull request was force-pushed), git refuses.
    public static func checkoutPlan(
        _ pullRequest: PullRequest, remote: String, currentBranch: String?, localBranchExists: Bool,
        repository: String, root: URL
    ) -> Plan {
        func step(_ arguments: [String], _ explanation: String, _ risk: RiskLevel = .caution) -> PlanStep {
            PlanStep(repository: repository, arguments: arguments, explanation: explanation, risk: risk)
        }
        let branch = pullRequest.localBranch
        let number = pullRequest.number
        var steps: [PlanStep]
        if pullRequest.isFromFork {
            let ref = "refs/pull/\(number)/head"
            if currentBranch == branch {
                steps = [
                    step(["fetch", remote, ref], "Download pull request #\(number) from \(remote) (it comes from a fork, so GitHub keeps it under \(ref)).", .safe),
                    step(["merge", "--ff-only", "FETCH_HEAD"], "Move \(branch) forward to what was just downloaded. Refuses if \(branch) has other commits.", .safe),
                ]
            } else {
                steps = [
                    step(["fetch", remote, "\(ref):\(branch)"],
                         "Download pull request #\(number) from \(remote) into the local branch \(branch) (it comes from a fork, so GitHub keeps it under \(ref)). "
                             + "Refuses if \(branch) exists with other commits.", .safe),
                    step(["switch", branch], "Check out \(branch). Your uncommitted changes come along; git refuses if they'd be overwritten."),
                ]
            }
        } else {
            let tracking = "\(remote)/\(branch)"
            // The full ref names: a tag called like the branch can't be picked instead, and a name can't read as an option.
            steps = [step(["fetch", remote, "+refs/heads/\(branch):refs/remotes/\(tracking)"],
                          "Download the newest commits of \(branch) from \(remote) into \(tracking) (your own branches aren't touched).", .safe)]
            if currentBranch != branch {
                steps.append(localBranchExists
                    ? step(["switch", branch], "Check out \(branch). Your uncommitted changes come along; git refuses if they'd be overwritten.")
                    : step(["switch", "-c", branch, "--track", tracking], "Create \(branch) tracking \(tracking) and switch to it."))
            }
            if currentBranch == branch || localBranchExists {
                steps.append(step(["merge", "--ff-only", tracking],
                                  "Move \(branch) forward to \(tracking). Refuses if \(branch) has commits that aren't on \(remote).", .safe))
            }
        }
        return Plan(title: "Check out pull request #\(number)", projectRoot: root, steps: steps)
    }
}
