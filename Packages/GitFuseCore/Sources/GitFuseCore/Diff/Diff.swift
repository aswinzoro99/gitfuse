import Foundation

/// One line of a hunk.
public struct DiffLine: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case context
        case added
        case removed
        /// `\ No newline at end of file` after the line above it.
        case noNewlineMarker
    }

    public var kind: Kind
    /// The line without its `+`/`-`/space prefix and line ending. Invalid UTF-8 is shown with replacement characters;
    /// patches are built from `Hunk.raw`, never from this text.
    public var text: String
    /// Line number in the old file (context and removed lines).
    public var oldNumber: Int?
    /// Line number in the new file (context and added lines).
    public var newNumber: Int?
}

/// One `@@ … @@` hunk.
public struct Hunk: Hashable, Sendable, Identifiable {
    public var id: Int { index }
    /// Position in the file's hunk list.
    public var index: Int
    public var oldStart: Int
    public var oldCount: Int
    public var newStart: Int
    public var newCount: Int
    /// Text after the second `@@` (git's function context), trimmed.
    public var context: String
    public var lines: [DiffLine]
    /// The hunk's bytes exactly as git printed them, header included. Patches are built from these.
    public var raw: Data

    public var header: String { "@@ -\(oldStart),\(oldCount) +\(newStart),\(newCount) @@" }
    public var additions: Int { lines.filter { $0.kind == .added }.count }
    public var deletions: Int { lines.filter { $0.kind == .removed }.count }
}

/// The diff of one file, parsed from `git diff` patch output.
public struct FileDiff: Hashable, Sendable {
    public var oldPath: String?
    public var newPath: String?
    public var isNewFile: Bool
    public var isDeletedFile: Bool
    public var isBinary: Bool
    public var oldMode: String?
    public var newMode: String?
    /// Rename or copy similarity, e.g. 87.
    public var similarity: Int?
    /// The mode on the `index a..b <mode>` line (unchanged-mode files, e.g. 160000 for a submodule pointer).
    public var indexMode: String?
    public var isRename: Bool
    public var hunks: [Hunk]
    /// The file header (`diff --git` … `+++` lines) exactly as git printed it; a hunk patch is this plus the hunk.
    public var rawHeader: Data

    public var additions: Int { hunks.map(\.additions).reduce(0, +) }
    public var deletions: Int { hunks.map(\.deletions).reduce(0, +) }
    public var lineCount: Int { hunks.map(\.lines.count).reduce(0, +) }
    public var modeChanged: Bool { oldMode != nil && newMode != nil && oldMode != newMode }

    /// A patch containing only `hunk`, for `git apply --cached` (or `--reverse`).
    public func patch(for hunk: Hunk) -> Data {
        var data = rawHeader
        data.append(hunk.raw)
        return data
    }

    /// A patch with only the selected lines of `hunk` (indexes into `hunk.lines`), built from git's own bytes, for
    /// `git apply --cached --recount` (staging) or `--reverse` (unstaging, `reverse: true`). Like git-gui: when
    /// staging, unselected removals stay as context and unselected additions are left out; when unstaging (the patch
    /// is applied in reverse), the other way round. nil when no added or removed line is selected.
    public func patch(for hunk: Hunk, selecting selected: Set<Int>, reverse: Bool) -> Data? {
        guard hunk.lines.indices.contains(where: { selected.contains($0) && [.added, .removed].contains(hunk.lines[$0].kind) })
        else { return nil }
        // The hunk's raw lines: the @@ header, then one per DiffLine, in order.
        var rawLines: [Data] = []
        var start = hunk.raw.startIndex
        while start < hunk.raw.endIndex {
            let end = hunk.raw[start...].firstIndex(of: 0x0A).map { hunk.raw.index(after: $0) } ?? hunk.raw.endIndex
            rawLines.append(Data(hunk.raw[start..<end]))
            start = end
        }
        guard rawLines.count == hunk.lines.count + 1 else { return nil }
        var body = Data()
        var oldCount = 0
        var newCount = 0
        var previousKept = false
        for (index, line) in hunk.lines.enumerated() {
            var raw = rawLines[index + 1]
            let isSelected = selected.contains(index)
            switch line.kind {
            case .context:
                oldCount += 1
                newCount += 1
                previousKept = true
            case .added:
                if isSelected {
                    newCount += 1
                    previousKept = true
                } else if reverse {
                    raw[raw.startIndex] = 0x20  // stays staged: context for the reverse patch
                    oldCount += 1
                    newCount += 1
                    previousKept = true
                } else {
                    previousKept = false
                    continue
                }
            case .removed:
                if isSelected {
                    oldCount += 1
                    previousKept = true
                } else if reverse {
                    previousKept = false
                    continue
                } else {
                    raw[raw.startIndex] = 0x20  // not staged: still in the index, so context
                    oldCount += 1
                    newCount += 1
                    previousKept = true
                }
            case .noNewlineMarker:
                guard previousKept else { continue }
            }
            body.append(raw)
        }
        var data = rawHeader
        data.append(Data("@@ -\(hunk.oldStart),\(oldCount) +\(hunk.newStart),\(newCount) @@\n".utf8))
        data.append(body)
        return data
    }
}

