import Foundation

/// Persists finished command records as JSON lines, one file per local day (`2026-10-31.jsonl`).
///
/// - Output is capped at `outputLimit` bytes per stream (start and end kept).
/// - Only failed background commands are written (see `CommandLog`); they keep a little stderr and no stdout.
/// - Files older than `retentionDays` are deleted by `prune`.
public struct CommandLogStore: Sendable {
    public let directory: URL
    public var retentionDays: Int
    public var outputLimit: Int

    public init(directory: URL, retentionDays: Int = 30, outputLimit: Int = 64 * 1024) {
        self.directory = directory
        self.retentionDays = retentionDays
        self.outputLimit = outputLimit
    }

    public func append(_ record: CommandRecord) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: Self.fileName(for: record.startedAt))
        var line = try Self.encoder.encode(persistedForm(of: record))
        line.append(0x0A)
        if !FileManager.default.fileExists(atPath: file.path) {
            FileManager.default.createFile(atPath: file.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: line)
    }

    /// Records from the retention window, oldest first. Lines that can't be decoded are skipped.
    public func load(now: Date = .now) -> [CommandRecord] {
        let cutoff = Self.cutoffDay(now: now, retentionDays: retentionDays)
        var records: [CommandRecord] = []
        for file in dayFiles() where file.day >= cutoff {
            guard let data = try? Data(contentsOf: file.url) else { continue }
            for line in data.split(separator: 0x0A) where !line.isEmpty {
                if let record = try? Self.decoder.decode(CommandRecord.self, from: line) {
                    records.append(record)
                }
            }
        }
        return records.sorted { $0.startedAt < $1.startedAt }
    }

    /// Deletes day files older than the retention window.
    public func prune(now: Date = .now) {
        let cutoff = Self.cutoffDay(now: now, retentionDays: retentionDays)
        for file in dayFiles() where file.day < cutoff {
            try? FileManager.default.removeItem(at: file.url)
        }
    }

    /// What gets written for a record: shortened output, and none for successful background commands.
    public func persistedForm(of record: CommandRecord) -> CommandRecord {
        var stored = record
        if record.action.isBackground {
            stored.stdout = .empty
            stored.stderr = record.isFailure ? record.stderr.limited(to: 4 * 1024) : .empty
        } else {
            stored.stdout = record.stdout.limited(to: outputLimit)
            stored.stderr = record.stderr.limited(to: outputLimit)
        }
        return stored
    }

    // MARK: - Files

    static func fileName(for date: Date) -> String {
        dayString(for: date) + ".jsonl"
    }

    private static func dayString(for date: Date) -> String {
        let components = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", components.year ?? 0, components.month ?? 0, components.day ?? 0)
    }

    /// `yyyy-MM-dd` strings sort chronologically, so the cutoff is compared as a string.
    private static func cutoffDay(now: Date, retentionDays: Int) -> String {
        let start = Calendar.current.date(byAdding: .day, value: -(retentionDays - 1), to: now) ?? now
        return dayString(for: start)
    }

    private func dayFiles() -> [(day: String, url: URL)] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.compactMap { name in
            guard name.hasSuffix(".jsonl"), name.wholeMatch(of: /\d{4}-\d{2}-\d{2}\.jsonl/) != nil else { return nil }
            return (String(name.dropLast(6)), directory.appending(path: name))
        }
        .sorted { $0.day < $1.day }
    }

    // MARK: - Coding

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(date.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .omitted)))
        }
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            if let date = try? Date(text, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .omitted)) {
                return date
            }
            return try Date(text, strategy: .iso8601)
        }
        return decoder
    }()
}
