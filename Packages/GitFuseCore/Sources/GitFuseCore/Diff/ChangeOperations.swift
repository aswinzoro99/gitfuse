import Foundation

/// git's own message for a failed command (shown verbatim, never parsed).
public struct GitCommandError: Error, Hashable, Sendable {
    public var commandLine: String
    public var message: String

    init(_ result: CommandResult?, fallback: String) {
        commandLine = result?.record.commandLine ?? ""
        let stderr = result?.stderrText.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        message = stderr.isEmpty ? (result.map { "\(fallback) (\($0.status))" } ?? fallback) : stderr
    }

    public init(commandLine: String, message: String) {
        self.commandLine = commandLine
        self.message = message
    }

    /// The command line cut to at most `limit` characters at a space, with " …" appended, for alerts: staging
    /// hundreds of files would otherwise list every path and push the alert's buttons off the screen. The Command
    /// log keeps the full command.
    public func commandLine(limit: Int) -> (text: String, isShortened: Bool) {
        Self.shorten(commandLine, limit: limit)
    }

    /// git's message cut the same way (a failing hook can print pages).
    public func message(limit: Int) -> (text: String, isShortened: Bool) {
        Self.shorten(message, limit: limit)
    }

    static func shorten(_ text: String, limit: Int) -> (text: String, isShortened: Bool) {
        guard text.count > limit else { return (text, false) }
        let head = text.prefix(limit)
        let cut = head.lastIndex(of: " ").map { head[..<$0] } ?? head
        return (cut + " …", true)
    }
}

// MARK: - Diffs

/// Loads the diff of one changed file: staged (index vs HEAD) or unstaged (working tree vs index, or the whole file
/// for an untracked one).
public struct DiffLoader: Sendable {
    public enum Side: String, Hashable, Sendable {
        case staged
        case unstaged
    }

    public enum Outcome: Hashable, Sendable {
        case diff(FileDiff)
        /// git printed nothing (e.g. only the other side has changes).
        case empty
        /// Larger than `maximumBytes`; not parsed.
        case tooLarge(bytes: Int)
    }

    /// Diffs bigger than this aren't shown (the owner gets a message instead of a frozen window).
    public static let maximumBytes = 32 * 1024 * 1024

    public let runner: GitRunner
    public let root: URL

    public init(runner: GitRunner, root: URL) {
        self.runner = runner
        self.root = root
    }

    /// Explicit options so the owner's diff settings (external diff tools, colors, no prefixes, relative paths)
    /// can't change the output format.
    static let formatOptions = ["--no-color", "--no-ext-diff", "--no-textconv", "--no-relative", "--src-prefix=a/",
                                "--dst-prefix=b/", "--unified=3"]

    public static func arguments(for change: FileChange, in repository: String, side: Side) -> [String] {
        if change.isUntracked {
            return GitRunner.arguments(inRepository: repository,
                                       ["diff"] + formatOptions + ["--no-index", "--", "/dev/null", change.path])
        }
        var arguments = ["--literal-pathspecs", "diff"] + formatOptions
        switch side {
        case .staged:
            arguments += ["--cached", "--find-renames", "--"] + [change.originalPath, change.path].compactMap { $0 }
        case .unstaged:
            arguments += ["--", change.path]
        }
        return GitRunner.arguments(inRepository: repository, arguments)
    }

    public func load(_ change: FileChange, in repository: String, side: Side,
                     action: ActionContext) async -> Result<Outcome, GitCommandError> {
        let arguments = Self.arguments(for: change, in: repository, side: side)
        // `diff --no-index` exits 1 when the files differ.
        let result = try? await runner.run(arguments, in: root, action: action, acceptedExitCodes: change.isUntracked ? [0, 1] : [0])
        guard let result, result.isAnswer else { return .failure(GitCommandError(result, fallback: "git diff failed")) }
        if result.stdout.count > Self.maximumBytes { return .success(.tooLarge(bytes: result.stdout.count)) }
        guard var diff = DiffParser.parse(result.stdout).first else { return .success(.empty) }
        if change.isUntracked { diff.newPath = change.path }
        return .success(.diff(diff))
    }
}

// MARK: - Staging

/// Stages and unstages files, hunks and submodule pointers (all `indexOnly` commands).
public struct Stager: Sendable {
    public let runner: GitRunner
    public let root: URL
    /// Where hunk patches are written (kept so the logged `git apply` command can be run again).
    public let patchDirectory: URL

    public init(runner: GitRunner, root: URL, patchDirectory: URL) {
        self.runner = runner
        self.root = root
        self.patchDirectory = patchDirectory
    }

    /// `git add -- <paths>` (new, modified and deleted files alike; a submodule path stages its checked-out commit).
    public func stage(_ paths: [String], in repository: String, action: ActionContext) async -> Result<Void, GitCommandError> {
        guard !paths.isEmpty else { return .success(()) }
        return await run(GitRunner.arguments(inRepository: repository, ["--literal-pathspecs", "add", "--"] + paths), action)
    }

