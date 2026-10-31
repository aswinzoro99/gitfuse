import Foundation

/// Which records the Command log shows.
public struct CommandLogFilter: Hashable, Sendable {
    /// Only commands in this repo (`libs/core`); nil shows all repos.
    public var repository: String?
    /// Case-insensitive match on the command line, its output and the action title.
    public var searchText: String
    public var showBackground: Bool

    public init(repository: String? = nil, searchText: String = "", showBackground: Bool = false) {
        self.repository = repository
        self.searchText = searchText
        self.showBackground = showBackground
    }

    public func matches(_ record: CommandRecord) -> Bool {
        if !showBackground, record.action.isBackground { return false }
        if let repository, record.repository != repository { return false }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return true }
        return [record.commandLine, record.stdout.text, record.stderr.text, record.action.title, record.note ?? ""]
            .contains { $0.localizedCaseInsensitiveContains(query) }
    }
}

/// One action and its commands, as a row group in the Command log.
public struct ActionGroup: Identifiable, Hashable, Sendable {
    public var action: ActionInfo
    /// Chronological.
    public var records: [CommandRecord]

    public var id: UUID { action.id }

    public enum Status: Hashable, Sendable {
        case running
        case succeeded
        /// `position` is 1-based: "stopped at 5 of 5".
        case failed(position: Int, of: Int)
    }

    public var status: Status {
        if records.contains(where: { $0.status == .running }) { return .running }
        if let index = records.firstIndex(where: \.isFailure) { return .failed(position: index + 1, of: records.count) }
        return .succeeded
    }

    /// Sum of the commands' durations (what the log shows as "11 commands · 1.9 s").
    public var totalDuration: TimeInterval { records.compactMap(\.duration).reduce(0, +) }

    public var startedAt: Date { records.first?.startedAt ?? action.startedAt }
}

public enum CommandLogGrouping {
    /// Groups matching records by action, in the order the actions started.
    public static func groups(_ records: [CommandRecord], filter: CommandLogFilter) -> [ActionGroup] {
        var order: [UUID] = []
        var byAction: [UUID: ActionGroup] = [:]
        for record in records where filter.matches(record) {
            if byAction[record.action.id] == nil {
                order.append(record.action.id)
                byAction[record.action.id] = ActionGroup(action: record.action, records: [])
            }
            byAction[record.action.id]?.records.append(record)
        }
        return order.compactMap { byAction[$0] }
            .map { group in
                var sorted = group
                sorted.records.sort { $0.startedAt < $1.startedAt }
                return sorted
            }
            .sorted { $0.startedAt < $1.startedAt }
    }

    /// Repo labels for the filter chips, the project root first, then alphabetically.
    public static func repositories(in records: [CommandRecord], showBackground: Bool, rootLabel: String?) -> [String] {
        var labels = Set(records.filter { showBackground || !$0.action.isBackground }.map(\.repository))
        var result: [String] = []
        if let rootLabel, labels.remove(rootLabel) != nil { result.append(rootLabel) }
        return result + labels.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// A zsh script that re-runs the groups' commands in order (refused and never-started commands are left out).
    public static func script(for groups: [ActionGroup]) -> String {
        let lines = groups.flatMap { group in
            group.records.compactMap { record -> ShellQuoting.ScriptLine? in
                switch record.status {
                case .refused: return nil
                case .cancelled where record.duration == 0: return nil
                default: break
                }
                let time = record.action.startedAt.formatted(date: .abbreviated, time: .shortened)
                return ShellQuoting.ScriptLine(directory: record.directory, command: record.commandLine,
                                               comment: "\(group.action.title) — \(time)")
            }
        }
        return ShellQuoting.script(lines)
    }
}
