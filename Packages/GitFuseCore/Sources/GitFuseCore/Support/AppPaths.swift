import CryptoKit
import Foundation

/// Where GitFuse keeps its own data: `~/Library/Application Support/GitFuse/`. Never inside the owner's repos.
public struct AppPaths: Sendable, Hashable {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    public static func standard() -> AppPaths {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support")
        return AppPaths(root: support.appending(path: "GitFuse", directoryHint: .isDirectory))
    }

    public var recentProjectsFile: URL { root.appending(path: "recent-projects.json") }

    /// Hunk patches GitFuse applied with `git apply --cached`, kept 30 days so logged commands can be re-run.
    public var patchDirectory: URL { root.appending(path: "patches", directoryHint: .isDirectory) }

    public func logDirectory(_ scope: LogScope) -> URL {
        root.appending(path: "logs", directoryHint: .isDirectory).appending(path: scope.folderName, directoryHint: .isDirectory)
    }
}

/// Which command log: the app's own (commands outside any project) or one project's.
public enum LogScope: Hashable, Sendable {
    case app
    case project(ProjectID)

    var folderName: String {
        switch self {
        case .app: "app"
        case .project(let id): id.rawValue
        }
    }
}

/// A stable identifier for a project: its folder name plus a short hash of its canonical root path
/// (`android-app-3f2a9c1e`), so two projects with the same folder name never share a log.
public struct ProjectID: Hashable, Codable, Sendable, RawRepresentable, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    /// `rootPath` must be git's `--show-toplevel` output (a real path), so the same folder always gets the same id.
    public init(rootPath: String) {
        let name = URL(filePath: rootPath).lastPathComponent
        let safeName = String(name.unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) || "-_.".unicodeScalars.contains(scalar) ? Character(scalar) : "_"
        }).prefix(40)
        let digest = SHA256.hash(data: Data(rootPath.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
        rawValue = "\(safeName.isEmpty ? "project" : String(safeName))-\(digest)"
    }

    public var description: String { rawValue }

    public init(from decoder: any Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}
