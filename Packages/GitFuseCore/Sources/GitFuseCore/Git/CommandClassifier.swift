/// How much a git command can change. Decides whether `GitRunner` may run it directly (CLAUDE.md → rule 3).
public enum CommandClass: String, Codable, Sendable, CaseIterable, Comparable {
    /// Reads only (status, log, diff, rev-parse…). Runs freely, with `GIT_OPTIONAL_LOCKS=0`.
    case readOnly
    /// Changes only the index (stage/unstage). Runs on user action, always logged.
    case indexOnly
    /// Contacts a remote but never changes branches, the index or working files (fetch, ls-remote).
    case network
    /// Changes history, refs, working files, config or a remote. Only runs from an approved `Plan`.
    case historyOrRemote

    public static func < (lhs: CommandClass, rhs: CommandClass) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }
}

public struct CommandClassification: Hashable, Sendable {
    public var commandClass: CommandClass
    /// Loses work or rewrites shared history (`reset --hard`, `clean -f`, `push --force`, `branch -D`, discarding
    /// changes…). Needs an extra explicit confirmation (CLAUDE.md → rule 8).
    public var isDestructive: Bool
    /// The git subcommand after global options, e.g. `status` for `git -C libs/core status`.
    public var subcommand: String?
}

/// Classifies git argument vectors (everything after the `git` executable).
///
/// The classifier is an allow-list: a subcommand or option it doesn't recognise makes the command `historyOrRemote`,
/// so an unknown command can only ever run from an approved plan. Destructive detection leans the other way: when in
/// doubt (e.g. an abbreviated long option such as `--forc`), a command counts as destructive.
public enum CommandClassifier {
    public static func classify(_ arguments: [String]) -> CommandClassification {
        guard let (subcommand, tail) = splitGlobalOptions(arguments) else {
            return CommandClassification(commandClass: .historyOrRemote, isDestructive: false, subcommand: nil)
        }
        guard let subcommand else {
            // `git --version`, `git --exec-path`, bare `git`: informational only.
            return CommandClassification(commandClass: .readOnly, isDestructive: false, subcommand: nil)
        }
        let (commandClass, destructive) = rule(for: subcommand, Tail(tail))
        return CommandClassification(commandClass: commandClass, isDestructive: destructive, subcommand: subcommand)
    }

    // MARK: - Global options

    private static let globalFlags: Set<String> = [
        "-p", "--paginate", "-P", "--no-pager", "--no-replace-objects", "--no-lazy-fetch", "--no-optional-locks",
        "--no-advice", "--bare", "--literal-pathspecs", "--glob-pathspecs", "--noglob-pathspecs", "--icase-pathspecs",
    ]
    private static let globalInfoFlags: Set<String> = [
        "--version", "-v", "--help", "-h", "--exec-path", "--html-path", "--man-path", "--info-path",
    ]
    private static let globalValueOptions: Set<String> = [
        "-C", "-c", "--git-dir", "--work-tree", "--namespace", "--config-env", "--super-prefix",
    ]

    /// Returns the subcommand (nil for informational invocations) and its arguments, or nil when a global option
    /// isn't recognised.
    private static func splitGlobalOptions(_ arguments: [String]) -> (String?, ArraySlice<String>)? {
        var index = arguments.startIndex
        while index < arguments.endIndex {
            let token = arguments[index]
            guard token.hasPrefix("-") else {
                return (token, arguments[(index + 1)...])
            }
            if globalFlags.contains(token) {
                index += 1
            } else if globalInfoFlags.contains(token) {
                index += 1
            } else if globalValueOptions.contains(token) {
                guard index + 1 < arguments.endIndex else { return nil }  // option without its value
                index += 2
            } else if let name = token.split(separator: "=", maxSplits: 1).first.map(String.init),
                      token.contains("="), globalValueOptions.contains(name) || name == "--exec-path" {
                index += 1
            } else {
                return nil
            }
        }
        return (nil, [])
    }

    // MARK: - Subcommands

    private static let alwaysReadOnly: Set<String> = [
        "status", "rev-parse", "rev-list", "ls-files", "ls-tree", "cat-file", "for-each-ref", "merge-base", "describe",
        "blame", "annotate", "shortlog", "name-rev", "cherry", "range-diff", "check-ignore", "check-attr",
        "check-ref-format", "check-mailmap", "var", "version", "help", "count-objects", "show-ref", "whatchanged",
        "diff-tree", "diff-index", "diff-files", "verify-commit", "verify-tag", "show-branch", "get-tar-commit-id",
        // Writes the merge result as objects but never touches refs, the index or the working tree.
        "merge-tree",
    ]

