/// Renders argument vectors as command lines that can be pasted into zsh or bash and run unchanged.
///
/// Rules:
/// - Words made only of characters that are inert in both shells stay bare (`git`, `libs/core`, `--format=%H`).
/// - Everything else goes in single quotes, where neither shell expands anything. A `'` inside becomes `'\''`.
/// - Arguments with control characters (newline, tab, …) use ANSI-C quoting (`$'line 1\nline 2'`), which zsh and
///   bash (including macOS's bash 3.2) both understand, so the pasted line stays on one line.
public enum ShellQuoting {
    /// Quotes one argument for zsh/bash.
    public static func quote(_ argument: String) -> String {
        if argument.isEmpty { return "''" }
        if argument.unicodeScalars.contains(where: isControl) { return ansiCQuoted(argument) }
        if isBare(argument) { return argument }
        return "'" + argument.replacing("'", with: #"'\''"#) + "'"
    }

    /// One command line: optional `NAME=value` prefixes, the executable as it should be typed, then the arguments.
    public static func commandLine(
        executable: String,
        arguments: [String],
        environmentPrefix: [(name: String, value: String)] = []
    ) -> String {
        let prefix = environmentPrefix.map { "\($0.name)=\(quote($0.value))" }
        return (prefix + [quote(executable)] + arguments.map(quote)).joined(separator: " ")
    }

    /// A zsh script that re-runs `lines` in order, changing directory whenever it differs from the previous line.
    /// `set -e` stops at the first failing command, like a Plan does.
    public static func script(_ lines: [ScriptLine]) -> String {
        var out = ["#!/bin/zsh", "set -e"]
        var currentDirectory: String?
        var currentComment: String?
        for line in lines {
            if let comment = line.comment, comment != currentComment {
                out.append("")
                out.append("# " + comment.replacing(/[\r\n]+/, with: " "))
                currentComment = comment
            }
            if line.directory != currentDirectory {
                out.append("cd " + quote(line.directory))
                currentDirectory = line.directory
            }
            out.append(line.command)
        }
        return out.joined(separator: "\n") + "\n"
    }

    public struct ScriptLine: Sendable, Hashable {
        public var directory: String
        public var command: String
        /// Written as a `#` comment above the first line of each group (e.g. the action title).
        public var comment: String?

        public init(directory: String, command: String, comment: String? = nil) {
            self.directory = directory
            self.command = command
            self.comment = comment
        }
    }

    // MARK: - Rules

    /// ASCII characters that have no special meaning to zsh (even with EXTENDED_GLOB) or bash inside a word.
    private static let bareCharacters: Set<UInt8> = Set(
        Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789@%+:,./_-=".utf8)
    )

    private static func isBare(_ argument: String) -> Bool {
        // zsh expands a word starting with `=` (`=git` → `/usr/bin/git`).
        guard argument.first != "=" else { return false }
        return argument.utf8.allSatisfy { bareCharacters.contains($0) }
    }

    private static func isControl(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value < 0x20 || scalar.value == 0x7F
    }

    private static func ansiCQuoted(_ argument: String) -> String {
        var body = ""
        for scalar in argument.unicodeScalars {
            switch scalar {
            case "\\": body += #"\\"#
            case "'": body += #"\'"#
            case "\n": body += #"\n"#
            case "\t": body += #"\t"#
            case "\r": body += #"\r"#
            default:
                if isControl(scalar) {
                    let hex = String(scalar.value, radix: 16)
                    body += #"\x"# + (hex.count == 1 ? "0" + hex : hex)
                } else {
                    body.unicodeScalars.append(scalar)
                }
            }
        }
        return "$'" + body + "'"
    }
}
