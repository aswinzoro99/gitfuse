import Foundation

/// A project's state in numbers, for the overview, the project switcher and the welcome window's badges.
/// Stored with recent projects, so closed projects show their last known state.
public struct ProjectHealthSummary: Codable, Hashable, Sendable {
    /// Initialized repositories, the root included.
    public var repositories: Int
    public var changedPaths: Int
    public var repositoriesWithChanges: Int
    public var conflicted: Int
    /// Commits on branches that aren't on their upstream, across all repositories.
    public var commitsToPush: Int
    public var commitsToPull: Int
    /// Initialized submodules whose pointer was checked.
    public var pointers: Int
    public var notRecorded: Int
    /// Checkouts behind or diverged from the recorded commit.
    public var staleCheckouts: Int
    public var unpushedPointers: Int
    public var backwardsPointers: Int
    public var unknownPointers: Int
    public var detached: Int
    public var uninitialized: Int
    /// Repositories whose status couldn't be read.
    public var unreadable: Int
    public var asOf: Date

    public init(repositories: Int = 1, changedPaths: Int = 0, repositoriesWithChanges: Int = 0, conflicted: Int = 0,
                commitsToPush: Int = 0, commitsToPull: Int = 0, pointers: Int = 0, notRecorded: Int = 0,
                staleCheckouts: Int = 0, unpushedPointers: Int = 0, backwardsPointers: Int = 0, unknownPointers: Int = 0,
                detached: Int = 0, uninitialized: Int = 0, unreadable: Int = 0, asOf: Date = .now) {
        self.repositories = repositories
        self.changedPaths = changedPaths
        self.repositoriesWithChanges = repositoriesWithChanges
        self.conflicted = conflicted
        self.commitsToPush = commitsToPush
        self.commitsToPull = commitsToPull
        self.pointers = pointers
        self.notRecorded = notRecorded
        self.staleCheckouts = staleCheckouts
        self.unpushedPointers = unpushedPointers
        self.backwardsPointers = backwardsPointers
        self.unknownPointers = unknownPointers
        self.detached = detached
        self.uninitialized = uninitialized
        self.unreadable = unreadable
        self.asOf = asOf
    }

    public init(_ snapshot: ProjectStatusSnapshot, asOf: Date? = nil) {
        let statuses = snapshot.statuses.values
        let reports = snapshot.pointers.values
        self.init(
            repositories: snapshot.graph.initialized.count,
            changedPaths: statuses.map(\.changedPaths).reduce(0, +),
            repositoriesWithChanges: statuses.filter { !$0.isClean }.count,
            conflicted: statuses.map(\.conflicted).reduce(0, +),
            commitsToPush: statuses.compactMap(\.ahead).reduce(0, +),
            commitsToPull: statuses.compactMap(\.behind).reduce(0, +),
            pointers: reports.count,
            notRecorded: reports.filter(\.needsRecording).count,
            staleCheckouts: reports.filter { $0.commitsBehind > 0 }.count,
            unpushedPointers: reports.filter { $0.recordedOnRemote == false }.count,
            backwardsPointers: reports.filter { $0.movesBackwards == true }.count,
            unknownPointers: reports.filter { $0.health == .unknown }.count,
            detached: statuses.filter(\.isDetached).count,
            uninitialized: snapshot.graph.submodules.filter { !$0.isInitialized }.count,
            unreadable: snapshot.failures.count,
            asOf: asOf ?? snapshot.refreshedAt ?? .now
        )
    }

    /// Submodule commits a parent uses that aren't on their remote while nothing is waiting to be pushed: something
    /// is wrong. While there are commits to push, the same state is just "committed, not pushed yet" (Push sends the
    /// submodules first), so it counts as "to push", not as a problem.
    public var strandedPointers: Int { commitsToPush > 0 ? 0 : unpushedPointers }

    public struct Headline: Hashable, Sendable {
        public var level: HealthLevel
        public var text: String
    }

    /// The single most important thing about the project: anything blocked first, then what needs attention,
    /// then unknowns; "In sync" only when nothing else applies.
    public var headline: Headline {
        func plural(_ count: Int, _ singular: String, _ plural: String) -> String {
            "\(count) \(count == 1 ? singular : plural)"
        }
        let blocked: [(Int, String)] = [
            (unreadable, plural(unreadable, "repo unreadable", "repos unreadable")),
            (conflicted, plural(conflicted, "conflict", "conflicts")),
            (backwardsPointers, plural(backwardsPointers, "submodule going backwards", "submodules going backwards")),
            (strandedPointers, plural(strandedPointers, "submodule commit not pushed", "submodule commits not pushed")),
            (detached, "\(detached) detached"),
        ]
        if let first = blocked.first(where: { $0.0 > 0 }) { return Headline(level: .blocked, text: first.1) }
        let attention: [(Int, String)] = [
            (commitsToPush, "\(commitsToPush) to push"),
            (notRecorded, "\(notRecorded) with new commits"),
            (staleCheckouts, plural(staleCheckouts, "submodule behind parent", "submodules behind parent")),
            (uninitialized, "\(uninitialized) not initialized"),
            (commitsToPull, "\(commitsToPull) to pull"),
            (changedPaths, plural(changedPaths, "change", "changes")),
        ]
        if let first = attention.first(where: { $0.0 > 0 }) { return Headline(level: .attention, text: first.1) }
        if unknownPointers > 0 {
            return Headline(level: .unknown, text: plural(unknownPointers, "submodule can't be checked", "submodules can't be checked"))
        }
        return Headline(level: .ok, text: "In sync")
    }
}