    private static func rule(for subcommand: String, _ tail: Tail) -> (CommandClass, Bool) {
        if alwaysReadOnly.contains(subcommand) { return (.readOnly, false) }

        switch subcommand {
        case "log", "show", "diff":
            return (tail.has("--output") ? .historyOrRemote : .readOnly, false)
        case "grep":
            return (tail.has("--open-files-in-pager", short: "O") ? .historyOrRemote : .readOnly, false)
        case "hash-object":
            return (tail.has(short: "w") ? .historyOrRemote : .readOnly, false)

        case "add", "stage":
            return (tail.has("--dry-run", short: "n") ? .readOnly : .indexOnly, false)
        case "update-index":
            return (.indexOnly, false)
        case "rm":
            if tail.has("--dry-run", short: "n") { return (.readOnly, false) }
            if tail.has("--cached") { return (.indexOnly, false) }
            return (.historyOrRemote, tail.hasDestructive("--force", short: "f"))
        case "restore":
            let staged = tail.has("--staged", short: "S")
            let worktree = tail.has("--worktree", short: "W")
            if staged && !worktree { return (.indexOnly, false) }
            return (.historyOrRemote, true)  // restoring the working tree discards changes
        case "reset":
            return resetRule(tail)
        case "apply":
            if tail.has("--check") || tail.has("--stat") || tail.has("--numstat") || tail.has("--summary"),
               !tail.has("--apply") {
                return (.readOnly, false)
            }
            if tail.has("--cached"), !tail.has("--index") { return (.indexOnly, false) }
            return (.historyOrRemote, false)

        case "config":
            return (configIsRead(tail) ? .readOnly : .historyOrRemote, false)
        case "branch":
            return branchRule(tail)
        case "tag":
            return tagRule(tail)
        case "remote":
            return remoteRule(tail)
        case "stash":
            switch tail.firstPositional {
            case "list", "show": return (.readOnly, false)
            case "drop", "clear": return (.historyOrRemote, true)
            default: return (.historyOrRemote, false)
            }
        case "submodule":
            switch tail.firstPositional {
            case nil, "status", "summary": return (.readOnly, false)
            case "deinit", "update": return (.historyOrRemote, tail.hasDestructive("--force", short: "f"))
            default: return (.historyOrRemote, false)
            }
        case "worktree":
            switch tail.firstPositional {
            case "list": return (.readOnly, false)
            case "remove": return (.historyOrRemote, tail.hasDestructive("--force", short: "f"))
            default: return (.historyOrRemote, false)
            }
        case "reflog":
            switch tail.firstPositional {
            case "expire", "delete", "drop": return (.historyOrRemote, true)
            case "write": return (.historyOrRemote, false)
            default: return (.readOnly, false)  // `git reflog`, `reflog show`, `reflog exists`, `reflog <ref>`
            }
        case "symbolic-ref":
            if tail.has("--delete", short: "d") { return (.historyOrRemote, true) }
            return (tail.positionals(valueOptions: ["-m"]).count <= 1 ? .readOnly : .historyOrRemote, false)
        case "notes":
            switch tail.firstPositional {
            case nil, "list", "show": return (.readOnly, false)
            default: return (.historyOrRemote, false)
            }
        case "sparse-checkout":
            return (tail.firstPositional == "list" ? .readOnly : .historyOrRemote, false)
        case "lfs":
            switch tail.firstPositional {
            case "version", "env", "ls-files", "status": return (.readOnly, false)
            case "fetch", "locks": return (.network, false)
            default: return (.historyOrRemote, false)
            }
        case "clean":
            if tail.has("--dry-run", short: "n") { return (.readOnly, false) }
            return (.historyOrRemote, true)

        case "ls-remote":
            return (.network, false)
        case "fetch":
            return fetchRule(tail)

        case "checkout":
            let destructive = tail.hasDestructive("--force", short: "f") || tail.hasSeparator
                || tail.has("--ours") || tail.has("--theirs") || tail.has("--patch", short: "p") || tail.has(short: "B")
            return (.historyOrRemote, destructive)
        case "switch":
            let destructive = tail.hasDestructive("--force", short: "f") || tail.hasDestructive("--discard-changes")
                || tail.hasDestructive("--force-create", short: "C")
            return (.historyOrRemote, destructive)
        case "push":
            return (.historyOrRemote, pushIsDestructive(tail))
        case "update-ref":
            return (.historyOrRemote, tail.has(short: "d"))
        case "gc":
            return (.historyOrRemote, tail.tokens.contains { $0 == "--prune=now" || $0 == "--prune=all" })
        case "prune", "filter-branch", "filter-repo":
            return (.historyOrRemote, true)

        default:
            // commit, merge, rebase, cherry-pick, revert, pull, clone, init, mv, am, bisect, … and anything unknown.
            return (.historyOrRemote, false)
        }
    }

