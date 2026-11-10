import Foundation

/// A submodule going from one commit to another: in the working tree (the commit the parent uses → the checkout), in
/// a commit of the parent, or in a push. Read as the commits it brings and the ones it no longer includes, so a change
/// reads "1 new commit · Retry failed UPI payments once" instead of two hashes.
public struct PointerMove: Hashable, Sendable {
    /// Why the commits can't be listed.
    public enum Problem: Hashable, Sendable {
        /// The submodule folder was never initialized.
        case notInitialized
        /// The submodule doesn't have this commit yet (not fetched).
        case commitMissing(String)
        /// The submodule has no commit checked out.
        case noCheckout
        /// git couldn't compare the two commits; its message.
        case gitFailed(String)
    }

    /// Path from the project root.
    public var submodule: String
    /// nil when the submodule is new in the parent.
    public var from: String?
    /// nil when the parent removes the submodule.
    public var to: String?
    /// Commits `to` has that `from` doesn't, newest first; at most the loader's limit (`addedCount` is the total).
    public var added: [CommitSummary]
    public var addedCount: Int
    /// Commits `from` has that `to` doesn't: the move goes back (or sideways), and these are no longer included.
    public var removed: [CommitSummary]
    public var removedCount: Int
    public var problem: Problem?

    public init(submodule: String, from: String?, to: String?, added: [CommitSummary] = [], addedCount: Int = 0,
                removed: [CommitSummary] = [], removedCount: Int = 0, problem: Problem? = nil) {
        self.submodule = submodule
        self.from = from
        self.to = to
        self.added = added
        self.addedCount = addedCount
        self.removed = removed
        self.removedCount = removedCount
        self.problem = problem
    }

    /// The working tree's move, from what status already worked out: the commit the parent records → the checkout.
    public init(report: PointerReport, submodule: String) {
        var problem: Problem?
        if report.unknownReasons.contains(.recordedCommitMissing), let recorded = report.recorded {
            problem = .commitMissing(recorded)
        } else if report.unknownReasons.contains(.noCheckout) {
            problem = .noCheckout
        } else if case .gitFailed(let message)? = report.unknownReasons.first(where: {
            if case .gitFailed = $0 { true } else { false }
        }), report.commitsAhead == 0, report.commitsBehind == 0 {
            problem = .gitFailed(message)
        }
        self.init(submodule: submodule, from: report.recorded, to: report.checkedOut, added: report.aheadCommits,
                  addedCount: report.commitsAhead, removed: report.behindCommits, removedCount: report.commitsBehind,
                  problem: problem)
    }

    /// In git's words, short: "1 new commit", "goes back 2 commits", "3 new, 1 removed", "commit not fetched".
    public var summary: String {
        switch problem {
        case .commitMissing: return "commit not fetched"
        case .notInitialized: return "not initialized"
        case .noCheckout: return "no commit checked out"
        case .gitFailed: return "can't compare"
        case nil: break
        }
        if from == nil, to != nil { return "new submodule" }
        if to == nil { return "removed" }
        switch (addedCount, removedCount) {
        case (0, 0): return from == to ? "no change" : "changed"
        case (let added, 0): return added == 1 ? "1 new commit" : "\(added) new commits"
        case (0, let removed): return removed == 1 ? "goes back 1 commit" : "goes back \(removed) commits"
        case (let added, let removed): return "\(added) new, \(removed) removed"
        }
    }

    /// The move drops commits the parent used before (backwards or sideways).
    public var dropsCommits: Bool { removedCount > 0 }
}

/// Reads a `PointerMove` with read-only git commands in the submodule.
public enum PointerMoveLoader {
    /// - Parameter limit: How many commits to list on each side (the counts are always the full totals).
    public static func load(submodule: String, from: String?, to: String?, root: URL, runner: GitRunner, limit: Int = 20,
                            action: ActionContext) async -> PointerMove {
        var move = PointerMove(submodule: submodule, from: from, to: to)
        guard let from, let to, from != to else { return move }
        // `git -C` on a folder that isn't a repository runs in the parent instead, so check first.
        guard !submodule.isEmpty,
              FileManager.default.fileExists(atPath: root.appending(path: submodule).appending(path: ".git").path)
        else {
            move.problem = .notInitialized
            return move
        }
        let reader = GitReader(runner: runner, root: root, action: action)
        for commit in [from, to] {
            if await !reader.hasCommit(submodule, commit) {
                move.problem = .commitMissing(commit)
                return move
            }
        }
        // `rev-list --left-right --count from...to` prints "<only in from>\t<only in to>".
        let result = await reader.run(submodule, ["rev-list", "--left-right", "--count", "\(from)...\(to)"])
        guard let result, result.succeeded else {
            move.problem = .gitFailed(GitCommandError(result, fallback: "git rev-list failed").message)
            return move
        }
        let counts = result.trimmedStdout.split(separator: "\t").compactMap { Int($0) }
        guard counts.count == 2 else {
            move.problem = .gitFailed("unexpected rev-list output")
            return move
        }
        move.removedCount = counts[0]
        move.addedCount = counts[1]
        if move.addedCount > 0, case .success(let loaded) = await CommitSummaryLoader.load(
            "\(from)..\(to)", in: submodule, root: root, runner: runner, limit: limit, action: action) {
            move.added = loaded.commits
        }
        if move.removedCount > 0, case .success(let loaded) = await CommitSummaryLoader.load(
            "\(to)..\(from)", in: submodule, root: root, runner: runner, limit: limit, action: action) {
            move.removed = loaded.commits
        }
        return move
    }
}