/// Parses unified diff output from `git diff` (one or more files).
///
/// Unified diff is git's patch format (the input `git apply` reads), not prose: the parser reads headers and hunk
/// lines by their fixed prefixes and keeps every hunk's bytes so patches can be rebuilt exactly.
public enum DiffParser {
    public static func parse(_ output: Data) -> [FileDiff] {
        var files: [FileDiff] = []
        var current: FileDiff?
        var hunk: Hunk?
        var oldLine = 0
        var newLine = 0
        var inHeader = false

        func finishHunk() {
            if let finished = hunk { current?.hunks.append(finished) }
            hunk = nil
        }
        func finishFile() {
            finishHunk()
            if var finished = current {
                if finished.isNewFile { finished.oldPath = nil }
                if finished.isDeletedFile { finished.newPath = nil }
                files.append(finished)
            }
            current = nil
        }

        for rawLine in lines(of: output) {
            let line = rawLine.content
            if line.starts(with: Array("diff --git ".utf8)) || (current == nil && line.starts(with: Array("--- ".utf8))) {
                finishFile()
                current = FileDiff(oldPath: nil, newPath: nil, isNewFile: false, isDeletedFile: false, isBinary: false,
                                   oldMode: nil, newMode: nil, similarity: nil, indexMode: nil, isRename: false, hunks: [], rawHeader: Data())
                inHeader = true
                if line.starts(with: Array("--- ".utf8)) {
                    current?.rawHeader.append(rawLine.bytes)
                    current?.oldPath = path(after: "--- ", in: line)
                    continue
                }
                current?.rawHeader.append(rawLine.bytes)
                // Binary and mode-only diffs have no ---/+++ lines; take the paths from the header.
                if let paths = headerPaths(line) {
                    current?.oldPath = paths.old
                    current?.newPath = paths.new
                }
                continue
            }
            guard current != nil else { continue }

            if line.starts(with: Array("@@ ".utf8)), let parsed = hunkHeader(line) {
                finishHunk()
                inHeader = false
                hunk = Hunk(index: current!.hunks.count, oldStart: parsed.oldStart, oldCount: parsed.oldCount,
                            newStart: parsed.newStart, newCount: parsed.newCount, context: parsed.context, lines: [],
                            raw: rawLine.bytes)
                oldLine = parsed.oldStart
                newLine = parsed.newStart
                continue
            }

            if inHeader {
                current?.rawHeader.append(rawLine.bytes)
                let text = String(decoding: line, as: UTF8.self)
                if text.hasPrefix("new file mode ") {
                    current?.isNewFile = true
                    current?.newMode = String(text.dropFirst("new file mode ".count))
                } else if text.hasPrefix("deleted file mode ") {
                    current?.isDeletedFile = true
                    current?.oldMode = String(text.dropFirst("deleted file mode ".count))
                } else if text.hasPrefix("old mode ") {
                    current?.oldMode = String(text.dropFirst("old mode ".count))
                } else if text.hasPrefix("new mode ") {
                    current?.newMode = String(text.dropFirst("new mode ".count))
                } else if text.hasPrefix("index "), let mode = text.split(separator: " ").dropFirst(2).first {
                    current?.indexMode = String(mode)
                } else if text.hasPrefix("similarity index ") {
                    current?.similarity = Int(text.dropFirst("similarity index ".count).dropLast())
                } else if text.hasPrefix("rename from ") {
                    current?.isRename = true
                    current?.oldPath = String(text.dropFirst("rename from ".count))
                } else if text.hasPrefix("rename to ") {
                    current?.newPath = String(text.dropFirst("rename to ".count))
                } else if text.hasPrefix("Binary files ") || text == "GIT binary patch" {
                    current?.isBinary = true
                } else if text.hasPrefix("--- ") {
                    if current?.isRename != true { current?.oldPath = path(after: "--- ", in: line) }
                } else if text.hasPrefix("+++ ") {
                    if current?.isRename != true { current?.newPath = path(after: "+++ ", in: line) }
                }
                continue
            }

            guard hunk != nil, let first = line.first else { continue }
            hunk?.raw.append(rawLine.bytes)
            let text = String(decoding: line.dropFirst(), as: UTF8.self)
            switch first {
            case UInt8(ascii: "+"):
                hunk?.lines.append(DiffLine(kind: .added, text: text, oldNumber: nil, newNumber: newLine))
                newLine += 1
            case UInt8(ascii: "-"):
                hunk?.lines.append(DiffLine(kind: .removed, text: text, oldNumber: oldLine, newNumber: nil))
                oldLine += 1
            case UInt8(ascii: " "):
                hunk?.lines.append(DiffLine(kind: .context, text: text, oldNumber: oldLine, newNumber: newLine))
                oldLine += 1
                newLine += 1
            case UInt8(ascii: "\\"):
                hunk?.lines.append(DiffLine(kind: .noNewlineMarker, text: String(decoding: line, as: UTF8.self),
                                            oldNumber: nil, newNumber: nil))
            default:
                break
            }
        }
        finishFile()
        return files
    }

