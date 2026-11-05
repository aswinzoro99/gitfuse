import Foundation

/// Settings that belong to one project (board 9b), stored in Application Support, never in the repository.
public struct ProjectSettings: Codable, Hashable, Sendable {
    /// Submodules GitFuse shows but never fetches, pulls, commits, records or pushes.
    public var leftAlone: Set<String>
    /// Minutes between auto-fetches for this project: nil = the app setting, 0 = off.
    public var autoFetchMinutes: Int?
    /// Warn before pushing a file larger than this many MB (nil = the default 5 MB). Over 100 MB always blocks.
    public var largeFileWarningMB: Int?

    public init(leftAlone: Set<String> = [], autoFetchMinutes: Int? = nil, largeFileWarningMB: Int? = nil) {
        self.leftAlone = leftAlone
        self.autoFetchMinutes = autoFetchMinutes
        self.largeFileWarningMB = largeFileWarningMB
    }

    public var largeFileWarningBytes: Int { (largeFileWarningMB ?? 5) * 1024 * 1024 }

    /// The submodule and everything inside it: leaving out a submodule leaves out its nested submodules too.
    public func isLeftAlone(_ path: String) -> Bool {
        !path.isEmpty && leftAlone.contains { path == $0 || path.hasPrefix($0 + "/") }
    }
}

public struct ProjectSettingsStore: Sendable {
    public let directory: URL

    public init(paths: AppPaths) {
        directory = paths.root.appending(path: "projects", directoryHint: .isDirectory)
    }

    public init(directory: URL) {
        self.directory = directory
    }

    public func file(for project: ProjectID) -> URL { directory.appending(path: "\(project.rawValue).json") }

    public func load(_ project: ProjectID) -> ProjectSettings {
        guard let data = try? Data(contentsOf: file(for: project)),
              let settings = try? JSONDecoder().decode(ProjectSettings.self, from: data)
        else { return ProjectSettings() }
        return settings
    }

    public func save(_ settings: ProjectSettings, for project: ProjectID) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(settings).write(to: file(for: project), options: .atomic)
    }
}
