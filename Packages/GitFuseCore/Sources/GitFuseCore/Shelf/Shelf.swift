import Foundation

/// A shelf: changes put aside as patch files, like Android Studio's Shelf. Unlike a stash it can hold just some
/// files, covers several repositories under one name, and lives outside git (in GitFuse's own folder), so it
/// survives branch switches and isn't tied to a repository's stash list.
///
/// git writes and applies the patches (see `Shelver`); GitFuse only keeps the files and this description.
public struct Shelf: Codable, Identifiable, Hashable, Sendable {
    /// One repository's part of the shelf.
    public struct Part: Codable, Hashable, Sendable {
        /// Repository path relative to the project root; empty for the root repository.
        public var repository: String
        /// The patch's file name inside the shelf's folder.
        public var patchFile: String
        public var files: Int

        public init(repository: String, patchFile: String, files: Int) {
            self.repository = repository
            self.patchFile = patchFile
            self.files = files
        }
    }

    public var id: String
    public var name: String
    public var date: Date
    public var parts: [Part]

    public init(id: String = UUID().uuidString, name: String, date: Date = .now, parts: [Part]) {
        self.id = id
        self.name = name
        self.date = date
        self.parts = parts
    }

    public var fileCount: Int { parts.map(\.files).reduce(0, +) }
}

/// A project's shelves on disk: `<Application Support>/GitFuse/shelves/<project>/<shelf id>/` with one `.patch` per
/// repository and `shelf.json`. A folder without `shelf.json` is a shelve that never finished and is ignored.
public struct ShelfStore: Sendable {
    public let directory: URL

    public init(paths: AppPaths, project: ProjectID) {
        directory = paths.root.appending(path: "shelves", directoryHint: .isDirectory)
            .appending(path: project.rawValue, directoryHint: .isDirectory)
    }

    public init(directory: URL) {
        self.directory = directory
    }

    public func folder(_ id: String) -> URL { directory.appending(path: id, directoryHint: .isDirectory) }

    public func patchURL(_ shelf: Shelf, _ part: Shelf.Part) -> URL { folder(shelf.id).appending(path: part.patchFile) }

