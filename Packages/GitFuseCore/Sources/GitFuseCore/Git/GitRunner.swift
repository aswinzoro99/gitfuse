import Foundation

/// Runs every git command GitFuse issues (CLAUDE.md → rules 1–3).
///
/// - Each run produces a `CommandRecord` for the action's recorder (start and finish), including refused runs.
/// - `readOnly`, `indexOnly` and `network` commands run directly. `historyOrRemote` commands only run as a step of an
///   `ApprovedPlan`; anything else is refused and recorded as "not run".
/// - git always gets `GIT_TERMINAL_PROMPT=0` (never wait for credentials), `GIT_EDITOR=false` (fail instead of waiting
///   for an editor) and stdin from `/dev/null`; `readOnly` commands also get `GIT_OPTIONAL_LOCKS=0`.
/// - At most `maxConcurrentProcesses` git processes run at once, across all projects.
public actor GitRunner {
    public nonisolated let installation: GitInstallation
    public nonisolated let terminationGrace: Duration
    private let limiter: AsyncLimiter

    public init(installation: GitInstallation, maxConcurrentProcesses: Int = 8, terminationGrace: Duration = .seconds(3)) {
        self.installation = installation
        self.terminationGrace = terminationGrace
        limiter = AsyncLimiter(limit: maxConcurrentProcesses)
    }

    public enum Timeout: Sendable, Hashable {
        /// 120 s for readOnly and indexOnly commands; none for network and history commands (they get a Cancel button).
        case automatic
        case none
        case after(Duration)

        func resolved(for commandClass: CommandClass) -> Duration? {
            switch self {
            case .none: nil
            case .after(let duration): duration
            case .automatic:
                switch commandClass {
                case .readOnly, .indexOnly: .seconds(120)
                case .network, .historyOrRemote: nil
                }
            }
        }
    }

    /// Runs a `readOnly`, `indexOnly` or `network` command. `historyOrRemote` commands are refused (and recorded).
    ///
    /// - Parameters:
    ///   - arguments: Everything after `git`, e.g. `["-C", "libs/core", "status", "--porcelain=v2", "-z"]`.
    ///   - directory: Working directory, normally the project root.
    ///   - environment: Extra variables for this command only; they appear inline in the displayed line.
    ///   - acceptedExitCodes: Exit codes that are a normal answer (e.g. `[0, 1]` for `config --get`); the log
    ///     doesn't show them as failures.
    ///   - onOutput: Called with output as it arrives.
    public func run(
        _ arguments: [String], in directory: URL, action: ActionContext, timeout: Timeout = .automatic,
        environment: [String: String] = [:], acceptedExitCodes: Set<Int32> = [0],
        onOutput: (@Sendable (OutputChunk) -> Void)? = nil
    ) async throws(GitRunnerError) -> CommandResult {
        let commandClass = CommandClassifier.classify(arguments).commandClass
        if commandClass == .historyOrRemote {
            let refused = await RecordedExecution.notRun(
                arguments: arguments, executable: installation.executable, displayExecutable: installation.displayName,
                directory: directory, repository: Self.repositoryLabel(arguments: arguments, directory: directory),
                commandClass: commandClass,
                status: .refused("Changes history or a remote, so it only runs from a plan you approve."),
                action: action
            )
            throw .requiresApprovedPlan(commandLine: refused.record.commandLine)
        }
        return await execute(arguments, in: directory, commandClass: commandClass, action: action, timeout: timeout,
                             extraEnvironment: environment, acceptedExitCodes: acceptedExitCodes, onOutput: onOutput)
    }

    /// Runs one step of an approved plan from the plan's project root. Any command class is allowed here.
    public func run(
        _ step: PlanStep, of plan: ApprovedPlan, action: ActionContext, timeout: Timeout = .automatic,
        environment: [String: String] = [:], onOutput: (@Sendable (OutputChunk) -> Void)? = nil
    ) async throws(GitRunnerError) -> CommandResult {
        guard plan.contains(step) else { throw .stepNotInApprovedPlan }
        if let tool = step.tool {
            return await executeTool(tool, step: step, projectRoot: plan.plan.projectRoot, action: action, timeout: timeout,
                                     onOutput: onOutput)
        }
        return await execute(step.gitArguments, in: plan.plan.projectRoot, commandClass: step.classification.commandClass,
                             action: action, timeout: timeout,
                             extraEnvironment: step.environment.merging(environment) { _, new in new }, acceptedExitCodes: [0],
                             onOutput: onOutput)
    }

    /// Where `program` is on the login shell's PATH (the PATH git and plan tools get), or nil.
    public nonisolated func findTool(_ program: String) -> URL? {
        ExecutableSearch.find(program, path: installation.environment["PATH"])
    }

    /// The only commands `runNetworkTool` runs: program plus the first arguments. They read and never write.
    public static let networkToolAllowList: [[String]] = [["gh", "pr", "list"], ["gh", "pr", "view"]]

    /// Runs a program other than git that only reads from a remote service (`gh pr list`): no shell, the login shell's
    /// environment, recorded like a git command of class `network`. Anything not on `networkToolAllowList` is refused
    /// (and recorded), so nothing that writes to a service can run outside a plan.
    public func runNetworkTool(
        _ tool: ToolCommand, in directory: URL, repository: String, action: ActionContext,
        environment: [String: String] = [:], timeout: Duration? = .seconds(60), acceptedExitCodes: Set<Int32> = [0]
    ) async -> CommandResult {
        let words = [tool.program] + tool.arguments
        guard Self.networkToolAllowList.contains(where: { words.starts(with: $0) }) else {
            return await RecordedExecution.notRun(
                arguments: tool.arguments, executable: URL(filePath: tool.program), displayExecutable: tool.program,
                directory: directory, repository: repository, commandClass: .historyOrRemote,
                status: .refused("Not one of the read-only commands GitFuse runs directly."), action: action
            )
        }
        guard let executable = findTool(tool.program),
              FileManager.default.isExecutableFile(atPath: executable.path)
        else {
            return await RecordedExecution.notRun(
                arguments: tool.arguments, executable: URL(filePath: tool.program), displayExecutable: tool.program,
                directory: directory, repository: repository, commandClass: .network,
                status: .failedToLaunch("\(tool.program) wasn't found on your login shell's PATH (\(installation.environment["PATH"] ?? "empty"))."), action: action
            )
        }
        guard await limiter.acquire() else {
            return await RecordedExecution.notRun(
                arguments: tool.arguments, executable: executable, displayExecutable: tool.program, directory: directory,
                repository: repository, commandClass: .network, status: .cancelled, action: action
            )
        }
        let spec = ProcessSpec(executable: executable, arguments: tool.arguments, directory: directory,
                               environment: installation.environment.merging(environment) { _, new in new },
                               timeout: timeout, terminationGrace: terminationGrace)
        let result = await RecordedExecution.run(
            spec, displayExecutable: tool.program, repository: repository, commandClass: .network,
            environment: environment, action: action, acceptedExitCodes: acceptedExitCodes
        )
        await limiter.release()
        return result
    }

    /// `["-C", repository] + arguments`, or just `arguments` for the root repository (empty path).
    public nonisolated static func arguments(inRepository repository: String, _ arguments: [String]) -> [String] {
        repository.isEmpty ? arguments : ["-C", repository] + arguments
    }

    /// Variables GitFuse sets for a command of this class (shown in the record's details).
    public nonisolated static func standardEnvironment(for commandClass: CommandClass) -> [String: String] {
        var environment = ["GIT_TERMINAL_PROMPT": "0", "GIT_EDITOR": "false"]
        if commandClass == .readOnly { environment["GIT_OPTIONAL_LOCKS"] = "0" }
        return environment
    }

    // MARK: - Private

    private func execute(
        _ arguments: [String], in directory: URL, commandClass: CommandClass, action: ActionContext, timeout: Timeout,
        extraEnvironment: [String: String], acceptedExitCodes: Set<Int32>, onOutput: (@Sendable (OutputChunk) -> Void)?
    ) async -> CommandResult {
        let repository = Self.repositoryLabel(arguments: arguments, directory: directory)
        guard await limiter.acquire() else {
            return await RecordedExecution.notRun(
                arguments: arguments, executable: installation.executable, displayExecutable: installation.displayName,
                directory: directory, repository: repository, commandClass: commandClass, status: .cancelled,
                action: action
            )
        }
        let standard = Self.standardEnvironment(for: commandClass)
        let processEnvironment = installation.environment
            .merging(standard) { _, new in new }
            .merging(extraEnvironment) { _, new in new }
        let spec = ProcessSpec(
            executable: installation.executable, arguments: arguments, directory: directory,
            environment: processEnvironment, timeout: timeout.resolved(for: commandClass),
            terminationGrace: terminationGrace
        )
        let result = await RecordedExecution.run(
            spec, displayExecutable: installation.displayName, repository: repository, commandClass: commandClass,
            environment: standard, commandEnvironment: extraEnvironment, action: action,
            acceptedExitCodes: acceptedExitCodes, onOutput: onOutput
        )
        await limiter.release()
        return result
    }

    /// A plan's tool step (e.g. `flutter pub get`): the program is looked up on the login shell's PATH (the same
    /// environment git gets, so Homebrew and FVM tools are found), run without a shell in the repository's folder,
    /// and recorded like a git command.
    private func executeTool(
        _ tool: ToolCommand, step: PlanStep, projectRoot: URL, action: ActionContext, timeout: Timeout,
        onOutput: (@Sendable (OutputChunk) -> Void)?
    ) async -> CommandResult {
        let directory = step.repository.isEmpty ? projectRoot : projectRoot.appending(path: step.repository)
        let path = installation.environment["PATH"]
        let executable = tool.program.contains("/") ? URL(filePath: tool.program) : ExecutableSearch.find(tool.program, path: path)
        guard let executable, FileManager.default.isExecutableFile(atPath: executable.path) else {
            return await RecordedExecution.notRun(
                arguments: tool.arguments, executable: URL(filePath: tool.program), displayExecutable: tool.program,
                directory: directory, repository: step.repository.isEmpty ? projectRoot.lastPathComponent : step.repository,
                commandClass: nil,
                status: .failedToLaunch("\(tool.program) wasn't found on your login shell's PATH (\(path ?? "empty")). "
                    + "Change the command in Project Settings, e.g. to its full path."),
                action: action
            )
        }
        guard await limiter.acquire() else {
            return await RecordedExecution.notRun(
                arguments: tool.arguments, executable: executable, displayExecutable: tool.program, directory: directory,
                repository: step.repository.isEmpty ? projectRoot.lastPathComponent : step.repository, commandClass: nil,
                status: .cancelled, action: action
            )
        }
        let spec = ProcessSpec(executable: executable, arguments: tool.arguments, directory: directory,
                               environment: installation.environment, timeout: timeout.resolved(for: .historyOrRemote),
                               terminationGrace: terminationGrace)
        let result = await RecordedExecution.run(
            spec, displayExecutable: tool.program,
            repository: step.repository.isEmpty ? projectRoot.lastPathComponent : step.repository,
            commandClass: nil, environment: [:], action: action, onOutput: onOutput
        )
        await limiter.release()
        return result
    }

    /// `libs/core` for `git -C libs/core …`, otherwise the working directory's name.
    static func repositoryLabel(arguments: [String], directory: URL) -> String {
        var label: String?
        var index = arguments.startIndex
        while index < arguments.endIndex, arguments[index].hasPrefix("-") {
            let token = arguments[index]
            if token == "-C", index + 1 < arguments.endIndex {
                label = arguments[index + 1]
                index += 2
            } else if ["-c", "--git-dir", "--work-tree", "--namespace", "--config-env", "--super-prefix"].contains(token) {
                index += 2
            } else {
                index += 1
            }
        }
        if let label {
            return label.hasPrefix("/") ? URL(filePath: label).lastPathComponent : label
        }
        return directory.lastPathComponent
    }
}

public enum GitRunnerError: Error, Sendable, Equatable {
    /// A `historyOrRemote` command was run outside an approved plan. It was recorded as refused and not run.
    case requiresApprovedPlan(commandLine: String)
    /// The step isn't part of the approved plan it was run with (e.g. its arguments changed after approval).
    case stepNotInApprovedPlan
}
