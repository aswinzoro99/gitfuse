import Foundation

/// One repository in a project: the root or a submodule at any depth.
public struct RepoNode: Codable, Hashable, Sendable, Identifiable {
    /// Path relative to the project root; "" for the root itself.
    public var path: String
    /// The repository this one is a submodule of; nil for the root.
    public var parentPath: String?
    /// Submodules declared in this repository's `.gitmodules`, in display order.
    public var children: [String]
    /// False when the submodule was never initialized (an empty folder): GitFuse can't look inside it.
    public var isInitialized: Bool
    /// The repository's git directory (absolute, real path); nil when uninitialized.
    public var gitDirectory: String?
    /// 0 for the root, 1 for its submodules, 2 for theirs…
    public var depth: Int
    /// The branch the parent's `.gitmodules` names for this submodule (`branch = release/12_nov`), as written there
    /// (`.` means "the parent's own branch name"). Sync and Update put the submodule on it.
    public var followBranch: String?

    public var id: String { path }
    public var isRoot: Bool { parentPath == nil }

    /// The path relative to the parent repository (`libs/core`, or `icons` inside `libs/design-system`).
    public var pathInParent: String {
        guard let parentPath, !parentPath.isEmpty else { return path }
        return String(path.dropFirst(parentPath.count + 1))
    }
}

/// The project's repositories: the root, its submodules, theirs, and so on.
public struct RepoGraph: Codable, Hashable, Sendable {
    /// The project's top folder (real path, as git reports it).
    public var root: URL
    public var nodes: [String: RepoNode]

    public init(root: URL, nodes: [String: RepoNode]) {
        self.root = root
        self.nodes = nodes
    }

    public var rootNode: RepoNode { nodes[""]! }

    public subscript(path: String) -> RepoNode? { nodes[path] }

    /// Every repository, parents before children, siblings in `.gitmodules` order.
    public var depthFirst: [RepoNode] {
        var result: [RepoNode] = []
        func visit(_ path: String) {
            guard let node = nodes[path] else { return }
            result.append(node)
            node.children.forEach(visit)
        }
        visit("")
        return result
    }

    public var submodules: [RepoNode] { depthFirst.filter { !$0.isRoot } }
    public var initialized: [RepoNode] { depthFirst.filter(\.isInitialized) }

    /// The working folder of a repository.
    public func url(for path: String) -> URL {
        path.isEmpty ? root : root.appending(path: path, directoryHint: .isDirectory)
    }

    public var summary: SubmoduleSummary {
        let submodules = submodules
        return SubmoduleSummary(
            total: submodules.count,
            nested: submodules.filter { $0.depth >= 2 }.count,
            uninitialized: submodules.filter { !$0.isInitialized }.map(\.path)
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        )
    }

    /// The repository `path` belongs to and every repository above it, innermost first.
    public func ancestry(of path: String) -> [String] {
        var result: [String] = []
        var current: String? = path
        while let next = current, let node = nodes[next] {
            result.append(next)
            current = node.parentPath
        }
        return result
    }
}

/// Finds a project's repositories from each repository's `.gitmodules`, at every depth.
public struct RepoGraphBuilder: Sendable {
    public let runner: GitRunner
    /// Submodules nested deeper than this aren't looked into.
    public static let maximumDepth = 16

    public init(runner: GitRunner) {
        self.runner = runner
    }

    /// Builds the tree below `root`, whose git directory is already known.
    ///
    /// A submodule counts as initialized when git sees its folder as its own repository; an uninitialized one is an
    /// empty folder inside its parent, so git answers with the parent's top folder (or fails when it's missing).
    /// Anything nested inside an uninitialized submodule can't be seen. A `.gitmodules` git can't read counts as
    /// declaring nothing (the failed command is in the log). Throws only `CancellationError`.
    public func build(root: URL, rootGitDirectory: String, action: ActionContext) async throws -> RepoGraph {
        var nodes: [String: RepoNode] = [
            "": RepoNode(path: "", parentPath: nil, children: [], isInitialized: true, gitDirectory: rootGitDirectory, depth: 0),
        ]
        var level: [String] = [""]
        var depth = 1
        while !level.isEmpty, depth <= Self.maximumDepth {
            let declared = await withTaskGroup(of: (String, [Declared]).self) { group in
                for repository in level {
                    group.addTask { (repository, await self.declaredSubmodules(in: repository, root: root, action: action)) }
                }
                return await group.reduce(into: [(String, [Declared])]()) { $0.append($1) }
            }
            .sorted { $0.0 < $1.0 }
            let children = declared.flatMap { parent, entries in entries.map { (parent: parent, path: $0.path) } }
            let checked = await withTaskGroup(of: (String, String?).self) { group in
                for child in children {
                    group.addTask { (child.path, await self.gitDirectory(of: child.path, root: root, action: action)) }
                }
                return await group.reduce(into: [String: String?]()) { $0[$1.0] = $1.1 }
            }
            try Task.checkCancellation()
            for (parent, entries) in declared {
                nodes[parent]?.children = entries.map(\.path)
                for entry in entries {
                    let gitDirectory = checked[entry.path] ?? nil
                    nodes[entry.path] = RepoNode(path: entry.path, parentPath: parent, children: [], isInitialized: gitDirectory != nil,
                                                 gitDirectory: gitDirectory, depth: depth, followBranch: entry.branch)
                }
            }
            level = children.map(\.path).filter { nodes[$0]?.isInitialized == true }
            depth += 1
        }
        return RepoGraph(root: root, nodes: nodes)
    }

