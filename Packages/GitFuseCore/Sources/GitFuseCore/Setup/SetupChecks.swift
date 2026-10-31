import Foundation

/// The read-only checks on the first-launch screen: commit identity, SSH key, git-lfs.
/// (git itself is checked by `GitLocator`.)
public struct SetupReport: Hashable, Sendable {
    public var identity: IdentityCheck
    public var ssh: SSHCheck
    public var lfs: LFSCheck
}

public struct IdentityCheck: Hashable, Sendable {
    /// Global `user.name`; nil when not set globally (it may still be set per repository via includeIf).
    public var name: String?
    public var email: String?

    public var isComplete: Bool { name != nil && email != nil }
}

public struct SSHCheck: Hashable, Sendable {
    /// Private keys in ~/.ssh that have a matching `.pub`, shown with `~` (e.g. `~/.ssh/id_ed25519`).
    public var keyFiles: [String]
    public var agent: AgentState

    public enum AgentState: Hashable, Sendable {
        /// `ssh-add -l` exit 0.
        case keysLoaded
        /// Agent running, no keys yet (exit 1). Normal on macOS: keys from the Keychain load on first use.
        case noKeysLoaded
        /// No agent reachable (exit 2).
        case notRunning
        case unknown
    }
}

public enum LFSCheck: Hashable, Sendable {
    /// `git lfs version` output.
    case installed(String)
    case notInstalled
}

public enum SetupChecks {
    public static func run(
        runner: GitRunner, action: ActionContext,
        sshDirectory: URL = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".ssh")
    ) async -> SetupReport {
        let home = FileManager.default.homeDirectoryForCurrentUser
        async let name = globalConfig("user.name", runner: runner, home: home, action: action)
        async let email = globalConfig("user.email", runner: runner, home: home, action: action)
        async let lfs = lfsCheck(runner: runner, home: home, action: action)
        async let agent = agentState(environment: runner.installation.environment, action: action)
        let keys = keyFiles(in: sshDirectory)
        return await SetupReport(
            identity: IdentityCheck(name: name, email: email),
            ssh: SSHCheck(keyFiles: keys, agent: agent),
            lfs: lfs
        )
    }

    static func keyFiles(in directory: URL) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names
            .filter { $0.hasSuffix(".pub") && names.contains(String($0.dropLast(4))) }
            .map { FilePaths.abbreviatingHome(directory.appending(path: String($0.dropLast(4))).path) }
            .sorted { lhs, rhs in
                // id_ed25519 first, like ssh's default order prefers modern keys.
                let rank = { (path: String) in path.hasSuffix("id_ed25519") ? 0 : path.contains("/id_") ? 1 : 2 }
                return (rank(lhs), lhs) < (rank(rhs), rhs)
            }
    }

    private static func globalConfig(_ key: String, runner: GitRunner, home: URL, action: ActionContext) async -> String? {
        // Exit 1 = not set.
        guard let result = try? await runner.run(["config", "--global", "--get", key], in: home, action: action,
                                                 acceptedExitCodes: [0, 1]),
              result.succeeded
        else { return nil }
        return result.trimmedStdout.nilIfEmpty
    }

    private static func lfsCheck(runner: GitRunner, home: URL, action: ActionContext) async -> LFSCheck {
        // Exit 1 = "'lfs' is not a git command".
        guard let result = try? await runner.run(["lfs", "version"], in: home, action: action, acceptedExitCodes: [0, 1]),
              result.succeeded
        else { return .notInstalled }
        return .installed(result.trimmedStdout)
    }

    private static func agentState(environment: [String: String], action: ActionContext) async -> SSHCheck.AgentState {
        let sshAdd = URL(filePath: "/usr/bin/ssh-add")
        guard FileManager.default.isExecutableFile(atPath: sshAdd.path) else { return .unknown }
        let result = await RecordedExecution.runTool(sshAdd, arguments: ["-l"], environment: environment,
                                                     timeout: .seconds(10), action: action, acceptedExitCodes: [0, 1, 2])
        return switch result.exitCode {
        case 0: .keysLoaded
        case 1: .noKeysLoaded
        case 2: .notRunning
        default: .unknown
        }
    }
}

/// Fixes the owner can start from the setup screen. Each runs as a recorded command.
public enum SetupActions {
    /// Opens Apple's installer for the Command Line Tools (`xcode-select --install`). Exit 1 means already installed.
    public static func installCommandLineTools(action: ActionContext) async -> CommandResult {
        await RecordedExecution.runTool(
            URL(filePath: "/usr/bin/xcode-select"), arguments: ["--install"],
            environment: ProcessInfo.processInfo.environment, action: action, acceptedExitCodes: [0, 1]
        )
    }
}