    private static func resetRule(_ tail: Tail) -> (CommandClass, Bool) {
        if tail.hasDestructive("--hard") { return (.historyOrRemote, true) }
        if ["--soft", "--mixed", "--merge", "--keep"].contains(where: { tail.has($0) }) { return (.historyOrRemote, false) }
        // `git reset -- <paths>` and plain `git reset` only unstage. `git reset <x>` is ambiguous (commit or path)
        // without `--`, so it counts as moving HEAD.
        if tail.hasSeparator || tail.has("--pathspec-from-file") || tail.positionals(valueOptions: []).isEmpty {
            return (.indexOnly, false)
        }
        return (.historyOrRemote, false)
    }

    private static func configIsRead(_ tail: Tail) -> Bool {
        let readActions = ["--get", "--get-all", "--get-regexp", "--get-urlmatch", "--list", "--get-color", "--get-colorbool"]
        let writeActions = [
            "--add", "--unset", "--unset-all", "--replace-all", "--rename-section", "--remove-section", "--edit",
        ]
        if writeActions.contains(where: { tail.has($0) }) || tail.has(short: "e") { return false }
        if readActions.contains(where: { tail.has($0) }) || tail.has(short: "l") { return true }
        let positionals = tail.positionals(valueOptions: [
            "-f", "--file", "--blob", "--type", "--default", "--comment", "--value", "--url",
        ])
        switch positionals.first {
        case "get", "list": return true
        case "set", "unset", "rename-section", "remove-section", "edit": return false
        default: return positionals.count == 1  // legacy `git config user.name` reads; `git config k v` writes
        }
    }

    private static func branchRule(_ tail: Tail) -> (CommandClass, Bool) {
        let destructive = tail.has(short: "D") || tail.has(short: "M") || tail.has(short: "C")
            || tail.hasDestructive("--force", short: "f")
        let listing = tail.isListing(
            flags: [
                "--list", "-a", "--all", "-r", "--remotes", "-v", "-vv", "--verbose", "--show-current", "--color",
                "--no-color", "--column", "--no-column", "--no-abbrev", "-i", "--ignore-case", "--omit-empty", "-q",
            ],
            valueOptions: ["--format", "--sort", "--contains", "--no-contains", "--merged", "--no-merged", "--points-at",
                           "--abbrev"],
            listFlag: ("--list", "l"),
            allowedShortCluster: "lavrqi"
        )
        return (listing ? .readOnly : .historyOrRemote, destructive)
    }

    private static func tagRule(_ tail: Tail) -> (CommandClass, Bool) {
        if tail.has("--verify", short: "v") { return (.readOnly, false) }
        let listing = tail.isListing(
            flags: ["--list", "--column", "--no-column", "-i", "--ignore-case", "--color", "--no-color", "--omit-empty"],
            valueOptions: ["--sort", "--format", "--contains", "--no-contains", "--merged", "--no-merged", "--points-at"],
            listFlag: ("--list", "l"),
            allowedShortCluster: "lin0123456789"
        )
        return (listing ? .readOnly : .historyOrRemote, tail.hasDestructive("--force", short: "f"))
    }

    private static func remoteRule(_ tail: Tail) -> (CommandClass, Bool) {
        switch tail.firstPositional {
        case nil:
            return (tail.tokens.allSatisfy { $0 == "-v" || $0 == "--verbose" } ? .readOnly : .historyOrRemote, false)
        case "get-url":
            return (.readOnly, false)
        case "show":
            return (tail.has(short: "n") ? .readOnly : .network, false)  // without -n it queries the remote
        case "update":
            return (.network, false)
        default:
            return (.historyOrRemote, false)
        }
    }