    struct Declared: Sendable {
        var path: String
        var branch: String?
    }

    /// Submodules declared in a repository's `.gitmodules`, in file order: paths relative to the project root, with
    /// the branch each one follows when `.gitmodules` names one.
    private func declaredSubmodules(in repository: String, root: URL, action: ActionContext) async -> [Declared] {
        let folder = repository.isEmpty ? root : root.appending(path: repository)
        guard FileManager.default.fileExists(atPath: folder.appending(path: ".gitmodules").path) else { return [] }
        let arguments = GitRunner.arguments(
            inRepository: repository,
            ["config", "--file", ".gitmodules", "-z", "--get-regexp", #"^submodule\..*\.(path|branch)$"#]
        )
        // Exit 1 means no matching keys.
        guard let result = await run(arguments, root: root, action: action, acceptedExitCodes: [0, 1]),
              result.succeeded
        else { return [] }
        let entries = Gitmodules.parse(result.stdout)
        var seen = Set<String>()
        return entries.compactMap { entry in
            let full = repository.isEmpty ? entry.path : repository + "/" + entry.path
            return seen.insert(full).inserted ? Declared(path: full, branch: entry.branch) : nil
        }
    }

    /// The submodule's git directory, or nil when it isn't initialized.
    private func gitDirectory(of submodule: String, root: URL, action: ActionContext) async -> String? {
        let arguments = GitRunner.arguments(inRepository: submodule, ["rev-parse", "--show-toplevel", "--absolute-git-dir"])
        guard let result = await run(arguments, root: root, action: action, acceptedExitCodes: [0, 128]),
              result.succeeded
        else { return nil }
        let lines = result.trimmedStdout.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard lines.count == 2, lines[0] == root.appending(path: submodule).path else { return nil }
        return lines[1]
    }

    /// nil when GitRunner refused the command (it only refuses historyOrRemote ones, and these are all read-only).
    private func run(_ arguments: [String], root: URL, action: ActionContext, acceptedExitCodes: Set<Int32>) async -> CommandResult? {
        try? await runner.run(arguments, in: root, action: action, acceptedExitCodes: acceptedExitCodes)
    }
}

/// Reads `git config -z --get-regexp '^submodule\..*\.(path|branch)$'` output from a `.gitmodules` file or blob.
public enum Gitmodules {
    public struct Entry: Hashable, Sendable {
        /// Relative to the repository that has the `.gitmodules`.
        public var path: String
        public var branch: String?
    }

    /// Entries in file order (by the position of each submodule's first key). Submodules without a path are skipped.
    public static func parse(_ output: Data) -> [Entry] {
        var order: [String] = []
        var paths: [String: String] = [:]
        var branches: [String: String] = [:]
        for record in output.split(separator: 0) {
            // Each record is "key\nvalue"; the key is submodule.<name>.path or submodule.<name>.branch (names may hold dots).
            guard let newline = record.firstIndex(of: 0x0A) else { continue }
            let key = String(decoding: record[..<newline], as: UTF8.self)
            let value = String(decoding: record[record.index(after: newline)...], as: UTF8.self)
            guard key.hasPrefix("submodule.") else { continue }
            let rest = key.dropFirst("submodule.".count)
            if rest.hasSuffix(".path") {
                let name = String(rest.dropLast(".path".count))
                if paths[name] == nil, branches[name] == nil { order.append(name) }
                var path = value
                while path.hasSuffix("/") { path.removeLast() }
                paths[name] = path
            } else if rest.hasSuffix(".branch") {
                let name = String(rest.dropLast(".branch".count))
                if paths[name] == nil, branches[name] == nil { order.append(name) }
                branches[name] = value
            }
        }
        return order.compactMap { name in
            guard let path = paths[name], !path.isEmpty else { return nil }
            let branch = branches[name].flatMap { $0.isEmpty ? nil : $0 }
            return Entry(path: path, branch: branch)
        }
    }
}