    /// Lines with their exact bytes (line ending included) and their content (without `\n`; a `\r` before it stays
    /// in the bytes but is dropped from the content).
    private static func lines(of data: Data) -> [(bytes: Data, content: Data.SubSequence)] {
        var result: [(Data, Data.SubSequence)] = []
        var start = data.startIndex
        while start < data.endIndex {
            let end = data[start...].firstIndex(of: 0x0A) ?? data.endIndex
            let next = end < data.endIndex ? data.index(after: end) : end
            var content = data[start..<end]
            if content.last == 0x0D { content = content.dropLast() }
            result.append((Data(data[start..<next]), content))
            start = next
        }
        return result
    }

    private static func hunkHeader(_ line: Data.SubSequence) -> (oldStart: Int, oldCount: Int, newStart: Int, newCount: Int, context: String)? {
        let text = String(decoding: line, as: UTF8.self)
        guard let match = text.firstMatch(of: /^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@ ?(.*)$/),
              let oldStart = Int(match.1), let newStart = Int(match.3)
        else { return nil }
        return (oldStart, match.2.flatMap { Int($0) } ?? 1, newStart, match.4.flatMap { Int($0) } ?? 1,
                String(match.5).trimmingCharacters(in: .whitespaces))
    }

    /// Paths from `diff --git a/<old> b/<new>`: quoted (`"a/…" "b/…"`), or unquoted where both are usually the same.
    private static func headerPaths(_ line: Data.SubSequence) -> (old: String, new: String)? {
        let text = String(decoding: line.dropFirst("diff --git ".count), as: UTF8.self)
        if text.hasPrefix("\""), let end = text.dropFirst().firstIndex(of: "\"") {
            let first = unquote(String(text[text.index(after: text.startIndex)..<end]))
            var rest = text[text.index(after: end)...].trimmingCharacters(in: .whitespaces)
            if rest.hasPrefix("\""), rest.hasSuffix("\""), rest.count >= 2 { rest = unquote(String(rest.dropFirst().dropLast())) }
            guard first.hasPrefix("a/"), rest.hasPrefix("b/") else { return nil }
            return (String(first.dropFirst(2)), String(rest.dropFirst(2)))
        }
        guard text.hasPrefix("a/") else { return nil }
        // "a/x b/x": when both halves are equal the split is unambiguous even with spaces in the name.
        let body = text.dropFirst(2)
        let half = (body.count - 3) / 2
        if body.count >= 3, (body.count - 3) % 2 == 0 {
            let old = body.prefix(half)
            let separatorStart = body.index(body.startIndex, offsetBy: half)
            let new = body[body.index(separatorStart, offsetBy: 3)...]
            if body[separatorStart...].hasPrefix(" b/"), old == new { return (String(old), String(new)) }
        }
        guard let separator = text.range(of: " b/", options: .backwards) else { return nil }
        return (String(text[text.index(text.startIndex, offsetBy: 2)..<separator.lowerBound]), String(text[separator.upperBound...]))
    }

