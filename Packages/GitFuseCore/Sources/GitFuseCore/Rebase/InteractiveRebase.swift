import Foundation

/// Squash, fixup, drop, reorder and reword commits that aren't pushed yet, with `git rebase -i`.
///
/// git normally opens an editor twice: for the todo list, and for each new message. GitFuse writes both itself and
/// shows them on the plan card:
/// - the todo list goes in through `GIT_SEQUENCE_EDITOR="cp '<todo file>'"` (git "edits" its list by copying ours over it);
/// - a new message is applied right after its commit with an `exec git commit --amend --only -F '<message file>'` line
///   in that list (a plain `reword` would open an editor);
/// - `GIT_EDITOR=true` accepts git's combined message for a squash.
/// The files live in Application Support (never in the repository) until the rebase is done.
public enum InteractiveRebase {
    public enum Action: String, CaseIterable, Hashable, Sendable {
        /// Keep the commit as it is (or with a new message).
        case pick
        /// Combine with the older commit before it; both messages are kept (and can be edited).
        case squash
        /// Combine with the older commit before it, keeping only that commit's message.
        case fixup
        /// Remove the commit and its changes.
        case drop
    }

    public struct Item: Identifiable, Hashable, Sendable {
        public var hash: String
        public var subject: String
        /// The full original message.
        public var message: String
        public var author: String
        public var date: Date
        public var action: Action = .pick
        /// A new message for this commit (or, for a commit others are squashed into, for the combined commit).
        public var newMessage: String?

        public var id: String { hash }
        public var shortHash: String { String(hash.prefix(7)) }

        public init(hash: String, subject: String, message: String, author: String, date: Date, action: Action = .pick,
                    newMessage: String? = nil) {
            self.hash = hash
            self.subject = subject
            self.message = message
            self.author = author
            self.date = date
            self.action = action
            self.newMessage = newMessage
        }
    }

    /// The commits from one commit up to HEAD, oldest first (the order git applies them in).
    public struct Range: Equatable, Sendable {
        /// The commit they're replayed onto; nil when the oldest is the repository's first commit (`--root`).
        public var base: String?
        public var items: [Item]
    }

    public enum LoadError: Error, Equatable, Sendable {
        /// Commits in the range are already on a remote: rewriting them isn't offered.
        case pushed(Int)
        /// A merge commit is in the range; `rebase -i` would flatten it.
        case containsMerge
        case notOnCurrentBranch
        case tooMany(Int)
        case git(String)
    }

    public static let maximumCommits = 300

