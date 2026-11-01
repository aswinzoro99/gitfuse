import Foundation

/// One changed path in a repository, from a `status --porcelain=v2` entry.
public struct FileChange: Hashable, Sendable, Identifiable {
    /// How the path changed, for the status badge (M, A, D, R…).
    public enum Kind: String, Codable, Hashable, Sendable {
        case modified, added, deleted, renamed, copied, typeChanged, untracked, conflicted

        /// One-letter badge, as git and most clients show it.
        public var letter: String {
            switch self {
            case .modified: "M"
            case .added: "A"
            case .deleted: "D"
            case .renamed: "R"
            case .copied: "C"
            case .typeChanged: "T"
            case .untracked: "?"
            case .conflicted: "U"
            }
        }
    }

    /// Whether the change is in the index (what the next commit gets).
    public enum Staging: String, Codable, Hashable, Sendable {
        /// Nothing staged.
        case none
        /// Some staged, more changes in the working tree.
        case partial
        /// Everything staged.
        case full
    }

    /// Path relative to the repository (the new path for renames).
    public var path: String
    /// The path before a rename or copy.
    public var originalPath: String?
    /// git's X letter: index vs HEAD (`.` = unchanged). `?` for untracked files.
    public var indexLetter: Character
    /// git's Y letter: working tree vs index (`.` = unchanged).
    public var worktreeLetter: Character
    /// File modes in HEAD, the index and the working tree (octal, e.g. `100644`), when git reports them.
    public var modes: [String]

    public var id: String { path }

    public init(path: String, originalPath: String? = nil, indexLetter: Character, worktreeLetter: Character, modes: [String] = []) {
        self.path = path
        self.originalPath = originalPath
        self.indexLetter = indexLetter
        self.worktreeLetter = worktreeLetter
        self.modes = modes
    }

    public var isUntracked: Bool { indexLetter == "?" }
    public var isConflicted: Bool { indexLetter == "U" || worktreeLetter == "U" || (indexLetter == "A" && worktreeLetter == "A")
        || (indexLetter == "D" && worktreeLetter == "D") }
    public var hasStagedChanges: Bool { !isUntracked && !isConflicted && indexLetter != "." }
    public var hasUnstagedChanges: Bool { isUntracked || isConflicted || worktreeLetter != "." }

    public var staging: Staging {
        if isUntracked || isConflicted { return .none }
        switch (hasStagedChanges, hasUnstagedChanges) {
        case (true, false): return .full
        case (true, true): return .partial
        default: return .none
        }
    }

    public var kind: Kind {
        if isUntracked { return .untracked }
        if isConflicted { return .conflicted }
        // The staged change describes the file best once something is staged; otherwise the working-tree change.
        let letter = indexLetter != "." ? indexLetter : worktreeLetter
        switch letter {
        case "A": return .added
        case "D": return .deleted
        case "R": return .renamed
        case "C": return .copied
        case "T": return .typeChanged
        default: return .modified
        }
    }

    /// Only the file mode changed (e.g. made executable).
    public var modeChanged: Bool {
        modes.count == 3 && Set(modes.filter { $0 != "000000" }).count > 1
    }

    public var fileName: String { (path as NSString).lastPathComponent }
    public var directory: String {
        let directory = (path as NSString).deletingLastPathComponent
        return directory.isEmpty ? "" : directory + "/"
    }
}

/// One repository's working state, read from `git status --porcelain=v2 --branch -z`.
public struct RepoStatus: Hashable, Sendable {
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
    /// Every changed path, in git's order.
    public var changes: [FileChange]

    public init(branch: String?, headCommit: String?, upstream: String? = nil, ahead: Int? = nil, behind: Int? = nil,
                changes: [FileChange] = []) {
        self.branch = branch
        self.headCommit = headCommit
        self.upstream = upstream
        self.ahead = ahead
        self.behind = behind
        self.changes = changes
    }

    /// Paths with staged changes.
    public var staged: Int { changes.filter(\.hasStagedChanges).count }
    /// Paths with changes in the working tree that aren't staged (untracked and conflicted files excluded).
    public var unstaged: Int { changes.filter { !$0.isUntracked && !$0.isConflicted && $0.worktreeLetter != "." }.count }
    /// Untracked files.
    public var untracked: Int { changes.filter(\.isUntracked).count }
    /// Paths with unresolved conflicts.
    public var conflicted: Int { changes.filter(\.isConflicted).count }
    /// Distinct paths with any change.
    public var changedPaths: Int { changes.count }

