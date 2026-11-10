import Foundation

/// Commits of one repository, for a summary in plain words. Only commit messages and authors are ever sent, never code.
public struct CommitDigestGroup: Hashable, Sendable {
    /// The repository's name ("super-app", "packages/ui_kit").
    public var name: String
    /// Where the commits come from, e.g. "from origin/main".
    public var note: String?
    public var commits: [CommitSummary]
    /// All the commits, when `commits` is only the newest ones.
    public var total: Int

    public init(name: String, note: String? = nil, commits: [CommitSummary], total: Int? = nil) {
        self.name = name
        self.note = note
        self.commits = commits
        self.total = total ?? commits.count
    }
}

/// "Summarize": what a set of commits changes, from their messages.
public enum CommitDigestPrompt {
    public static let systemInstruction = """
        You summarize what a set of git commits changes, for a developer deciding whether to pull them, using only the \
        commit messages given. Commits are grouped by repository (a parent app and its submodules).

        Rules:
        - At most 8 bullet points ("- "), most important first; combine related commits.
        - When there are several repositories, start each bullet with the repository name in bold.
        - Plain words. No commit hashes. Don't invent details the messages don't say.
        - Give anything that looks risky to pull (reverts, migrations, dependency or configuration changes, \
        "WIP") its own bullet.
        - Reply with the bullets only.
        """

    public static func userText(_ groups: [CommitDigestGroup]) -> String {
        var text = ""
        for group in groups where !group.commits.isEmpty {
            text += "## \(group.name)\(group.note.map { " (\($0))" } ?? "") · \(group.total) commit\(group.total == 1 ? "" : "s")\n"
            for commit in group.commits {
                text += "- \(commit.subject) (\(commit.author))\n"
            }
            if group.total > group.commits.count {
                text += "- … and \(group.total - group.commits.count) older commits not listed\n"
            }
            text += "\n"
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Commits a repository's upstream has that its branch doesn't (fetched, not pulled yet).
public struct IncomingCommits: Identifiable, Hashable, Sendable {
    /// Root-relative path; "" for the parent.
    public var repository: String
    /// e.g. "origin/main".
    public var upstream: String
    /// Newest first, at most the loader's limit.
    public var commits: [CommitSummary]
    public var total: Int
    public var id: String { repository }

    public init(repository: String, upstream: String, commits: [CommitSummary], total: Int) {
        self.repository = repository
        self.upstream = upstream
        self.commits = commits
        self.total = total
    }
}

public enum IncomingLoader {
    /// Repositories on a branch that's behind its upstream (as of the last fetch): the parent first, then by path.
    public static func behind(_ snapshot: ProjectStatusSnapshot, skipping: @Sendable (String) -> Bool = { _ in false })
        -> [(repository: String, upstream: String, count: Int)] {
        snapshot.statuses.compactMap { path, status -> (repository: String, upstream: String, count: Int)? in
            guard !skipping(path), !status.isDetached, let upstream = status.upstream, let behind = status.behind, behind > 0
            else { return nil }
            return (path, upstream, behind)
        }
        .sorted { ($0.repository.isEmpty ? 0 : 1, $0.repository) < ($1.repository.isEmpty ? 0 : 1, $1.repository) }
    }

    /// The commits each behind repository would get (`git log HEAD..@{upstream}`, read-only).
    public static func load(_ snapshot: ProjectStatusSnapshot, root: URL, runner: GitRunner, limit: Int = 50,
                            skipping: @Sendable (String) -> Bool = { _ in false }, action: ActionContext) async -> [IncomingCommits] {
        var result: [IncomingCommits] = []
        for entry in behind(snapshot, skipping: skipping) {
            guard case .success(let loaded) = await CommitSummaryLoader.load("HEAD..@{upstream}", in: entry.repository, root: root,
                                                                             runner: runner, limit: limit, action: action)
            else { continue }
            result.append(IncomingCommits(repository: entry.repository, upstream: entry.upstream, commits: loaded.commits,
                                          total: max(entry.count, loaded.commits.count)))
        }
        return result
    }
}
