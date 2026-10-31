import Foundation

/// The user action (or background job) a group of commands belongs to, e.g. "Open project" or "Push in order".
public struct ActionInfo: Codable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public var title: String
    public var startedAt: Date
    /// Automatic work (status refreshes, startup checks). The Command log hides these by default.
    public var isBackground: Bool

    public init(title: String, isBackground: Bool = false, id: UUID = UUID(), startedAt: Date = .now) {
        self.id = id
        self.title = title
        self.startedAt = startedAt
        self.isBackground = isBackground
    }

    public static func background(_ title: String) -> ActionInfo {
        ActionInfo(title: title, isBackground: true)
    }
}

/// Receives every `CommandRecord`: once when the command starts (`.running`) and again, with the same id,
/// when it finishes.
public protocol CommandRecorder: Sendable {
    func record(_ record: CommandRecord) async
}

/// Where a command's record goes and which action it belongs to.
public struct ActionContext: Sendable {
    public var action: ActionInfo
    public var recorder: any CommandRecorder

    public init(_ action: ActionInfo, recorder: any CommandRecorder) {
        self.action = action
        self.recorder = recorder
    }
}

public enum CommandStatus: Codable, Hashable, Sendable {
    case running
    case exited(Int32)
    /// Ended by a signal GitFuse didn't send (a crash).
    case signaled(Int32)
    case timedOut
    case cancelled
    case failedToLaunch(String)
    /// Never run: it needs an approved plan.
    case refused(String)

    public var isFinished: Bool { self != .running }
    public var succeeded: Bool { self == .exited(0) }
    public var exitCode: Int32? {
        if case .exited(let code) = self { code } else { nil }
    }
}

/// Command output as kept in the log: UTF-8 text, shortened to its start and end when it is very large.
public struct CapturedOutput: Codable, Hashable, Sendable {
    public var text: String
    /// Size of the full output in bytes.
    public var byteCount: Int
    public var isTruncated: Bool

    public static let empty = CapturedOutput(text: "", byteCount: 0, isTruncated: false)

    public init(text: String, byteCount: Int, isTruncated: Bool) {
        self.text = text
        self.byteCount = byteCount
        self.isTruncated = isTruncated
    }

    /// Keeps the first three quarters and the last quarter of `limit` bytes when `data` is larger.
    public init(_ data: Data, limit: Int) {
        guard data.count > limit else {
            self.init(text: String(decoding: data, as: UTF8.self), byteCount: data.count, isTruncated: false)
            return
        }
        let headCount = limit * 3 / 4
        let tailCount = limit - headCount
        let head = String(decoding: data.prefix(headCount), as: UTF8.self)
        let tail = String(decoding: data.suffix(tailCount), as: UTF8.self)
        let omitted = data.count - headCount - tailCount
        self.init(
            text: head + "\n… \(omitted.formatted()) bytes not kept …\n" + tail,
            byteCount: data.count, isTruncated: true
        )
    }

    /// Shortens already-captured output further (used when persisting).
    public func limited(to limit: Int) -> CapturedOutput {
        guard text.utf8.count > limit else { return self }
        var shorter = CapturedOutput(Data(text.utf8), limit: limit)
        shorter.byteCount = byteCount
        return shorter
    }
}

