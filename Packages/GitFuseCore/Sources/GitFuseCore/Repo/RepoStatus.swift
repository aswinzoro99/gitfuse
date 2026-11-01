import Foundation

/// One repository's working state, read from `git status --porcelain=v2 --branch -z`.
public struct RepoStatus: Codable, Hashable, Sendable {
    /// The checked-out branch; nil when HEAD is detached.
    public var branch: String?
    /// Full commit hash of HEAD; nil before the first commit.
    public var headCommit: String?
    /// The branch's upstream as git names it (`origin/feature/login`); nil when there is none.
    public var upstream: String?
    /// Commits on the branch that aren't on its upstream; nil without an upstream or when the upstream is gone.
    public var ahead: Int?
    /// Commits on the upstream that aren't on the branch.
    public var behind: Int?
    /// Paths with staged changes.
    public var staged: Int
    /// Paths with changes in the working tree that aren't staged.
    public var unstaged: Int
    /// Untracked paths (a new folder counts once).
    public var untracked: Int
    /// Paths with unresolved conflicts.
    public var conflicted: Int
    /// Distinct paths with any change (staged, unstaged, untracked or conflicted).
    public var changedPaths: Int

    public init(branch: String?, headCommit: String?, upstream: String? = nil, ahead: Int? = nil, behind: Int? = nil,
                staged: Int = 0, unstaged: Int = 0, untracked: Int = 0, conflicted: Int = 0, changedPaths: Int = 0) {
        self.branch = branch
        self.headCommit = headCommit
        self.upstream = upstream
        self.ahead = ahead
        self.behind = behind
        self.staged = staged
        self.unstaged = unstaged
        self.untracked = untracked
        self.conflicted = conflicted
        self.changedPaths = changedPaths
    }

    public var isDetached: Bool { branch == nil }
    /// The branch has an upstream configured, but its remote-tracking branch doesn't exist (deleted on the remote,
    /// or never fetched).
    public var upstreamIsGone: Bool { upstream != nil && ahead == nil }
    public var isClean: Bool { changedPaths == 0 }

    public var head: HeadState {
        if let branch { return .branch(branch) }
        if let headCommit { return .detached(String(headCommit.prefix(7))) }
        return .unknown
    }

    /// Arguments for reading a repository's status, relative to the project root.
    ///
    /// Submodules are skipped (`--ignore-submodules=all`): each one gets its own status, and pointers are read
    /// separately, so nothing is scanned twice. `--untracked-files=normal` overrides a repo's own
    /// `status.showUntrackedFiles` so counts mean the same everywhere.
    public static func arguments(inRepository repository: String) -> [String] {
        GitRunner.arguments(inRepository: repository, [
            "status", "--porcelain=v2", "--branch", "-z", "--untracked-files=normal", "--ignore-submodules=all",
        ])
    }

    /// Parses `git status --porcelain=v2 --branch -z` output.
    public static func parse(_ output: Data) throws(RepoStatusParseError) -> RepoStatus {
        var status = RepoStatus(branch: nil, headCommit: nil)
        var sawBranchHead = false
        let fields = output.split(separator: 0, omittingEmptySubsequences: false)
        var index = fields.startIndex
        while index < fields.endIndex {
            let field = fields[index]
            index += 1
            guard let kind = field.first else { continue }  // trailing empty field after the last NUL
            switch kind {
            case UInt8(ascii: "#"):
                let text = String(decoding: field, as: UTF8.self)
                if text.hasPrefix("# branch.oid ") {
                    let value = String(text.dropFirst("# branch.oid ".count))
                    status.headCommit = value == "(initial)" ? nil : value
                } else if text.hasPrefix("# branch.head ") {
                    let value = String(text.dropFirst("# branch.head ".count))
                    status.branch = value == "(detached)" ? nil : value
                    sawBranchHead = true
                } else if text.hasPrefix("# branch.upstream ") {
                    status.upstream = String(text.dropFirst("# branch.upstream ".count))
                } else if text.hasPrefix("# branch.ab ") {
                    let parts = text.dropFirst("# branch.ab ".count).split(separator: " ")
                    guard parts.count == 2, parts[0].hasPrefix("+"), parts[1].hasPrefix("-"),
                          let ahead = Int(parts[0].dropFirst()), let behind = Int(parts[1].dropFirst())
                    else { throw .malformed(text) }
                    status.ahead = ahead
                    status.behind = behind
                }
                // Other headers (# stash …) are ignored.
            case UInt8(ascii: "1"), UInt8(ascii: "2"):
                // "1 XY sub mH mI mW hH hI path", "2 XY sub mH mI mW hH hI Xscore path" + NUL + original path.
                let xy = try Self.statusLetters(field)
                if xy.staged { status.staged += 1 }
                if xy.unstaged { status.unstaged += 1 }
                status.changedPaths += 1
                if kind == UInt8(ascii: "2") {
                    guard index < fields.endIndex, !fields[index].isEmpty else {
                        throw .malformed(String(decoding: field, as: UTF8.self))
                    }
                    index += 1  // the rename's original path
                }
            case UInt8(ascii: "u"):
                _ = try Self.statusLetters(field)
                status.conflicted += 1
                status.changedPaths += 1
            case UInt8(ascii: "?"):
                status.untracked += 1
                status.changedPaths += 1
            case UInt8(ascii: "!"):
                break  // ignored files (only with --ignored)
            default:
                throw .malformed(String(decoding: field, as: UTF8.self))
            }
        }
        guard sawBranchHead else { throw .missingBranchHeader }
        return status
    }

    /// The XY letters of an entry: X (index) and Y (working tree), `.` meaning unchanged.
    private static func statusLetters(_ field: Data.SubSequence) throws(RepoStatusParseError) -> (staged: Bool, unstaged: Bool) {
        let bytes = Array(field.prefix(4))
        guard bytes.count == 4, bytes[1] == UInt8(ascii: " ") else {
            throw .malformed(String(decoding: field, as: UTF8.self))
        }
        let dot = UInt8(ascii: ".")
        return (bytes[2] != dot, bytes[3] != dot)
    }
}

public enum RepoStatusParseError: Error, Hashable, Sendable {
    /// git's output didn't have the expected shape (a newer git, or not porcelain v2).
    case malformed(String)
    /// `--branch` headers were missing.
    case missingBranchHeader
}