    /// The commits from `commit` (included) up to HEAD, if all of them are unpushed and none is a merge.
    public static func load(from commit: String, repository: String, root: URL, runner: GitRunner,
                            action: ActionContext) async -> Result<Range, LoadError> {
        let reader = GitReader(runner: runner, root: root, action: action)
        guard await reader.isAncestor(repository, commit, "HEAD") == true else { return .failure(.notOnCurrentBranch) }
        let parent = await reader.run(repository, ["rev-parse", "--verify", "--quiet", commit + "^"], accepted: [0, 1])
            .flatMap { $0.succeeded ? $0.trimmedStdout : nil }
        let range = parent.map { "\($0)..HEAD" } ?? "HEAD"
        let pushed = await HistoryRewriteCheck.pushedCommits(after: parent, repository: repository, root: root, runner: runner,
                                                             action: action)
        if let pushed, pushed > 0 { return .failure(.pushed(pushed)) }
        if let merges = await reader.text(repository, ["rev-list", "--count", "--min-parents=2", range]).flatMap(Int.init), merges > 0 {
            return .failure(.containsMerge)
        }
        guard let result = await reader.run(repository, ["log", "--no-show-signature", "--no-color", "-z", "--reverse", "-n", "\(maximumCommits + 1)",
                                                         "--format=%H%x1f%an%x1f%at%x1f%s%x1f%B", range, "--"]),
              result.succeeded
        else { return .failure(.git("git log failed")) }
        let items = result.stdout.split(separator: 0).compactMap { record -> Item? in
            let fields = record.split(separator: 0x1F, maxSplits: 4, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
            guard fields.count == 5, let seconds = TimeInterval(fields[2]) else { return nil }
            return Item(hash: fields[0].trimmingCharacters(in: .whitespacesAndNewlines), subject: fields[3],
                        message: fields[4].trimmingCharacters(in: .whitespacesAndNewlines), author: fields[1],
                        date: Date(timeIntervalSince1970: seconds))
        }
        // `--reverse` applies after `-n`, so with too many commits the list would start at the wrong one.
        if items.count > maximumCommits { return .failure(.tooMany(items.count)) }
        return .success(Range(base: parent, items: items))
    }

    // MARK: - Checking and describing

    /// Why the edited list can't be run, if anything.
    public static func problems(_ items: [Item]) -> [String] {
        var problems: [String] = []
        let kept = items.filter { $0.action != .drop }
        if kept.isEmpty { problems.append("Every commit is dropped. Keep at least one (or use Reset to Here instead).") }
        if let oldest = kept.first, oldest.action == .squash || oldest.action == .fixup {
            problems.append("“\(oldest.subject)” is the oldest commit kept, so there's no older commit to combine it into.")
        }
        for item in items where item.newMessage?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true {
            problems.append("“\(item.subject)” has an empty message.")
        }
        return problems
    }

    /// Whether the list changes anything at all.
    public static func changesSomething(_ items: [Item], original: [Item]) -> Bool {
        items.map(\.hash) != original.map(\.hash) || items.contains { $0.action != .pick || $0.newMessage != nil }
    }

    /// The message a kept commit ends up with: its new one, or what git makes by itself (its own message plus those
    /// of the commits squashed into it, oldest first; fixups add nothing).
    public static func resultingMessage(of head: Item, in items: [Item]) -> String {
        if let message = head.newMessage { return message }
        return ([head.message] + followers(of: head, in: items).filter { $0.action == .squash }.map(\.message)).joined(separator: "\n\n")
    }

    /// "2 squashed, 1 dropped, 1 new message, order changed".
    public static func summary(_ items: [Item], original: [Item]) -> String {
        var parts: [String] = []
        let squashed = items.filter { $0.action == .squash || $0.action == .fixup }.count
        let dropped = items.filter { $0.action == .drop }.count
        let reworded = items.filter { $0.newMessage != nil && $0.action != .drop }.count
        if squashed > 0 { parts.append("\(squashed) combined into older commits") }
        if dropped > 0 { parts.append("\(dropped) dropped") }
        if reworded > 0 { parts.append("\(reworded) new message\(reworded == 1 ? "" : "s")") }
        if items.map(\.hash) != original.map(\.hash) { parts.append("order changed") }
        return parts.isEmpty ? "No changes" : parts.joined(separator: ", ")
    }

    // MARK: - Todo list and plan

    /// git's todo list (oldest first). `messageFiles` maps a commit to the file holding the message its group gets.
    public static func todo(_ items: [Item], messageFiles: [String: URL]) -> String {
        var lines: [String] = []
        // A group is a kept commit plus the squash/fixup commits after it (a dropped commit in between doesn't end it,
        // as in git). Its new message, if any, is applied with an exec line once the group is complete.
        var pendingExec: String?
        for item in items {
            if item.action == .pick, let exec = pendingExec {
                lines.append(exec)
                pendingExec = nil
            }
            if item.action == .pick { pendingExec = messageFiles[item.hash].map(execLine) }
            lines.append("\(item.action.rawValue) \(item.hash) \(item.subject)")
        }
        if let exec = pendingExec { lines.append(exec) }
        return lines.joined(separator: "\n") + "\n"
    }

    static func execLine(_ file: URL) -> String {
        "exec git commit --amend --only --quiet --cleanup=strip -F \(ShellQuoting.quote(file.path))"
    }

    /// New messages: set on a kept commit, they apply to it together with whatever is squashed into it.
    static func newMessages(_ items: [Item]) -> [String: String] {
        var result: [String: String] = [:]
        for item in items where item.action == .pick {
            if let message = item.newMessage { result[item.hash] = message }
        }
        return result
    }

    /// The kept commit `item` is combined into (itself when it's kept), skipping dropped ones like git does.
    public static func groupHead(of item: Item, in items: [Item]) -> Item? {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return nil }
        if item.action == .pick { return item }
        guard item.action != .drop else { return nil }
        return items[..<index].last { $0.action == .pick }
    }

    /// The commits combined into `head`, in order.
    public static func followers(of head: Item, in items: [Item]) -> [Item] {
        guard let index = items.firstIndex(where: { $0.id == head.id }) else { return [] }
        return Array(items[(index + 1)...].prefix { $0.action != .pick }.filter { $0.action == .squash || $0.action == .fixup })
    }

    /// Writes the todo list and messages into `folder` and returns the plan (one `git rebase -i` step) plus the
    /// todo text for the plan card.
    public static func plan(_ items: [Item], base: String?, original: [Item], repository: String, root: URL, repositoryName: String,
                            branch: String?, folder: URL) throws -> (plan: Plan, todo: String) {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var messageFiles: [String: URL] = [:]
        for (hash, message) in newMessages(items) {
            let file = folder.appending(path: "message-\(hash.prefix(12)).txt")
            try (message.trimmingCharacters(in: .whitespacesAndNewlines) + "\n").write(to: file, atomically: true, encoding: .utf8)
            messageFiles[hash] = file
        }
        let todo = todo(items, messageFiles: messageFiles)
        let todoFile = folder.appending(path: "git-rebase-todo")
        try todo.write(to: todoFile, atomically: true, encoding: .utf8)
        let onto = base.map { [$0] } ?? ["--root"]
        let step = PlanStep(
            repository: repository, arguments: ["rebase", "--interactive"] + onto,
            explanation: "Replay the \(original.count) commit\(original.count == 1 ? "" : "s") after "
                + (base.map { String($0.prefix(7)) } ?? "the start of the repository")
                + " following the list below (GIT_SEQUENCE_EDITOR copies GitFuse's list in, instead of opening an editor; "
                + "GIT_EDITOR=true keeps git's combined message for a squash). They get new hashes. Stops on conflicts.",
            risk: .caution,
            environment: ["GIT_SEQUENCE_EDITOR": "cp \(ShellQuoting.quote(todoFile.path))", "GIT_EDITOR": "true"]
        )
        let title = "Edit \(original.count) commit\(original.count == 1 ? "" : "s")\(branch.map { " on \($0)" } ?? "") · \(repositoryName)"
        return (Plan(title: title, projectRoot: root, steps: [step]), todo)
    }
}