/// One command GitFuse ran (or refused to run), exactly as it ran.
public struct CommandRecord: Codable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public var action: ActionInfo
    /// Absolute path of the binary that ran.
    public var executablePath: String
    /// How the executable is typed in the displayed line: `git` when the owner's login shell resolves `git` to the
    /// same binary, otherwise the full path.
    public var displayExecutable: String
    public var arguments: [String]
    /// Working directory (absolute).
    public var directory: String
    /// Short repo label for filter chips: the `-C` path (`libs/core`) or the directory name (`android-app`).
    public var repository: String
    /// nil for non-git tools (login shell, ssh-add, xcode-select).
    public var commandClass: CommandClass?
    /// Variables GitFuse sets on every command of this kind (GIT_TERMINAL_PROMPT=0, …). Shown in the details.
    public var environment: [String: String]
    /// Extra variables set for this command only. Shown inline as `NAME=value` before the command.
    public var commandEnvironment: [String: String]
    public var startedAt: Date
    /// Seconds; nil while running.
    public var duration: TimeInterval?
    public var status: CommandStatus
    /// The process ignored the polite stop request and was killed with SIGKILL; git may have left a lock file.
    public var forceKilled: Bool
    public var stdout: CapturedOutput
    public var stderr: CapturedOutput
    /// Explains anything special about this record, e.g. why its output isn't kept.
    public var note: String?
    /// Exit codes that are a normal answer for this command, e.g. 1 from `symbolic-ref -q HEAD` on a detached HEAD.
    /// The log shows them as answers, not failures.
    public var acceptedExitCodes: Set<Int32>

    public init(
        id: UUID = UUID(), action: ActionInfo, executablePath: String, displayExecutable: String, arguments: [String],
        directory: String, repository: String, commandClass: CommandClass?, environment: [String: String] = [:],
        commandEnvironment: [String: String] = [:], startedAt: Date = .now, duration: TimeInterval? = nil,
        status: CommandStatus = .running, forceKilled: Bool = false, stdout: CapturedOutput = .empty,
        stderr: CapturedOutput = .empty, note: String? = nil, acceptedExitCodes: Set<Int32> = [0]
    ) {
        self.id = id
        self.action = action
        self.executablePath = executablePath
        self.displayExecutable = displayExecutable
        self.arguments = arguments
        self.directory = directory
        self.repository = repository
        self.commandClass = commandClass
        self.environment = environment
        self.commandEnvironment = commandEnvironment
        self.startedAt = startedAt
        self.duration = duration
        self.status = status
        self.forceKilled = forceKilled
        self.stdout = stdout
        self.stderr = stderr
        self.note = note
        self.acceptedExitCodes = acceptedExitCodes
    }

    /// Finished, and not with an accepted exit code (includes refused, timed out, cancelled, failed to launch).
    public var isFailure: Bool {
        switch status {
        case .running: false
        case .exited(let code): !acceptedExitCodes.contains(code)
        default: true
        }
    }

    /// The copy-pasteable line, run from `directory`.
    public var commandLine: String {
        ShellQuoting.commandLine(
            executable: displayExecutable,
            arguments: arguments,
            environmentPrefix: commandEnvironment.sorted { $0.key < $1.key }.map { (name: $0.key, value: $0.value) }
        )
    }
}

/// The result of a finished command: its record plus the complete, untruncated output.
public struct CommandResult: Sendable {
    public let record: CommandRecord
    public let stdout: Data
    public let stderr: Data

    public var status: CommandStatus { record.status }
    public var succeeded: Bool { record.status.succeeded }
    /// Exited with one of the accepted exit codes.
    public var isAnswer: Bool { record.status.isFinished && !record.isFailure }
    public var exitCode: Int32? { record.status.exitCode }
    public var stdoutText: String { String(decoding: stdout, as: UTF8.self) }
    public var stderrText: String { String(decoding: stderr, as: UTF8.self) }

    /// stdout without the trailing newline git prints after single-value answers.
    public var trimmedStdout: String {
        var text = stdoutText
        while text.hasSuffix("\n") || text.hasSuffix("\r") { text.removeLast() }
        return text
    }

    /// Returns self when the command exited 0, otherwise throws `CommandFailure`.
    @discardableResult
    public func requireSuccess() throws(CommandFailure) -> CommandResult {
        guard succeeded else { throw CommandFailure(record: record, stderr: stderrText) }
        return self
    }
}

/// A command that ran but didn't exit 0 (or timed out, was cancelled, failed to launch).
public struct CommandFailure: Error, Sendable {
    public let record: CommandRecord
    /// git's own message, shown verbatim to the owner. Never parsed.
    public let stderr: String
}