    private static func fetchRule(_ tail: Tail) -> (CommandClass, Bool) {
        if tail.has("--update-head-ok", short: "u") { return (.historyOrRemote, false) }
        let positionals = tail.positionals(valueOptions: [
            "--depth", "--deepen", "--shallow-since", "--shallow-exclude", "-j", "--jobs", "--upload-pack",
            "-o", "--server-option", "--negotiation-tip", "--refmap", "--submodule-prefix",
        ])
        // The first positional is the remote; the rest are refspecs. A refspec that writes outside refs/remotes/
        // (e.g. `main:main`) moves local branches, so it is no longer a plain network read.
        for refspec in positionals.dropFirst() {
            guard let colon = refspec.firstIndex(of: ":") else { continue }
            let destination = refspec[refspec.index(after: colon)...]
            if !destination.isEmpty, !destination.hasPrefix("refs/remotes/") { return (.historyOrRemote, false) }
        }
        return (.network, false)
    }

    private static func pushIsDestructive(_ tail: Tail) -> Bool {
        if tail.hasDestructive("--force", short: "f") || tail.hasDestructive("--force-with-lease")
            || tail.hasDestructive("--mirror") || tail.hasDestructive("--delete", short: "d")
            || tail.hasDestructive("--prune") {
            return true
        }
        let positionals = tail.positionals(valueOptions: ["-o", "--push-option", "--repo", "--receive-pack", "--exec"])
        return positionals.dropFirst().contains { $0.hasPrefix("+") || $0.hasPrefix(":") }
    }
}

// MARK: - Argument helpers

/// The arguments after the subcommand, split at `--`.
private struct Tail {
    let tokens: [String]
    let options: [String]
    let hasSeparator: Bool

    init(_ slice: ArraySlice<String>) {
        tokens = Array(slice)
        if let separator = tokens.firstIndex(of: "--") {
            options = Array(tokens[..<separator])
            hasSeparator = true
        } else {
            options = tokens
            hasSeparator = false
        }
    }

    /// Exact long option (`--cached`, `--output=x`) or a short flag inside a cluster (`-n`, `-fdx`).
    func has(_ long: String? = nil, short: Character? = nil) -> Bool {
        options.contains { token in
            if let long, token == long || token.hasPrefix(long + "=") { return true }
            if let short, isShortCluster(token), token.dropFirst().contains(short) { return true }
            return false
        }
    }

    /// Like `has`, but also matches abbreviations git accepts (`--forc` for `--force`), so destructive options can't
    /// slip through by being shortened.
    func hasDestructive(_ long: String, short: Character? = nil) -> Bool {
        if has(long, short: short) { return true }
        return options.contains { token in
            guard token.hasPrefix("--"), !token.hasPrefix("--no-") else { return false }
            let name = token.split(separator: "=", maxSplits: 1).first.map(String.init) ?? token
            return name.count >= 4 && long.hasPrefix(name)
        }
    }

    var firstPositional: String? { options.first { !$0.hasPrefix("-") } }

    /// Positional arguments before `--`, skipping the value that follows each option in `valueOptions`.
    func positionals(valueOptions: Set<String>) -> [String] {
        var result: [String] = []
        var skipNext = false
        for token in options {
            if skipNext { skipNext = false; continue }
            if valueOptions.contains(token) { skipNext = true; continue }
            if !token.hasPrefix("-") { result.append(token) }
        }
        return result
    }

    /// True when every option is a known listing option. Positional patterns are allowed only with the list flag.
    func isListing(
        flags: Set<String>, valueOptions: Set<String>, listFlag: (long: String, short: Character),
        allowedShortCluster: String
    ) -> Bool {
        var positionalCount = 0
        var listRequested = false
        var index = options.startIndex
        while index < options.endIndex {
            let token = options[index]
            index += 1
            if token == listFlag.long { listRequested = true; continue }
            if flags.contains(token) { continue }
            if valueOptions.contains(token) {
                if index < options.endIndex, !options[index].hasPrefix("-") { index += 1 }
                continue
            }
            if let name = token.split(separator: "=", maxSplits: 1).first, token.contains("="),
               valueOptions.contains(String(name)) || flags.contains(String(name)) {
                continue
            }
            if isShortCluster(token), token.dropFirst().allSatisfy({ allowedShortCluster.contains($0) }) {
                if token.dropFirst().contains(listFlag.short) { listRequested = true }
                continue
            }
            if !token.hasPrefix("-") { positionalCount += 1; continue }
            return false
        }
        return positionalCount == 0 || listRequested
    }

    private func isShortCluster(_ token: String) -> Bool {
        token.count >= 2 && token.hasPrefix("-") && !token.hasPrefix("--")
            && token.dropFirst().allSatisfy { $0.isLetter || $0.isNumber }
    }
}
