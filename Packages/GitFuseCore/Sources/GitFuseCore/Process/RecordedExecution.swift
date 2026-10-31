import Foundation

/// Runs a process and reports its `CommandRecord` to the action's recorder: once at start, once at the end.
/// Every process GitFuse starts goes through here, git or not.
enum RecordedExecution {
    /// Output kept in an in-memory record. Callers still get the complete output in `CommandResult`.
    static let recordOutputLimit = 256 * 1024

    static func run(
        _ spec: ProcessSpec,
        displayExecutable: String,
        repository: String,
        commandClass: CommandClass?,
        environment: [String: String],
        commandEnvironment: [String: String] = [:],
        action: ActionContext,
        acceptedExitCodes: Set<Int32> = [0],
        redactOutput: (@Sendable (_ stdout: Data) -> String)? = nil,
        onOutput: (@Sendable (OutputChunk) -> Void)? = nil
    ) async -> CommandResult {
        var record = CommandRecord(
            action: action.action, executablePath: spec.executable.path, displayExecutable: displayExecutable,
            arguments: spec.arguments, directory: spec.directory.path, repository: repository,
            commandClass: commandClass, environment: environment, commandEnvironment: commandEnvironment,
            acceptedExitCodes: acceptedExitCodes
        )
        await action.recorder.record(record)

        let outcome = await ProcessExecutor.run(spec, onOutput: redactOutput == nil ? onOutput : nil)
        record.duration = outcome.duration
        record.forceKilled = outcome.forceKilled
        record.status = switch outcome.termination {
        case .exited(let code): .exited(code)
        case .signaled(let signal): .signaled(signal)
        case .timedOut: .timedOut
        case .cancelled: .cancelled
        case .failedToLaunch(let message): .failedToLaunch(message)
        }
        if let redactOutput {
            record.note = redactOutput(outcome.stdout)
            record.stderr = CapturedOutput(outcome.stderr, limit: 4 * 1024)
        } else {
            record.stdout = CapturedOutput(outcome.stdout, limit: recordOutputLimit)
            record.stderr = CapturedOutput(outcome.stderr, limit: recordOutputLimit)
        }
        if record.forceKilled {
            let warning = "The process didn't stop when asked and was killed. If it was git, it may have left a lock file (e.g. .git/index.lock)."
            record.note = [record.note, warning].compactMap { $0 }.joined(separator: " ")
        }
        await action.recorder.record(record)
        return CommandResult(record: record, stdout: outcome.stdout, stderr: outcome.stderr)
    }

    /// Records a command that was never started (refused, or cancelled while waiting for a slot).
    static func notRun(
        arguments: [String], executable: URL, displayExecutable: String, directory: URL, repository: String,
        commandClass: CommandClass?, status: CommandStatus, action: ActionContext
    ) async -> CommandResult {
        let record = CommandRecord(
            action: action.action, executablePath: executable.path, displayExecutable: displayExecutable,
            arguments: arguments, directory: directory.path, repository: repository, commandClass: commandClass,
            duration: 0, status: status
        )
        await action.recorder.record(record)
        return CommandResult(record: record, stdout: Data(), stderr: Data())
    }

    /// Runs a non-git tool (login shell, ssh-add, xcode-select) with a record in the app log.
    static func runTool(
        _ executable: URL, arguments: [String], in directory: URL? = nil, environment: [String: String],
        displayName: String? = nil, timeout: Duration? = .seconds(30), action: ActionContext,
        acceptedExitCodes: Set<Int32> = [0], redactOutput: (@Sendable (Data) -> String)? = nil
    ) async -> CommandResult {
        let directory = directory ?? FileManager.default.homeDirectoryForCurrentUser
        let spec = ProcessSpec(executable: executable, arguments: arguments, directory: directory,
                               environment: environment, timeout: timeout)
        return await run(
            spec,
            displayExecutable: displayName
                ?? ExecutableSearch.displayName(for: executable, path: environment["PATH"]),
            repository: executable.lastPathComponent, commandClass: nil, environment: [:], action: action,
            acceptedExitCodes: acceptedExitCodes, redactOutput: redactOutput
        )
    }
}

/// Finds executables on a PATH and decides how they are displayed.
enum ExecutableSearch {
    /// The first executable called `name` on `path` (a colon-separated PATH value).
    static func find(_ name: String, path: String?) -> URL? {
        for directory in (path ?? "").split(separator: ":") where !directory.isEmpty {
            let candidate = URL(filePath: String(directory)).appending(path: name)
            if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        return nil
    }

    /// The bare name when typing it in a shell with this PATH runs this very binary; otherwise the full path.
    static func displayName(for executable: URL, path: String?) -> String {
        let name = executable.lastPathComponent
        guard let found = find(name, path: path) else { return executable.path }
        return found.resolvingSymlinksInPath().path == executable.resolvingSymlinksInPath().path ? name : executable.path
    }
}
