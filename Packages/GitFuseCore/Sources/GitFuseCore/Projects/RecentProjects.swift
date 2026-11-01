import Foundation

/// A project in the welcome window's list.
public struct RecentProject: Codable, Hashable, Sendable, Identifiable {
    public var id: ProjectID
    /// The repository's top folder (real path).
    public var path: String
    public var name: String
    /// As of the last open or refresh.
    public var head: HeadState?
    public var submodules: SubmoduleSummary?
    public var lastOpened: Date
    /// The project's state when GitFuse last refreshed it (closed projects aren't refreshed). nil until then.
    public var health: ProjectHealthSummary?

    public init(id: ProjectID, path: String, name: String, head: HeadState?, submodules: SubmoduleSummary?, lastOpened: Date,
                health: ProjectHealthSummary? = nil) {
        self.id = id
        self.path = path
        self.name = name
        self.head = head
        self.submodules = submodules
        self.lastOpened = lastOpened
        self.health = health
    }

    public init(_ assessment: RepoAssessment, openedAt: Date = .now, health: ProjectHealthSummary? = nil) {
        self.init(id: assessment.projectID, path: assessment.root.path, name: assessment.name, head: assessment.head,
                  submodules: assessment.submodules, lastOpened: openedAt, health: health)
    }

    /// The folder no longer exists (moved, deleted, or on a disconnected drive). Shown as missing, never removed
    /// automatically.
    public var isMissing: Bool {
        var isDirectory: ObjCBool = false
        return !FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) || !isDirectory.boolValue
    }

    /// Two-letter avatar: first letters of the first two words (`android-app` → `AA`), else the first two letters.
    public var initials: String {
        let words = name.split(whereSeparator: { "-_. ".contains($0) }).filter { !$0.isEmpty }
        let letters = words.count >= 2 ? [words[0].first, words[1].first].compactMap { $0 } : Array(name.prefix(2))
        return String(letters).uppercased()
    }
}

/// Recent projects, newest first, stored as JSON in Application Support.
public struct RecentProjectsStore: Sendable {
    public static let limit = 20
    public let file: URL

    public init(file: URL) {
        self.file = file
    }

    public init(paths: AppPaths) {
        self.init(file: paths.recentProjectsFile)
    }

    public func load() -> [RecentProject] {
        guard let data = try? Data(contentsOf: file),
              let projects = try? Self.decoder.decode([RecentProject].self, from: data)
        else { return [] }
        return projects
    }

    public func save(_ projects: [RecentProject]) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.encoder.encode(projects).write(to: file, options: .atomic)
    }

    /// Moves (or adds) the project to the front and keeps at most `limit` entries.
    public static func recordingOpen(_ project: RecentProject, in list: [RecentProject]) -> [RecentProject] {
        Array(([project] + list.filter { $0.id != project.id }).prefix(limit))
    }

    /// Updates branch, submodule and health info without changing the order or the last-opened date.
    public static func updating(_ id: ProjectID, head: HeadState?, submodules: SubmoduleSummary? = nil,
                                health: ProjectHealthSummary? = nil, in list: [RecentProject]) -> [RecentProject] {
        list.map { project in
            guard project.id == id else { return project }
            var updated = project
            if let head { updated.head = head }
            if let submodules { updated.submodules = submodules }
            if let health { updated.health = health }
            return updated
        }
    }

    public static func removing(_ id: ProjectID, from list: [RecentProject]) -> [RecentProject] {
        list.filter { $0.id != id }
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
