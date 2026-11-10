import Foundation

/// A commit in the history list.
public struct HistoryCommit: Identifiable, Hashable, Sendable {
    public var hash: String
    public var parents: [String]
    public var author: String
    public var email: String
    public var date: Date
    public var subject: String
    /// Branch, remote-branch and tag names pointing at it (short names).
    public var refs: [HistoryRef]

    public var id: String { hash }
    public var shortHash: String { String(hash.prefix(7)) }
    public var isMerge: Bool { parents.count > 1 }
}

extension HistoryCommit {
    /// A commit known only from a summary (no parents, email or refs): enough to load and show its changes.
    public init(_ summary: CommitSummary) {
        self.init(hash: summary.hash, parents: [], author: summary.author, email: "", date: summary.date,
                  subject: summary.subject, refs: [])
    }
}

public struct HistoryRef: Hashable, Sendable {
    public enum Kind: Hashable, Sendable { case head, branch, remote, tag }
    public var name: String
    public var kind: Kind
}

/// Which commits History lists: whose history, and the filters (each one is a `git log` option).
public struct HistoryQuery: Hashable, Sendable {
    public enum Revisions: Hashable, Sendable {
        /// The current branch (HEAD).
        case head
        /// Every local and remote branch and tag.
        case all
        /// One branch, tag or commit.
        case ref(String)
    }

    public var revisions: Revisions
    /// `--author`: part of the author's name or email (case-insensitive).
    public var author: String?
    /// `--since`.
    public var since: Date?
    /// `--grep`: part of the commit message (case-insensitive). A hash typed here also finds that commit.
    public var text: String?
    /// Only commits that changed these paths (relative to the repository).
    public var paths: [String]

    public init(revisions: Revisions = .head, author: String? = nil, since: Date? = nil, text: String? = nil, paths: [String] = []) {
        self.revisions = revisions
        self.author = author
        self.since = since
        self.text = text
        self.paths = paths
    }

    /// Filters that hide commits, so the graph's lines wouldn't connect.
    public var hidesCommits: Bool { author != nil || since != nil || text != nil || !paths.isEmpty }

    /// The `git log` options and revisions (before `--` and the paths).
    var logArguments: [String] {
        var arguments: [String] = []
        if let author { arguments.append("--author=\(author)") }
        if let text { arguments.append("--grep=\(text)") }
        if author != nil || text != nil { arguments += ["--regexp-ignore-case", "--fixed-strings"] }
        if let since { arguments.append("--since=\(Int(since.timeIntervalSince1970))") }
        switch revisions {
        case .head: arguments.append("HEAD")
        case .all: arguments += ["--branches", "--remotes", "--tags", "HEAD"]
        case .ref(let name): arguments += ["--end-of-options", name]
        }
        return arguments
    }

    /// Text that looks like (part of) a commit hash.
    var hashLikeText: String? {
        guard let text, (4...40).contains(text.count), text.allSatisfy(\.isHexDigit) else { return nil }
        return text.lowercased()
    }
}

/// Reads history with machine formats only (`log -z --format=` with unit separators, `for-each-ref`).
public enum HistoryLoader {
    public static let pageSize = 200
    static let format = "--format=%H%x1f%P%x1f%an%x1f%ae%x1f%at%x1f%s"

    public static func load(repository: String, root: URL, runner: GitRunner, allBranches: Bool, skip: Int = 0,
                            limit: Int = pageSize, action: ActionContext) async -> Result<[HistoryCommit], GitCommandError> {
        await load(repository: repository, root: root, runner: runner, query: HistoryQuery(revisions: allBranches ? .all : .head),
                   skip: skip, limit: limit, action: action)
    }

    public static func load(repository: String, root: URL, runner: GitRunner, query: HistoryQuery, skip: Int = 0,
                            limit: Int = pageSize, action: ActionContext) async -> Result<[HistoryCommit], GitCommandError> {
        let reader = GitReader(runner: runner, root: root, action: action)
        let arguments = ["--literal-pathspecs", "log", "--no-show-signature", "--no-color", "-z", "--topo-order", format,
                         "--skip=\(skip)", "-n", "\(limit)"] + query.logArguments + ["--"] + query.paths
        guard let result = await reader.run(repository, arguments, accepted: [0, 128]) else {
            return .failure(GitCommandError(commandLine: "", message: "git log was refused"))
        }
        guard result.succeeded else {
            // A repository without commits has no history.
            if await reader.text(repository, ["rev-parse", "--verify", "--quiet", "HEAD"]) == nil { return .success([]) }
            return .failure(GitCommandError(result, fallback: "git log failed"))
        }
        let refs = await self.refs(repository: repository, reader: reader)
        var commits = parse(result.stdout, refs: refs)
        // Searching for a hash: put that commit first (its message rarely contains its own hash).
        if skip == 0, let hash = query.hashLikeText,
           let found = await reader.run(repository, ["log", "--no-show-signature", "--no-color", "-z", format, "-n", "1",
                                                     "--end-of-options", hash + "^{commit}", "--"], accepted: [0, 128]),
           found.succeeded, let commit = parse(found.stdout, refs: refs).first {
            commits.removeAll { $0.hash == commit.hash }
            commits.insert(commit, at: 0)
        }
        return .success(commits)
    }