    public var isDetached: Bool { branch == nil }
    /// The branch has an upstream configured, but its remote-tracking branch doesn't exist (deleted on the remote,
    /// or never fetched).
    public var upstreamIsGone: Bool { upstream != nil && ahead == nil }
    public var isClean: Bool { changes.isEmpty }

    public var head: HeadState {
        if let branch { return .branch(branch) }
        if let headCommit { return .detached(String(headCommit.prefix(7))) }
        return .unknown
    }

    /// Arguments for reading a repository's status, relative to the project root.
    ///
    /// Submodules are skipped (`--ignore-submodules=all`): each one gets its own status, and pointers are read
    /// separately, so nothing is scanned twice. `--untracked-files=all` lists every new file (so each can be shown,
    /// staged and diffed); folders git ignores are still skipped. It also overrides a repo's own
    /// `status.showUntrackedFiles`.
    public static func arguments(inRepository repository: String) -> [String] {
        GitRunner.arguments(inRepository: repository, [
            "status", "--porcelain=v2", "--branch", "-z", "--untracked-files=all", "--ignore-submodules=all",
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
            case UInt8(ascii: "1"):
                // "1 XY sub mH mI mW hH hI path"
                let (letters, rest) = try Self.split(field, fieldsBeforePath: 8)
                status.changes.append(FileChange(path: rest.path, indexLetter: letters.0, worktreeLetter: letters.1,
                                                 modes: Array(rest.fields[3...5])))
            case UInt8(ascii: "2"):
                // "2 XY sub mH mI mW hH hI Xscore path" + NUL + original path
                let (letters, rest) = try Self.split(field, fieldsBeforePath: 9)
                guard index < fields.endIndex, !fields[index].isEmpty else {
                    throw .malformed(String(decoding: field, as: UTF8.self))
                }
                let original = String(decoding: fields[index], as: UTF8.self)
                index += 1
                status.changes.append(FileChange(path: rest.path, originalPath: original, indexLetter: letters.0,
                                                 worktreeLetter: letters.1, modes: Array(rest.fields[3...5])))
            case UInt8(ascii: "u"):
                // "u XY sub m1 m2 m3 mW h1 h2 h3 path"
                let (letters, rest) = try Self.split(field, fieldsBeforePath: 10)
                status.changes.append(FileChange(path: rest.path, indexLetter: letters.0, worktreeLetter: letters.1))
            case UInt8(ascii: "?"):
                guard field.count > 2 else { throw .malformed(String(decoding: field, as: UTF8.self)) }
                status.changes.append(FileChange(path: String(decoding: field.dropFirst(2), as: UTF8.self),
                                                 indexLetter: "?", worktreeLetter: "?"))
            case UInt8(ascii: "!"):
                break  // ignored files (only with --ignored)
            default:
                throw .malformed(String(decoding: field, as: UTF8.self))
            }
        }
        guard sawBranchHead else { throw .missingBranchHeader }
        return status
    }

    /// Splits an entry into its space-separated fields and the path (which may itself contain spaces).
    private static func split(_ field: Data.SubSequence, fieldsBeforePath count: Int)
        throws(RepoStatusParseError) -> ((Character, Character), (fields: [String], path: String)) {
        let parts = field.split(separator: UInt8(ascii: " "), maxSplits: count, omittingEmptySubsequences: false)
        guard parts.count == count + 1, parts[1].count == 2, !parts[count].isEmpty else {
            throw .malformed(String(decoding: field, as: UTF8.self))
        }
        let letters = Array(parts[1])
        let fields = parts[0..<count].map { String(decoding: $0, as: UTF8.self) }
        return ((Character(UnicodeScalar(letters[0])), Character(UnicodeScalar(letters[1]))),
                (fields: fields, path: String(decoding: parts[count], as: UTF8.self)))
    }
}

public enum RepoStatusParseError: Error, Hashable, Sendable {
    /// git's output didn't have the expected shape (a newer git, or not porcelain v2).
    case malformed(String)
    /// `--branch` headers were missing.
    case missingBranchHeader
}
