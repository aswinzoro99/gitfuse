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

public struct HistoryRef: Hashable, Sendable {
    public enum Kind: Hashable, Sendable { case head, branch, remote, tag }
    public var name: String
    public var kind: Kind
}

/// Reads history with machine formats only (`log -z --format=` with unit separators, `for-each-ref`).
public enum HistoryLoader {
    public static let pageSize = 200

    public static func load(repository: String, root: URL, runner: GitRunner, allBranches: Bool, skip: Int = 0,
                            limit: Int = pageSize, action: ActionContext) async -> Result<[HistoryCommit], GitCommandError> {
        let reader = GitReader(runner: runner, root: root, action: action)
        let arguments = ["log", "--no-show-signature", "--no-color", "-z", "--topo-order",
                         "--format=%H%x1f%P%x1f%an%x1f%ae%x1f%at%x1f%s", "--skip=\(skip)", "-n", "\(limit)",
                         allBranches ? "--branches" : "HEAD"] + (allBranches ? ["--remotes", "--tags", "HEAD"] : []) + ["--"]
        guard let result = await reader.run(repository, arguments, accepted: [0, 128]) else {
            return .failure(GitCommandError(commandLine: "", message: "git log was refused"))
        }
        guard result.succeeded else {
            // A repository without commits has no history.
            if await reader.text(repository, ["rev-parse", "--verify", "--quiet", "HEAD"]) == nil { return .success([]) }
            return .failure(GitCommandError(result, fallback: "git log failed"))
        }
        let refs = await self.refs(repository: repository, reader: reader)
        let commits = result.stdout.split(separator: 0).compactMap { record -> HistoryCommit? in
            let fields = record.split(separator: 0x1F, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
            guard fields.count == 6, let seconds = TimeInterval(fields[4]) else { return nil }
            let hash = fields[0].trimmingCharacters(in: .whitespacesAndNewlines)
            return HistoryCommit(hash: hash, parents: fields[1].split(separator: " ").map(String.init), author: fields[2],
                                 email: fields[3], date: Date(timeIntervalSince1970: seconds), subject: fields[5],
                                 refs: refs[hash] ?? [])
        }
        return .success(commits)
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
            let old = file.hunks.flatMap(\.lines).first { $0.kind == .removed }.flatMap { gitlinkCommit($0.text) }
            let new = file.hunks.flatMap(\.lines).first { $0.kind == .added }.flatMap { gitlinkCommit($0.text) }
            let submodule = repository.isEmpty ? path : repository + "/" + path
            var bump = PointerBump(path: path, submodule: submodule, from: old, to: new)
            if let old, let new, FileManager.default.fileExists(atPath: root.appending(path: submodule).appending(path: ".git").path) {
                if case .success(let added) = await CommitSummaryLoader.load("\(old)..\(new)", in: submodule, root: root,
                                                                             runner: runner, action: action) {
                    bump.added = added.commits
                }
                if case .success(let removed) = await CommitSummaryLoader.load("\(new)..\(old)", in: submodule, root: root,
                                                                               runner: runner, action: action) {
                    bump.removed = removed.commits
                }
            }
            bumps.append(bump)
        }
        return .success(CommitDetails(commit: commit, message: body, files: files.filter { !$0.isGitlink }, pointerBumps: bumps,
                                      isTooLarge: tooLarge))
    }

    private static func gitlinkCommit(_ text: String) -> String? {
        guard text.hasPrefix("Subproject commit ") else { return nil }
        return String(text.dropFirst("Subproject commit ".count).prefix(40))
    }
}

/// A submodule pointer that moved in a commit, as commit summaries.
public struct PointerBump: Hashable, Sendable, Identifiable {
    /// Path in the repository the commit belongs to.
    public var path: String
    /// Path from the project root.
    public var submodule: String
    public var from: String?
    public var to: String?
    public var added: [CommitSummary] = []
    /// Non-empty when the pointer moved backwards (commits it no longer includes).
    public var removed: [CommitSummary] = []
    public var id: String { path }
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