    static func parse(_ output: Data, refs: [String: [HistoryRef]]) -> [HistoryCommit] {
        output.split(separator: 0).compactMap { record -> HistoryCommit? in
            let fields = record.split(separator: 0x1F, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
            guard fields.count == 6, let seconds = TimeInterval(fields[4]) else { return nil }
            let hash = fields[0].trimmingCharacters(in: .whitespacesAndNewlines)
            return HistoryCommit(hash: hash, parents: fields[1].split(separator: " ").map(String.init), author: fields[2],
                                 email: fields[3], date: Date(timeIntervalSince1970: seconds), subject: fields[5],
                                 refs: refs[hash] ?? [])
        }
    }

    /// What the commit menu needs to know: which commits are on the current branch, and which of those aren't on any
    /// remote yet (only those can be rewritten). Looks at most `depth` commits back.
    public static func marks(repository: String, root: URL, runner: GitRunner, depth: Int = 2000,
                             action: ActionContext) async -> HistoryMarks {
        let reader = GitReader(runner: runner, root: root, action: action)
        func hashes(_ arguments: [String]) async -> Set<String> {
            Set((await reader.text(repository, arguments))?.split(separator: "\n").map(String.init) ?? [])
        }
        let head = await reader.text(repository, ["rev-parse", "--verify", "--quiet", "HEAD"])
        guard head != nil else { return HistoryMarks() }
        return HistoryMarks(head: head, onHead: await hashes(["rev-list", "-n", "\(depth)", "HEAD"]),
                            unpushed: await hashes(["rev-list", "-n", "\(depth)", "HEAD", "--not", "--remotes"]))
    }

    /// Commit hash → names pointing at it. GitFuse's own refs (undo snapshots) are left out.
    static func refs(repository: String, reader: GitReader) async -> [String: [HistoryRef]] {
        guard let result = await reader.run(repository, ["for-each-ref", "--format=%(objectname)%00%(*objectname)%00%(refname)",
                                                         "refs/heads", "refs/remotes", "refs/tags"]),
              result.succeeded
        else { return [:] }
        let head = await reader.text(repository, ["symbolic-ref", "--quiet", "HEAD"])
        var refs: [String: [HistoryRef]] = [:]
        for line in result.stdoutText.split(separator: "\n") {
            let parts = line.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3 else { continue }
            let target = parts[1].isEmpty ? parts[0] : parts[1]  // annotated tags point at their commit
            let full = parts[2]
            let ref: HistoryRef
            if full.hasPrefix("refs/heads/") {
                ref = HistoryRef(name: String(full.dropFirst(11)), kind: full == head ? .head : .branch)
            } else if full.hasPrefix("refs/remotes/") {
                guard !full.hasSuffix("/HEAD") else { continue }
                ref = HistoryRef(name: String(full.dropFirst(13)), kind: .remote)
            } else {
                ref = HistoryRef(name: String(full.dropFirst(10)), kind: .tag)
            }
            refs[target, default: []].append(ref)
        }
        return refs.mapValues { $0.sorted { ($0.kind == .head ? 0 : 1, $0.name) < ($1.kind == .head ? 0 : 1, $1.name) } }
    }

    /// A commit's full message (`show -s --format=%B`).
    public static func message(of revision: String, repository: String, root: URL, runner: GitRunner, action: ActionContext) async -> String? {
        await GitReader(runner: runner, root: root, action: action)
            .text(repository, ["show", "-s", "--no-show-signature", "--format=%B", "--end-of-options", revision, "--"])
    }

    /// The account's git name (`config --get user.name`), for History's "Me" author filter.
    public static func userName(repository: String, root: URL, runner: GitRunner, action: ActionContext) async -> String? {
        await GitReader(runner: runner, root: root, action: action).config(repository, "user.name")
    }

    /// The full message, and the commit's changes against its first parent (or everything for a root commit).
    public static func details(of commit: HistoryCommit, repository: String, root: URL, runner: GitRunner,
                               action: ActionContext) async -> Result<CommitDetails, GitCommandError> {
        let reader = GitReader(runner: runner, root: root, action: action)
        let body = await reader.text(repository, ["show", "-s", "--no-show-signature", "--format=%B", commit.hash]) ?? commit.subject
        guard let patch = await reader.run(repository, ["show", "--no-show-signature", "--format=", "--diff-merges=first-parent",
                                                        "--find-renames"] + DiffLoader.formatOptions + [commit.hash]),
              patch.succeeded
        else { return .failure(GitCommandError(nil, fallback: "git show failed")) }
        let tooLarge = patch.stdout.count > DiffLoader.maximumBytes
        let files = tooLarge ? [] : DiffParser.parse(patch.stdout)
        var bumps: [PointerBump] = []
        for file in files where file.isGitlink {
            guard let path = file.newPath ?? file.oldPath else { continue }
            let commits = file.gitlinkCommits
            let submodule = repository.isEmpty ? path : repository + "/" + path
            let move = await PointerMoveLoader.load(submodule: submodule, from: commits.from, to: commits.to, root: root,
                                                    runner: runner, action: action)
            bumps.append(PointerBump(path: path, move: move))
        }
        return .success(CommitDetails(commit: commit, message: body, files: files.filter { !$0.isGitlink }, pointerBumps: bumps,
                                      isTooLarge: tooLarge))
    }

}

/// See `HistoryLoader.marks`.
public struct HistoryMarks: Hashable, Sendable {
    public var head: String?
    /// Commits reachable from HEAD (up to the depth looked at).
    public var onHead: Set<String> = []
    /// Commits reachable from HEAD that no remote-tracking branch has.
    public var unpushed: Set<String> = []

