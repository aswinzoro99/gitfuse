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

            // 2. Its git directory, top level, and whether it is a submodule of something.
            let location = try await runner.run(
                ["rev-parse", "--absolute-git-dir", "--show-toplevel", "--show-superproject-working-tree"],
                in: folder, action: action
            ).requireSuccess()
            let lines = location.trimmedStdout.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            guard lines.count >= 2 else {
                return .failure(.gitFailed(path, gitMessage: "git didn't report the repository's top folder."))
            }
            let gitDirectory = lines[0]
            let rootPath = lines[1]
            let root = URL(filePath: rootPath, directoryHint: .isDirectory)
            var superprojects: [URL] = []
            var next = lines.dropFirst(2).first
            while let superproject = next, superprojects.count < 32 {
                let url = URL(filePath: superproject, directoryHint: .isDirectory)
                superprojects.append(url)
                next = try await runner.run(["rev-parse", "--show-superproject-working-tree"], in: url, action: action)
                    .requireSuccess().trimmedStdout.nilIfEmpty
            }

            // 3. Branch and submodules.
            let head = try await readHead(of: root, action: action)
            let graph = try await RepoGraphBuilder(runner: runner).build(root: root, rootGitDirectory: gitDirectory, action: action)

            let canonicalRequest = FilePaths.canonical(folder).path
            return .success(RepoAssessment(
                requestedPath: path, root: root, openedFromSubfolder: canonicalRequest != rootPath,
                superprojects: superprojects, head: head, graph: graph
            ))
        } catch let failure as CommandFailure {
            return .failure(.gitFailed(path, gitMessage: failure.stderr.isEmpty ? "\(failure.record.status)" : failure.stderr))
        } catch is CancellationError {
            return .failure(.gitFailed(path, gitMessage: "Cancelled."))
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

    // MARK: - Private

    private static func isPermissionError(_ error: any Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain, nsError.code == NSFileReadNoPermissionError { return true }
        let underlying = (nsError.userInfo[NSUnderlyingErrorKey] as? NSError) ?? nsError
        return underlying.domain == NSPOSIXErrorDomain && [Int(EPERM), Int(EACCES)].contains(underlying.code)
    }

    /// git refuses repositories owned by another user (`safe.directory`). Looks for the nearest `.git` above the
    /// folder and compares its owner with the current user.
    ///
    /// Walks the path's components (not `URL.deletingLastPathComponent()`, which turns `/` into `/..` and never
    /// stops), so a folder outside any repository ends at `/`.
    static func repositoryIsOwnedByAnotherUser(startingAt folder: URL) -> Bool {
        var components = folder.standardizedFileURL.pathComponents
        while !components.isEmpty {
            let directory = NSString.path(withComponents: components)
            if FileManager.default.fileExists(atPath: (directory as NSString).appendingPathComponent(".git")) {
                let owner = (try? FileManager.default.attributesOfItem(atPath: directory))?[.ownerAccountID] as? NSNumber
                return owner.map { $0.uint32Value != getuid() } ?? false
            }
            components.removeLast()
        }
        return false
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
    /// The root and its submodules at every depth.
    public var graph: RepoGraph

    public var submodules: SubmoduleSummary { graph.summary }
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
