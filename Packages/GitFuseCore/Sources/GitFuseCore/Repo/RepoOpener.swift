import Foundation

/// Checks a folder before GitFuse opens it as a project.
///
/// Decides from file-system checks and exit codes only. git's stderr is passed through for display, never parsed.
public struct RepoOpener: Sendable {
    public let runner: GitRunner

    public init(runner: GitRunner) {
        self.runner = runner
    }

    public func assess(_ folder: URL, action: ActionContext) async -> Result<RepoAssessment, RepoOpenError> {
        // Not `standardizedFileURL`: it strips `/private` from `/private/var/…`, so paths would stop matching git's.
        var folder = folder
        if folder.lastPathComponent == ".git" { folder.deleteLastPathComponent() }  // dropped the .git folder itself
        let path = folder.path

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else { return .failure(.notFound(path)) }
        guard isDirectory.boolValue else { return .failure(.notAFolder(path)) }
        do {
            _ = try FileManager.default.contentsOfDirectory(atPath: path)
        } catch where Self.isPermissionError(error) {
            return .failure(.permissionDenied(path))
        } catch {}

        do {
            // 1. Is this a working tree at all?
            let kind = try await runner.run(["rev-parse", "--is-bare-repository", "--is-inside-work-tree"], in: folder,
                                            action: action, acceptedExitCodes: [0, 128])
            guard kind.succeeded else {
                if Self.repositoryIsOwnedByAnotherUser(startingAt: folder) {
                    return .failure(.ownedByAnotherUser(path, gitMessage: kind.stderrText))
                }
                return .failure(.notARepository(path, gitMessage: kind.stderrText))
            }
            let answers = kind.trimmedStdout.split(separator: "\n").map(String.init)
            if answers.first == "true" { return .failure(.bareRepository(path)) }
            guard answers.last == "true" else {
                return .failure(.notARepository(path, gitMessage: "This folder is inside a repository's .git folder."))
            }

            // 2. Its top level, and whether it is a submodule of something.
            let location = try await runner.run(["rev-parse", "--show-toplevel", "--show-superproject-working-tree"],
                                                in: folder, action: action).requireSuccess()
            let lines = location.trimmedStdout.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            guard let rootPath = lines.first else {
                return .failure(.gitFailed(path, gitMessage: "git didn't report the repository's top folder."))
            }
            let root = URL(filePath: rootPath, directoryHint: .isDirectory)
            var superprojects: [URL] = []
            var next = lines.dropFirst().first
            while let superproject = next, superprojects.count < 32 {
                let url = URL(filePath: superproject, directoryHint: .isDirectory)
                superprojects.append(url)
                next = try await runner.run(["rev-parse", "--show-superproject-working-tree"], in: url, action: action)
                    .requireSuccess().trimmedStdout.nilIfEmpty
            }

            // 3. Branch and submodules.
            let head = try await readHead(of: root, action: action)
            let submodules = try await scanSubmodules(of: root, action: action)

            let canonicalRequest = FilePaths.canonical(folder).path
            return .success(RepoAssessment(
                requestedPath: path, root: root, openedFromSubfolder: canonicalRequest != rootPath,
                superprojects: superprojects, head: head, submodules: submodules
            ))
        } catch let failure as CommandFailure {
            return .failure(.gitFailed(path, gitMessage: failure.stderr.isEmpty ? "\(failure.record.status)" : failure.stderr))
        } catch {
            return .failure(.gitFailed(path, gitMessage: "\(error)"))
        }
    }

    /// The current branch, or the short commit when HEAD is detached.
    public func readHead(of root: URL, action: ActionContext) async throws -> HeadState {
        let branch = try await runner.run(["symbolic-ref", "--quiet", "--short", "HEAD"], in: root, action: action,
                                          acceptedExitCodes: [0, 1])
        if branch.succeeded { return .branch(branch.trimmedStdout) }
        let commit = try await runner.run(["rev-parse", "--short", "HEAD"], in: root, action: action, acceptedExitCodes: [0, 128])
        return commit.succeeded ? .detached(commit.trimmedStdout) : .unknown
    }

    /// Counts submodules at every depth from each repo's `.gitmodules`, and finds the ones never initialized
    /// (git doesn't see their folder as their own repository). Uninitialized submodules can't be looked into, so
    /// anything nested inside them isn't counted.
    public func scanSubmodules(of root: URL, action: ActionContext) async throws -> SubmoduleSummary {
        var summary = SubmoduleSummary.none
        var level: [String] = [""]  // repos to look into, relative to root ("" = root)
        var depth = 1
        while !level.isEmpty, depth <= 16 {
            let children = try await withThrowingTaskGroup(of: [String].self) { group in
                for repository in level {
                    group.addTask { try await self.declaredSubmodules(in: repository, root: root, action: action) }
                }
                return try await group.reduce(into: [String]()) { $0 += $1 }
            }
            let checked = try await withThrowingTaskGroup(of: (String, Bool).self) { group in
                for child in children {
                    group.addTask { (child, try await self.isInitialized(child, root: root, action: action)) }
                }
                return try await group.reduce(into: [(String, Bool)]()) { $0.append($1) }
            }
            summary.total += checked.count
            if depth >= 2 { summary.nested += checked.count }
            summary.uninitialized += checked.filter { !$0.1 }.map(\.0)
            level = checked.filter(\.1).map(\.0)
            depth += 1
        }
        summary.uninitialized.sort { $0.localizedStandardCompare($1) == .orderedAscending }
        return summary
    }