    public init(head: String? = nil, onHead: Set<String> = [], unpushed: Set<String> = []) {
        self.head = head
        self.onHead = onHead
        self.unpushed = unpushed
    }
}

/// A submodule whose commit moved in a commit of its parent.
public struct PointerBump: Hashable, Sendable, Identifiable {
    /// Path in the repository the commit belongs to.
    public var path: String
    public var move: PointerMove
    /// Path from the project root.
    public var submodule: String { move.submodule }
    public var added: [CommitSummary] { move.added }
    /// Non-empty when the pointer moved backwards (commits it no longer includes).
    public var removed: [CommitSummary] { move.removed }
    public var id: String { path }

    public init(path: String, move: PointerMove) {
        self.path = path
        self.move = move
    }
}

public struct CommitDetails: Sendable {
    public var commit: HistoryCommit
    public var message: String
    public var files: [FileDiff]
    public var pointerBumps: [PointerBump]
    public var isTooLarge: Bool
}

extension FileDiff {
    /// A submodule pointer change (mode 160000).
    public var isGitlink: Bool { oldMode == "160000" || newMode == "160000" || indexMode == "160000" }

    /// A gitlink's commits before and after, from the patch's "Subproject commit <hash>" lines (nil = none on that
    /// side: the submodule was added or removed).
    public var gitlinkCommits: (from: String?, to: String?) {
        func commit(_ kind: DiffLine.Kind) -> String? {
            let prefix = "Subproject commit "
            guard let text = hunks.lazy.flatMap(\.lines).first(where: { $0.kind == kind })?.text, text.hasPrefix(prefix) else {
                return nil
            }
            return String(text.dropFirst(prefix.count).prefix(40))
        }
        return (commit(.removed), commit(.added))
    }
}

// MARK: - Graph

/// One row of the branch graph: which lanes pass through, which end in this commit, which start from it.
public struct GraphRow: Hashable, Sendable {
    /// The lane of the commit's dot.
    public var lane: Int
    /// Lanes that continue straight past this commit.
    public var through: [Int]
    /// Lanes coming from above that end at this commit (it is their child's parent, e.g. merges converging).
    public var into: [Int]
    /// Lanes leaving this commit downwards, one per parent.
    public var out: [Int]
    /// Number of lanes in use at this row (for the column width).
    public var width: Int
}

public enum HistoryGraph {
    /// Lays out lanes for commits in topological order (children before parents).
    public static func layout(_ commits: [HistoryCommit]) -> [GraphRow] {
        var lanes: [String?] = []
        var rows: [GraphRow] = []
        for commit in commits {
            // The commit's lane: the first lane expecting it, or a new one.
            let expecting = lanes.indices.filter { lanes[$0] == commit.hash }
            let lane: Int
            if let first = expecting.first {
                lane = first
            } else if let free = lanes.firstIndex(where: { $0 == nil }) {
                lane = free
            } else {
                lanes.append(nil)
                lane = lanes.count - 1
            }
            let into = expecting.filter { $0 != lane }
            for other in into { lanes[other] = nil }
            let through = lanes.indices.filter { $0 != lane && lanes[$0] != nil }

            var out: [Int] = []
            if let first = commit.parents.first {
                lanes[lane] = first
                out.append(lane)
                for parent in commit.parents.dropFirst() {
                    if let existing = lanes.firstIndex(where: { $0 == parent }) {
                        out.append(existing)
                    } else if let free = lanes.firstIndex(where: { $0 == nil }) {
                        lanes[free] = parent
                        out.append(free)
                    } else {
                        lanes.append(parent)
                        out.append(lanes.count - 1)
                    }
                }
            } else {
                lanes[lane] = nil
            }
            while let last = lanes.last, last == nil { lanes.removeLast() }
            let width = max(lanes.count, lane + 1, (through + into + out).max().map { $0 + 1 } ?? 0)
            rows.append(GraphRow(lane: lane, through: through, into: lane == expecting.first ? into : into, out: out, width: width))
        }
        return rows
    }
}
