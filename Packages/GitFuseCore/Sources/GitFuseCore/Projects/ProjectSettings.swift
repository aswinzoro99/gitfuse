import Foundation

/// Settings that belong to one project (board 9b), stored in Application Support, never in the repository.
public struct ProjectSettings: Codable, Hashable, Sendable {
    /// Submodules GitFuse shows but never fetches, pulls, commits, records or pushes.
    public var leftAlone: Set<String>
    /// Minutes between auto-fetches for this project: nil = the app setting, 0 = off.
    public var autoFetchMinutes: Int?
    /// Warn before pushing a file larger than this many MB (nil = the default 5 MB). Over 100 MB always blocks.
    public var largeFileWarningMB: Int?
    /// A command run after Pull, Sync or Update moved repositories to other commits (e.g. `flutter pub get`), as the
    /// plan's last step. nil = the project's default (see `afterUpdateTool`); "" = none.
    public var afterUpdateCommand: String?
    /// Prefill may send the staged code to Gemini (nil = yes). Off: only file names, line counts and commit messages
    /// are sent, for code that mustn't leave the company.
    public var prefillSendsCode: Bool?

    public init(leftAlone: Set<String> = [], autoFetchMinutes: Int? = nil, largeFileWarningMB: Int? = nil,
                afterUpdateCommand: String? = nil, prefillSendsCode: Bool? = nil) {
        self.leftAlone = leftAlone
        self.autoFetchMinutes = autoFetchMinutes
        self.largeFileWarningMB = largeFileWarningMB
        self.afterUpdateCommand = afterUpdateCommand
        self.prefillSendsCode = prefillSendsCode
    }

    /// The command to run after versions change: the one set, or `flutter pub get` for a Flutter project (a
    /// `pubspec.yaml` in the project folder) when nothing was set.
    public func afterUpdateTool(projectRoot: URL) -> ToolCommand? {
        if let afterUpdateCommand { return ToolCommand(commandLine: afterUpdateCommand) }
        let isFlutter = FileManager.default.fileExists(atPath: projectRoot.appending(path: "pubspec.yaml").path)
        return isFlutter ? ToolCommand(program: "flutter", arguments: ["pub", "get"]) : nil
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
