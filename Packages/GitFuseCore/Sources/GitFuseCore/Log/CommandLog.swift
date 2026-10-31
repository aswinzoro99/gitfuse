import Foundation

/// The command log for one scope (the app, or one project): every record in memory, finished ones persisted.
///
/// Records arrive twice (start, then finish) with the same id; the log keeps the latest version. Observers get a
/// snapshot followed by every change.
public actor CommandLog: CommandRecorder {
    public nonisolated let scope: LogScope
    private let store: CommandLogStore?
    private var records: [CommandRecord] = []
    private var subscribers: [UUID: AsyncStream<CommandLogEvent>.Continuation] = [:]
    private var loaded = false

    /// Records kept in memory; older ones stay on disk only.
    public static let memoryLimit = 5_000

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
        let known = Set(records.map(\.id))
        records = (persisted.filter { !known.contains($0.id) } + records).sorted { $0.startedAt < $1.startedAt }
        trim()
        broadcast(.snapshot(records))
    }

    public func record(_ record: CommandRecord) {
        if let index = records.lastIndex(where: { $0.id == record.id }) {
            records[index] = record
        } else {
            records.append(record)
            trim()
        }
        if record.status.isFinished {
            try? store?.append(record)
        }
        broadcast(.upsert(record))
    }

    /// Adds records collected elsewhere (e.g. while a project was being opened, before its log existed).
    public func add(contentsOf newRecords: [CommandRecord]) {
        for record in newRecords {
            self.record(record)
        }
    }

    public var all: [CommandRecord] { records }

    /// A snapshot of the current records, then every change, until the consumer stops listening.
    public func events() -> AsyncStream<CommandLogEvent> {
        let (stream, continuation) = AsyncStream<CommandLogEvent>.makeStream(bufferingPolicy: .unbounded)
        let id = UUID()
        subscribers[id] = continuation
        continuation.yield(.snapshot(records))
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

    private func trim() {
        if records.count > Self.memoryLimit {
            records.removeFirst(records.count - Self.memoryLimit)
        }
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