    /// `a/path`, `b/path` or `/dev/null` (nil). Quoted paths (git's C-style quoting) are unquoted.
    private static func path(after prefix: String, in line: Data.SubSequence) -> String? {
        var text = String(decoding: line.dropFirst(prefix.utf8.count), as: UTF8.self)
        if let tab = text.firstIndex(of: "\t") { text = String(text[..<tab]) }
        if text == "/dev/null" { return nil }
        if text.hasPrefix("\""), text.hasSuffix("\""), text.count >= 2 { text = unquote(String(text.dropFirst().dropLast())) }
        if text.hasPrefix("a/") || text.hasPrefix("b/") { text.removeFirst(2) }
        return text
    }

    /// Reverses git's C-style path quoting (`\t`, `\n`, `\"`, `\\`, octal bytes).
    static func unquote(_ text: String) -> String {
        var bytes: [UInt8] = []
        var iterator = Array(text.utf8).makeIterator()
        while let byte = iterator.next() {
            guard byte == UInt8(ascii: "\\"), let next = iterator.next() else {
                bytes.append(byte)
                continue
            }
            switch next {
            case UInt8(ascii: "n"): bytes.append(0x0A)
            case UInt8(ascii: "t"): bytes.append(0x09)
            case UInt8(ascii: "r"): bytes.append(0x0D)
            case UInt8(ascii: "\""): bytes.append(0x22)
            case UInt8(ascii: "\\"): bytes.append(0x5C)
            case UInt8(ascii: "0")...UInt8(ascii: "7"):
                var value = Int(next - UInt8(ascii: "0"))
                for _ in 0..<2 {
                    guard let digit = iterator.next() else { break }
                    value = value * 8 + Int(digit - UInt8(ascii: "0"))
                }
                bytes.append(UInt8(truncatingIfNeeded: value))
            default:
                bytes.append(next)
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}

/// `git diff --numstat -z` output: per path, lines added and deleted (nil for binary files).
public enum NumstatParser {
    public struct Entry: Hashable, Sendable {
        public var additions: Int?
        public var deletions: Int?
    }

    /// Keyed by the (new) path.
    public static func parse(_ output: Data) -> [String: Entry] {
        var result: [String: Entry] = [:]
        let fields = output.split(separator: 0, omittingEmptySubsequences: false)
        var index = fields.startIndex
        while index < fields.endIndex {
            let field = fields[index]
            index += 1
            guard !field.isEmpty else { continue }
            // "added\tdeleted\tpath", or "added\tdeleted\t" followed by NUL old NUL new for renames.
            let parts = field.split(separator: 0x09, maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3 else { continue }
            let entry = Entry(additions: Int(String(decoding: parts[0], as: UTF8.self)),
                              deletions: Int(String(decoding: parts[1], as: UTF8.self)))
            if parts[2].isEmpty {
                guard index + 1 < fields.endIndex else { break }
                let newPath = String(decoding: fields[index + 1], as: UTF8.self)
                index += 2
                result[newPath] = entry
            } else {
                result[String(decoding: parts[2], as: UTF8.self)] = entry
            }
        }
        return result
    }
}