    /// `git restore --staged -- <paths>`; before the first commit (nothing to restore from) `git rm --cached`.
    public func unstage(_ paths: [String], in repository: String, hasCommits: Bool,
                        action: ActionContext) async -> Result<Void, GitCommandError> {
        guard !paths.isEmpty else { return .success(()) }
        let command = hasCommits ? ["restore", "--staged", "--"] : ["rm", "--cached", "--quiet", "--"]
        return await run(GitRunner.arguments(inRepository: repository, ["--literal-pathspecs"] + command + paths), action)
    }

    /// Paths to pass for a change: renames need both the new and the old path.
    public static func paths(for change: FileChange) -> [String] {
        [change.path, change.originalPath].compactMap { $0 }
    }

    /// Stages one hunk of an unstaged diff (`git apply --cached`), or unstages one hunk of a staged diff
    /// (`git apply --cached --reverse`).
    public func apply(_ hunk: Hunk, of diff: FileDiff, in repository: String, reverse: Bool,
                      action: ActionContext) async -> Result<Void, GitCommandError> {
        let file = patchDirectory.appending(path: "\(UUID().uuidString).patch")
        do {
            try FileManager.default.createDirectory(at: patchDirectory, withIntermediateDirectories: true)
            try diff.patch(for: hunk).write(to: file)
        } catch {
            return .failure(GitCommandError(commandLine: "", message: "GitFuse couldn't write the patch file: \(error.localizedDescription)"))
        }
        var arguments = ["apply", "--cached"]
        if reverse { arguments.append("--reverse") }
        arguments.append(file.path)
        return await run(GitRunner.arguments(inRepository: repository, arguments), action)
    }

    /// Stages (or, with `reverse`, unstages) a patch built from selected lines (`FileDiff.patch(for:selecting:reverse:)`),
    /// with `git apply --cached --recount` so git recounts the hunk's lines.
    public func apply(patch: Data, in repository: String, reverse: Bool, action: ActionContext) async -> Result<Void, GitCommandError> {
        let file = patchDirectory.appending(path: "\(UUID().uuidString).patch")
        do {
            try FileManager.default.createDirectory(at: patchDirectory, withIntermediateDirectories: true)
            try patch.write(to: file)
        } catch {
            return .failure(GitCommandError(commandLine: "", message: "GitFuse couldn't write the patch file: \(error.localizedDescription)"))
        }
        var arguments = ["apply", "--cached", "--recount"]
        if reverse { arguments.append("--reverse") }
        arguments.append(file.path)
        return await run(GitRunner.arguments(inRepository: repository, arguments), action)
    }

    /// Deletes patch files older than `days`.
    public static func prunePatches(in directory: URL, olderThan days: Int = 30, now: Date = .now) {
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where file.pathExtension == "patch" {
            let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? now
            if date < cutoff { try? FileManager.default.removeItem(at: file) }
        }
    }

    private func run(_ arguments: [String], _ action: ActionContext) async -> Result<Void, GitCommandError> {
        let result: CommandResult
        do {
            result = try await runner.run(arguments, in: root, action: action)
        } catch {
            return .failure(GitCommandError(commandLine: "", message: "\(error)"))
        }
        return result.succeeded ? .success(()) : .failure(GitCommandError(result, fallback: "git failed"))
    }
}

// MARK: - Discarding

/// Builds the plan that throws away changes, and keeps a copy of every affected file first.
public enum Discarder {
    public struct Item: Hashable, Sendable {
        public var repository: String
        public var change: FileChange

        public init(repository: String, change: FileChange) {
            self.repository = repository
            self.change = change
        }
    }

    /// One `restore` step per repository for tracked changes (back to the last commit, staged and unstaged), then one
    /// `clean -f` step for new files. Before a repository's first commit, staged new files are unstaged with
    /// `rm --cached` and then cleaned. Untracked folders (nested repositories) are left alone.
    public static func plan(_ items: [Item], projectRoot: URL, repositoriesWithoutCommits: Set<String> = [],
                            rootName: String) -> Plan {
        var steps: [PlanStep] = []
        let byRepository = Dictionary(grouping: items.filter { !$0.change.path.hasSuffix("/") }, by: \.repository)
        for repository in byRepository.keys.sorted() {
            let changes = byRepository[repository]!.map(\.change)
            let name = repository.isEmpty ? rootName : repository
            let tracked = changes.filter { !$0.isUntracked }
            var untracked = changes.filter(\.isUntracked).map(\.path)
            if !tracked.isEmpty {
                let paths = tracked.flatMap(Stager.paths(for:))
                if repositoriesWithoutCommits.contains(repository) {
                    steps.append(PlanStep(repository: repository, arguments: ["--literal-pathspecs", "rm", "--cached", "--quiet", "--"] + paths,
                                          explanation: "Unstage \(count(tracked.count)) in \(name) (it has no commits yet).",
                                          risk: .caution))
                    untracked += tracked.map(\.path)
                } else {
                    steps.append(PlanStep(
                        repository: repository,
                        arguments: ["--literal-pathspecs", "restore", "--source=HEAD", "--staged", "--worktree", "--"] + paths,
                        explanation: "Put \(count(tracked.count)) in \(name) back to the last commit, staged and unstaged changes alike.",
                        risk: .destructive
                    ))
                }
            }
            if !untracked.isEmpty {
                steps.append(PlanStep(repository: repository, arguments: ["--literal-pathspecs", "clean", "-f", "--"] + untracked,
                                      explanation: "Delete \(count(untracked.count, new: true)) in \(name).", risk: .destructive))
            }
        }
        let total = items.count
        return Plan(title: total == 1 ? "Discard changes to \(items[0].change.fileName)" : "Discard changes to \(total) files",
                    projectRoot: projectRoot, steps: steps)
    }