    /// Newest first.
    public func list() -> [Shelf] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return folders.compactMap { folder in
            guard let data = try? Data(contentsOf: folder.appending(path: "shelf.json")) else { return nil }
            return try? decoder.decode(Shelf.self, from: data)
        }
        .sorted { $0.date > $1.date }
    }

    /// Creates the shelf's folder (git writes the patches into it).
    public func prepare(_ id: String) throws {
        try FileManager.default.createDirectory(at: folder(id), withIntermediateDirectories: true)
    }

    public func save(_ shelf: Shelf) throws {
        try prepare(shelf.id)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(shelf).write(to: folder(shelf.id).appending(path: "shelf.json"), options: .atomic)
    }

    /// Moves the shelf's folder to the Trash (so a deleted shelf can still be recovered from there).
    @discardableResult
    public func delete(_ shelf: Shelf) throws -> URL {
        try Discarder.moveToTrash(folder(shelf.id))
    }

    /// Removes the folders of shelves that never finished (a cancelled card): a shelf is recorded as soon as any of
    /// its patches was taken out of the working files, so a folder without `shelf.json` holds nothing that's missing
    /// elsewhere.
    public func pruneUnfinished() {
        let folders = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for folder in folders where !FileManager.default.fileExists(atPath: folder.appending(path: "shelf.json").path) {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    /// The files in one repository's patch (nil when the patch is missing or too large to show).
    public func files(_ shelf: Shelf, _ part: Shelf.Part) -> [FileDiff]? {
        guard let data = try? Data(contentsOf: patchURL(shelf, part)), data.count <= DiffLoader.maximumBytes else { return nil }
        return DiffParser.parse(data)
    }
}

/// Builds the plans that shelve and unshelve. Every step is a plain git command:
///
/// Shelve, per repository:
/// 1. `git add -- <paths>`: stage exactly the chosen files (new files included), so one diff holds all of each.
/// 2. `git diff --cached --binary --output=<patch> -- <paths>`: git writes the patch.
/// 3. `git apply --reverse --index <patch>`: take exactly that patch back out of the index and the working files.
///    It removes only what the patch holds and fails as a whole otherwise, so nothing outside the shelf can be lost.
///
/// Unshelve: `git apply <patch>` (working files only, all or nothing), or `git apply --3way` to merge when the
/// files have changed since.
public enum Shelver {
    public struct Item: Hashable, Sendable {
        public var repository: String
        /// Paths relative to the repository (for a rename: both the new and the old path).
        public var paths: [String]
        /// Changed files, for the shelf's description.
        public var files: Int

        public init(repository: String, paths: [String], files: Int) {
            self.repository = repository
            self.paths = paths
            self.files = files
        }
    }

    static let diffOptions = ["--binary", "--no-renames", "--no-color", "--no-ext-diff", "--no-textconv", "--ignore-submodules=all",
                              "--src-prefix=a/", "--dst-prefix=b/"]

    /// The shelf as it will be once every repository is done, and the plan that makes it.
    public static func shelve(_ items: [Item], name: String, id: String = UUID().uuidString, date: Date = .now,
                              store: ShelfStore, root: URL, rootName: String) -> (shelf: Shelf, plan: Plan) {
        var parts: [Shelf.Part] = []
        var stages: [PlanStage] = []
        for (index, item) in items.enumerated() where !item.paths.isEmpty {
            let part = Shelf.Part(repository: item.repository, patchFile: "\(index + 1).patch", files: item.files)
            let patch = store.folder(id).appending(path: part.patchFile).path
            let repositoryName = item.repository.isEmpty ? rootName : item.repository
            let count = item.files == 1 ? "1 file" : "\(item.files) files"
            parts.append(part)
            stages.append(PlanStage(repository: item.repository, summary: "Shelve \(count)", steps: [
                PlanStep(repository: item.repository, arguments: ["--literal-pathspecs", "add", "--"] + item.paths,
                         explanation: "Stage \(count) in \(repositoryName) (new files too), so one patch can hold everything in them.",
                         risk: .safe),
                PlanStep(repository: item.repository,
                         arguments: ["--literal-pathspecs", "diff", "--cached"] + diffOptions + ["--output=\(patch)", "--"] + item.paths,
                         explanation: "Write those changes to a patch file in GitFuse's shelf folder.", risk: .safe),
                PlanStep(repository: item.repository, arguments: ["apply", "--reverse", "--index", patch],
                         explanation: "Take exactly that patch back out of \(repositoryName). Only what the patch holds is removed; if it doesn't fit, nothing changes.",
                         risk: .caution),
            ]))
        }
        let shelf = Shelf(id: id, name: name, date: date, parts: parts)
        let title = parts.count == 1 ? "Shelve \(parts[0].files == 1 ? "1 file" : "\(parts[0].files) files")"
            : "Shelve \(shelf.fileCount) files in \(parts.count) repos"
        return (shelf, Plan(title: title, projectRoot: root, stages: stages))
    }

    /// The parts of `shelf` that were really shelved by a run of `plan`: every step of their repository succeeded.
    /// (A run that stops midway leaves the earlier repositories shelved; those must be kept.)
    public static func completed(_ shelf: Shelf, plan: Plan, summary: PlanRunSummary) -> Shelf? {
        var done = shelf
        done.parts = shelf.parts.filter { part in
            guard let stage = plan.stages.first(where: { $0.repository == part.repository }) else { return false }
            return stage.steps.allSatisfy { if case .succeeded? = summary.states[$0.id] { true } else { false } }
        }
        return done.parts.isEmpty ? nil : done
    }

    /// Brings a shelf's changes back into the working files (not staged).
    /// - Parameter threeWay: merge with `git apply --3way` when the files changed since (conflicts are left as
    ///   markers to resolve, and cleanly applied files end up staged); otherwise all or nothing.
    public static func unshelve(_ shelf: Shelf, threeWay: Bool = false, store: ShelfStore, root: URL, rootName: String) -> Plan {
        let steps = shelf.parts.map { part in
            let name = part.repository.isEmpty ? rootName : part.repository
            return PlanStep(
                repository: part.repository,
                arguments: ["apply"] + (threeWay ? ["--3way"] : []) + ["--whitespace=nowarn", store.patchURL(shelf, part).path],
                explanation: threeWay
                    ? "Merge the shelved changes into \(name). Files that changed since get conflict markers to resolve."
                    : "Bring the shelved changes back into \(name)'s working files. If they don't fit, nothing changes.",
                risk: .caution)
        }
        return Plan(title: "Unshelve “\(shelf.name)”", projectRoot: root, steps: steps)
    }
}

extension Stasher {
    /// The files a stash holds, with their diffs: what changed since the commit it was made on, plus the new
    /// (untracked) files it took along.
    ///
    /// Read with `git diff <stash>^1 <stash>` and `git show <stash>^3` rather than `git stash show --patch`: with
    /// `--src-prefix`/`--dst-prefix`, git 2.54's `stash show` prints paths with stray bytes in front.
    public static func files(of entry: StashEntry, repository: String, root: URL, runner: GitRunner,
                             action: ActionContext) async -> [FileDiff]? {
        let reader = GitReader(runner: runner, root: root, action: action)
        guard let tracked = await reader.run(repository, ["diff", "--find-renames"] + DiffLoader.formatOptions
                                                 + [entry.commit + "^1", entry.commit]),
              tracked.succeeded, tracked.stdout.count <= DiffLoader.maximumBytes
        else { return nil }
        var files = DiffParser.parse(tracked.stdout)
        // A stash made with --include-untracked has a third parent: a commit holding only the new files.
        let untracked = entry.commit + "^3"
        if await reader.hasCommit(repository, untracked),
           let added = await reader.run(repository, ["show", "--no-show-signature", "--format="] + DiffLoader.formatOptions + [untracked]),
           added.succeeded, added.stdout.count <= DiffLoader.maximumBytes {
            files += DiffParser.parse(added.stdout)
        }
        return files
    }
}
