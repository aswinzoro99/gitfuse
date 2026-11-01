import Foundation

/// A changed path reported by the file watcher.
public struct FileEvent: Hashable, Sendable {
    public var path: String
    /// The system lost track of individual changes (too many, or the watched folder itself moved): rescan
    /// everything.
    public var needsRescan: Bool

    public init(path: String, needsRescan: Bool = false) {
        self.path = path
        self.needsRescan = needsRescan
    }
}

/// What a status refresh should cover. Requests merge, so a burst of changes becomes one refresh.
public struct RefreshRequest: Hashable, Sendable {
    /// Repositories (paths relative to the project root) whose status may have changed.
    public var repositories: Set<String>
    /// Every repository.
    public var everything: Bool
    /// Re-read the tree of submodules first (`.gitmodules` changed, a submodule was initialized…).
    public var rebuildGraph: Bool
    /// Repositories whose remote-tracking refs may have changed (fetch, push, pull): forget what GitFuse knew about
    /// which commits are on their remotes.
    public var remoteRefsChanged: Set<String>
    public var allRemoteRefsChanged: Bool

    public init(repositories: Set<String> = [], everything: Bool = false, rebuildGraph: Bool = false,
                remoteRefsChanged: Set<String> = [], allRemoteRefsChanged: Bool = false) {
        self.repositories = repositories
        self.everything = everything
        self.rebuildGraph = rebuildGraph
        self.remoteRefsChanged = remoteRefsChanged
        self.allRemoteRefsChanged = allRemoteRefsChanged
    }

    /// Every repository's status, with remote facts re-checked (GitFuse came back to the front).
    public static let everything = RefreshRequest(everything: true, allRemoteRefsChanged: true)
    /// Everything, including the submodule tree (opening a project, the Refresh command).
    public static let full = RefreshRequest(everything: true, rebuildGraph: true, allRemoteRefsChanged: true)

    public var isEmpty: Bool {
        repositories.isEmpty && !everything && !rebuildGraph && remoteRefsChanged.isEmpty && !allRemoteRefsChanged
    }

    public mutating func merge(_ other: RefreshRequest) {
        repositories.formUnion(other.repositories)
        everything = everything || other.everything
        rebuildGraph = rebuildGraph || other.rebuildGraph
        remoteRefsChanged.formUnion(other.remoteRefsChanged)
        allRemoteRefsChanged = allRemoteRefsChanged || other.allRemoteRefsChanged
    }
}

/// Maps changed paths to the repositories whose status they affect.
///
/// - A path inside a repository's git directory counts only when it can change what GitFuse shows: HEAD, the index,
///   refs, merge/rebase state. Object, log and lock files are ignored, so git's own housekeeping (and the owner's
///   terminal) don't trigger refreshes for nothing.
/// - A path in a working folder belongs to the innermost repository containing it.
/// - `.gitmodules` or a submodule's `.git` appearing or disappearing means the submodule tree changed.
public struct ChangeClassifier: Sendable {
    private struct Prefix: Sendable {
        var path: String
        var repository: String
    }

    private let worktrees: [Prefix]
    private let gitDirectories: [Prefix]
    private let uninitialized: [String]

    public init(graph: RepoGraph) {
        let root = graph.root.path
        worktrees = graph.initialized
            .map { Prefix(path: $0.path.isEmpty ? root : root + "/" + $0.path, repository: $0.path) }
            .sorted { $0.path.count > $1.path.count }
        gitDirectories = graph.initialized
            .compactMap { node in node.gitDirectory.map { Prefix(path: $0, repository: node.path) } }
            .sorted { $0.path.count > $1.path.count }
        uninitialized = graph.submodules.filter { !$0.isInitialized }.map { root + "/" + $0.path }
    }

    /// Git directories outside the project folder (e.g. a linked worktree's), which need watching too.
    public func externalGitDirectories(root: URL) -> [String] {
        gitDirectories.map(\.path).filter { !Self.isInside($0, root.path) }
    }

    public func classify(_ events: [FileEvent]) -> RefreshRequest {
        var request = RefreshRequest()
        for event in events {
            if event.needsRescan {
                request.merge(.everything)
                continue
            }
            classify(event.path, into: &request)
        }
        return request
    }

    private func classify(_ path: String, into request: inout RefreshRequest) {
        if let gitDirectory = gitDirectories.first(where: { Self.isInside(path, $0.path) }) {
            let relative = path.count == gitDirectory.path.count ? "" : String(path.dropFirst(gitDirectory.path.count + 1))
            classifyGitPath(relative, repository: gitDirectory.repository, into: &request)
            return
        }
        if uninitialized.contains(where: { Self.isInside(path, $0) }) {
            request.rebuildGraph = true  // something is being cloned or initialized there
            return
        }
        guard let worktree = worktrees.first(where: { Self.isInside(path, $0.path) }) else { return }
        request.repositories.insert(worktree.repository)
        let name = (path as NSString).lastPathComponent
        if name == ".gitmodules" || name == ".git" {
            request.rebuildGraph = true
        }
    }

    private static let ignoredInGitDirectory: Set<String> = [
        "objects", "logs", "hooks", "info", "lfs", "rr-cache", "worktrees", "fsmonitor--daemon", "fsmonitor--daemon.ipc",
        "COMMIT_EDITMSG", "description", "gc.log", "gc.pid", "gitk.cache", "sequencer.lock",
    ]

    private func classifyGitPath(_ relative: String, repository: String, into request: inout RefreshRequest) {
        let first = relative.split(separator: "/", maxSplits: 1).first.map(String.init) ?? ""
        if Self.ignoredInGitDirectory.contains(first) || relative.hasSuffix(".lock") { return }
        if first == "modules" {
            // Not one of the known submodules' git directories: a submodule is being added or initialized.
            request.rebuildGraph = true
            return
        }
        request.repositories.insert(repository)
        if relative.hasPrefix("refs/remotes") || first == "packed-refs" || first == "FETCH_HEAD" {
            request.remoteRefsChanged.insert(repository)
        }
    }

    static func isInside(_ path: String, _ folder: String) -> Bool {
        path == folder || (path.hasPrefix(folder) && path.dropFirst(folder.count).first == "/")
    }
}