    private static func count(_ files: Int, new: Bool = false) -> String {
        let noun = new ? (files == 1 ? "new file" : "new files") : (files == 1 ? "file" : "files")
        return "\(files) \(noun)"
    }

    /// Copies every affected file that exists in the working tree into one folder (keeping repo-relative paths) and
    /// moves that folder to the Trash. Returns the folder's location in the Trash.
    ///
    /// - Parameter trash: Moves a URL to the Trash and returns where it ended up (tests pass a temporary folder).
    public static func backUp(_ items: [Item], projectRoot: URL, rootName: String, date: Date = .now,
                              trash: (URL) throws -> URL = Discarder.moveToTrash) throws -> URL? {
        let stamp = date.formatted(.iso8601.year().month().day().dateTimeSeparator(.space).time(includingFractionalSeconds: false))
            .replacingOccurrences(of: ":", with: ".")
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "GitFuse discarded \(rootName) \(stamp)", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: folder)
        var copied = 0
        for item in items {
            let repositoryFolder = item.repository.isEmpty ? projectRoot : projectRoot.appending(path: item.repository)
            let source = repositoryFolder.appending(path: item.change.path)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: source.path, isDirectory: &isDirectory), !isDirectory.boolValue else { continue }
            let destination = folder.appending(path: item.repository.isEmpty ? rootName : item.repository)
                .appending(path: item.change.path)
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: source, to: destination)
            copied += 1
        }
        guard copied > 0 else { return nil }
        return try trash(folder)
    }

    public static func moveToTrash(_ url: URL) throws -> URL {
        var resulting: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
        return (resulting as URL?) ?? url
    }
}

// MARK: - Running an approved plan

/// The result of running a plan's steps in order.
public struct PlanRunResult: Sendable {
    /// Results of the steps that ran, in order.
    public var results: [CommandResult]
    /// The step that failed (nothing after it ran), or nil when every step succeeded.
    public var failedStep: PlanStep?
    public var failure: GitCommandError?

    public var succeeded: Bool { failedStep == nil }
}

extension ApprovedPlan {
    /// Runs the steps in order and stops at the first failure. (Phase 4 adds live progress and the plan card.)
    public func run(with runner: GitRunner, action: ActionContext) async -> PlanRunResult {
        var outcome = PlanRunResult(results: [], failedStep: nil, failure: nil)
        for step in plan.steps {
            do {
                let result = try await runner.run(step, of: self, action: action)
                outcome.results.append(result)
                if !result.succeeded {
                    outcome.failedStep = step
                    outcome.failure = GitCommandError(result, fallback: "git failed")
                    break
                }
            } catch {
                outcome.failedStep = step
                outcome.failure = GitCommandError(commandLine: step.gitArguments.joined(separator: " "), message: "\(error)")
                break
            }
        }
        return outcome
    }
}

// MARK: - Commit summaries

/// A commit as a list row: subject, author, date.
public struct CommitSummary: Codable, Hashable, Sendable, Identifiable {
    public var hash: String
    public var shortHash: String
    public var subject: String
    public var author: String
    public var date: Date

    public var id: String { hash }
}

public enum CommitSummaryLoader {
    /// Commits in `range` (e.g. `a..b`), newest first, at most `limit` (`hasMore` says whether there were more).
    public static func load(_ range: String, in repository: String, root: URL, runner: GitRunner, limit: Int = 20,
                            action: ActionContext) async -> Result<(commits: [CommitSummary], hasMore: Bool), GitCommandError> {
        let arguments = GitRunner.arguments(inRepository: repository, [
            "log", "--no-show-signature", "--no-color", "-z", "--format=%H%x1f%h%x1f%s%x1f%an%x1f%at", "-n", "\(limit + 1)",
            range, "--",
        ])
        let result = try? await runner.run(arguments, in: root, action: action)
        guard let result, result.succeeded else { return .failure(GitCommandError(result, fallback: "git log failed")) }
        let commits = parse(result.stdout)
        return .success((Array(commits.prefix(limit)), commits.count > limit))
    }

    static func parse(_ output: Data) -> [CommitSummary] {
        output.split(separator: 0).compactMap { record in
            let fields = record.split(separator: 0x1F, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
            guard fields.count == 5, let seconds = TimeInterval(fields[4].trimmingCharacters(in: .whitespacesAndNewlines)) else {
                return nil
            }
            return CommitSummary(hash: fields[0].trimmingCharacters(in: .whitespacesAndNewlines), shortHash: fields[1],
                                 subject: fields[2], author: fields[3], date: Date(timeIntervalSince1970: seconds))
        }
    }
}