    // MARK: - Private

    private func declaredSubmodules(in repository: String, root: URL, action: ActionContext) async throws -> [String] {
        let folder = repository.isEmpty ? root : root.appending(path: repository)
        guard FileManager.default.fileExists(atPath: folder.appending(path: ".gitmodules").path) else { return [] }
        let arguments = GitRunner.arguments(
            inRepository: repository,
            ["config", "--file", ".gitmodules", "-z", "--get-regexp", #"^submodule\..*\.path$"#]
        )
        // Exit 1 means no matching keys.
        let result = try await runner.run(arguments, in: root, action: action, acceptedExitCodes: [0, 1])
        guard result.succeeded else { return [] }
        return result.stdout.split(separator: 0).compactMap { entry in
            // Each entry is "key\nvalue".
            guard let newline = entry.firstIndex(of: 0x0A) else { return nil }
            var path = String(decoding: entry[entry.index(after: newline)...], as: UTF8.self)
            while path.hasSuffix("/") { path.removeLast() }
            guard !path.isEmpty else { return nil }
            return repository.isEmpty ? path : repository + "/" + path
        }
    }

    private func isInitialized(_ submodule: String, root: URL, action: ActionContext) async throws -> Bool {
        let result = try await runner.run(GitRunner.arguments(inRepository: submodule, ["rev-parse", "--show-toplevel"]),
                                          in: root, action: action, acceptedExitCodes: [0, 128])
        // An uninitialized submodule is an empty folder inside the parent, so git answers with the parent's top level
        // (or fails when the folder is missing).
        return result.succeeded && result.trimmedStdout == root.appending(path: submodule).path
    }

    private static func isPermissionError(_ error: any Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain, nsError.code == NSFileReadNoPermissionError { return true }
        let underlying = (nsError.userInfo[NSUnderlyingErrorKey] as? NSError) ?? nsError
        return underlying.domain == NSPOSIXErrorDomain && [Int(EPERM), Int(EACCES)].contains(underlying.code)
    }

    /// git refuses repositories owned by another user (`safe.directory`). Looks for the nearest `.git` above the
    /// folder and compares its owner with the current user.
    private static func repositoryIsOwnedByAnotherUser(startingAt folder: URL) -> Bool {
        var current = folder
        while true {
            let candidate = current.appending(path: ".git")
            if FileManager.default.fileExists(atPath: candidate.path) {
                let owner = (try? FileManager.default.attributesOfItem(atPath: current.path))?[.ownerAccountID] as? NSNumber
                return owner.map { $0.uint32Value != getuid() } ?? false
            }
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { return false }
            current = parent
        }
    }
}

/// What GitFuse learned about a folder it was asked to open.
public struct RepoAssessment: Sendable, Hashable {
    /// The folder the owner picked or dropped.
    public var requestedPath: String
    /// The repository's top folder (git's `--show-toplevel`, a real path). This is what opens.
    public var root: URL
    /// The owner picked a folder inside the repository; GitFuse opens its top folder instead.
    public var openedFromSubfolder: Bool
    /// Repositories this one is a submodule of, innermost first. Empty when it isn't a submodule.
    public var superprojects: [URL]
    public var head: HeadState
    public var submodules: SubmoduleSummary

    public var name: String { root.lastPathComponent }
    public var projectID: ProjectID { ProjectID(rootPath: root.path) }
    /// The top-most repository this one belongs to, the one GitFuse suggests opening instead.
    public var outermostSuperproject: URL? { superprojects.last }
}

public enum HeadState: Codable, Hashable, Sendable {
    case branch(String)
    /// Short commit hash.
    case detached(String)
    case unknown

    public var label: String {
        switch self {
        case .branch(let name): name
        case .detached(let commit): "detached at \(commit)"
        case .unknown: "unknown"
        }
    }
}

public struct SubmoduleSummary: Codable, Hashable, Sendable {
    /// All submodules found, at every depth.
    public var total: Int
    /// Submodules of submodules.
    public var nested: Int
    /// Paths (relative to the project root) of submodules that were never initialized.
    public var uninitialized: [String]

    public static let none = SubmoduleSummary(total: 0, nested: 0, uninitialized: [])

    public init(total: Int, nested: Int, uninitialized: [String]) {
        self.total = total
        self.nested = nested
        self.uninitialized = uninitialized
    }

    /// "4 submodules (1 nested)", "1 submodule", "no submodules".
    public var label: String {
        switch total {
        case 0: "no submodules"
        case 1: nested == 1 ? "1 submodule (nested)" : "1 submodule"
        default: nested > 0 ? "\(total) submodules (\(nested) nested)" : "\(total) submodules"
        }
    }
}

public enum RepoOpenError: Error, Sendable, Hashable {
    case notFound(String)
    case notAFolder(String)
    /// macOS privacy settings or file permissions block GitFuse from reading the folder.
    case permissionDenied(String)
    case notARepository(String, gitMessage: String)
    /// A bare repository has no working files to show.
    case bareRepository(String)
    /// git refuses repositories owned by another user unless they are listed in `safe.directory`.
    case ownedByAnotherUser(String, gitMessage: String)
    case gitFailed(String, gitMessage: String)

    public var path: String {
        switch self {
        case .notFound(let path), .notAFolder(let path), .permissionDenied(let path), .bareRepository(let path),
             .notARepository(let path, _), .ownedByAnotherUser(let path, _), .gitFailed(let path, _):
            path
        }
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
