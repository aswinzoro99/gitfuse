import Foundation

/// The command log for one scope (the app, or one project): recent records in memory, finished ones persisted.
///
/// Records arrive twice (start, then finish) with the same id; the log keeps the latest version. Observers get a
/// snapshot followed by every change.
///
/// Background commands (status refreshes, startup checks) are frequent, so they get their own, smaller memory budget
/// and only the failed ones are written to disk. They can never push the owner's own commands out of the log.
public actor CommandLog: CommandRecorder {
    public nonisolated let scope: LogScope
    private let store: CommandLogStore?
    private var window = CommandRecordWindow()
    private var subscribers: [UUID: AsyncStream<CommandLogEvent>.Continuation] = [:]
    private var loaded = false

    /// Records from user actions kept in memory; older ones stay on disk only.
    public static let memoryLimit = CommandRecordWindow.defaultLimit
    /// Background records kept in memory.
    public static let backgroundMemoryLimit = CommandRecordWindow.defaultBackgroundLimit

    public init(scope: LogScope, store: CommandLogStore?) {
        self.scope = scope
        self.store = store
    }

    public init(scope: LogScope, paths: AppPaths) {
        self.init(scope: scope, store: CommandLogStore(directory: paths.logDirectory(scope)))
    }

    /// Deletes expired day files and loads the retention window. Safe to call more than once.
    public func load(now: Date = .now) {
        guard !loaded, let store else { return }
        loaded = true
        store.prune(now: now)
        let persisted = store.load(now: now)
        let known = Set(window.records.map(\.id))
        window.replaceAll((persisted.filter { !known.contains($0.id) } + window.records).sorted { $0.startedAt < $1.startedAt })
        broadcast(.snapshot(window.records))
    }

    public func record(_ record: CommandRecord) {
        window.upsert(record)
        if Self.isPersisted(record) {
            try? store?.append(record)
        }
        broadcast(.upsert(record))
    }

    /// Finished commands from user actions, and background commands that failed.
    static func isPersisted(_ record: CommandRecord) -> Bool {
        record.status.isFinished && (!record.action.isBackground || record.isFailure)
    }

    /// Adds records collected elsewhere (e.g. while a project was being opened, before its log existed).
    public func add(contentsOf newRecords: [CommandRecord]) {
        for record in newRecords {
            self.record(record)
        }
    }

    public var all: [CommandRecord] { window.records }

    /// A snapshot of the current records, then every change, until the consumer stops listening.
    public func events() -> AsyncStream<CommandLogEvent> {
        let (stream, continuation) = AsyncStream<CommandLogEvent>.makeStream(bufferingPolicy: .unbounded)
        let id = UUID()
        subscribers[id] = continuation
        continuation.yield(.snapshot(window.records))
        continuation.onTermination = { _ in
            Task { await self.removeSubscriber(id) }
        }
        return stream
    }

    private func removeSubscriber(_ id: UUID) {
        subscribers[id] = nil
    }

    private func broadcast(_ event: CommandLogEvent) {
        for continuation in subscribers.values {
            continuation.yield(event)
        }
    }

}

/// Recent records in start order, with separate memory budgets for user and background commands. Shared by the log
/// and the views that mirror it, so both keep the same records.
public struct CommandRecordWindow: Sendable {
    public static let defaultLimit = 5_000
    public static let defaultBackgroundLimit = 2_000

    public private(set) var records: [CommandRecord] = []
    public let limit: Int
    public let backgroundLimit: Int
    /// How far over budget a kind may go before a trim (trimming in batches keeps appends cheap).
    public let slack: Int
    private var backgroundCount = 0

    public init(limit: Int = defaultLimit, backgroundLimit: Int = defaultBackgroundLimit, slack: Int = 100) {
        self.limit = limit
        self.backgroundLimit = backgroundLimit
        self.slack = slack
    }

    /// Replaces the record with the same id (searching from the newest), or appends it.
    public mutating func upsert(_ record: CommandRecord) {
        if let index = records.lastIndex(where: { $0.id == record.id }) {
            records[index] = record
            return
        }
        records.append(record)
        if record.action.isBackground { backgroundCount += 1 }
        trim()
    }

    public mutating func replaceAll(_ newRecords: [CommandRecord]) {
        records = newRecords
        backgroundCount = records.filter(\.action.isBackground).count
        trim()
    }

    /// Drops the oldest records of a kind once it is more than `slack` over budget.
    private mutating func trim() {
        let userCount = records.count - backgroundCount
        guard backgroundCount > backgroundLimit + slack || userCount > limit + slack else { return }
        var dropBackground = max(0, backgroundCount - backgroundLimit)
        var dropUser = max(0, userCount - limit)
        records.removeAll { record in
            if record.action.isBackground, dropBackground > 0 {
                dropBackground -= 1
                return true
            }
            if !record.action.isBackground, dropUser > 0 {
                dropUser -= 1
                return true
            }
            return false
        }
        backgroundCount = records.filter(\.action.isBackground).count
    }
}

public enum CommandLogEvent: Sendable {
    case snapshot([CommandRecord])
    case upsert(CommandRecord)
}

/// Collects records while there is no log to put them in yet (opening a folder before its project id is known).
public actor BufferedRecorder: CommandRecorder {
    private var records: [CommandRecord] = []

    public init() {}

    public func record(_ record: CommandRecord) {
        if let index = records.firstIndex(where: { $0.id == record.id }) {
            records[index] = record
        } else {
            records.append(record)
        }
    }

    /// Everything collected so far; the buffer is emptied.
    public func drain() -> [CommandRecord] {
        defer { records = [] }
        return records
    }
}
