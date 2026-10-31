import Foundation

/// Reads the owner's login-shell environment, so a Finder-launched GitFuse sees the same PATH (Homebrew, git-lfs,
/// hook tools) as Terminal.
///
/// Runs `<shell> -l -i -c '…'` (login + interactive, so `.zprofile` and `.zshrc` both apply) and reads `env -0`
/// between two markers, ignoring anything the rc files print. The output is the whole environment and often holds
/// tokens, so its record keeps only a variable count, never the output.
public enum LoginShellEnvironment {
    public struct Resolution: Sendable {
        public var environment: [String: String]
        public var source: EnvironmentSource
    }

    /// Variables that describe the throwaway shell itself, not the owner's environment.
    static let shellSessionVariables: Set<String> = ["_", "SHLVL", "PWD", "OLDPWD"]

    /// Folders added to PATH when the login shell can't be read.
    static let fallbackPathFolders = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]

    public static func resolve(
        shell: String? = nil,
        baseEnvironment: [String: String] = ProcessInfo.processInfo.environment,
        timeout: Duration = .seconds(10),
        action: ActionContext
    ) async -> Resolution {
        let shell = shell ?? userShell()
        var failures: [String] = []
        for flags in [["-l", "-i"], ["-l"]] {
            switch await read(shell: shell, flags: flags, baseEnvironment: baseEnvironment, timeout: timeout, action: action) {
            case .success(let environment):
                return Resolution(environment: environment, source: .loginShell(shell))
            case .failure(let reason):
                failures.append("\(shell) \(flags.joined(separator: " ")): \(reason)")
            }
        }
        return Resolution(
            environment: fallback(from: baseEnvironment),
            source: .fallback(reason: failures.joined(separator: "; "))
        )
    }

    /// The login shell from the user database (reliable even when SHELL isn't set for GUI apps).
    public static func userShell() -> String {
        if let entry = getpwuid(getuid()), let shell = entry.pointee.pw_shell {
            let path = String(cString: shell)
            if !path.isEmpty { return path }
        }
        return ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
    }

    static func fallback(from base: [String: String]) -> [String: String] {
        var environment = base
        var folders = (base["PATH"] ?? "").split(separator: ":").map(String.init)
        for folder in fallbackPathFolders where !folders.contains(folder) {
            folders.append(folder)
        }
        environment["PATH"] = folders.joined(separator: ":")
        return environment
    }

    /// Extracts the variables printed by `env -0` between two copies of `marker`.
    static func parse(_ output: Data, marker: String) -> [String: String]? {
        let markerData = Data(marker.utf8)
        guard let start = output.range(of: markerData),
              let end = output.range(of: markerData, options: .backwards, in: start.upperBound..<output.endIndex)
        else { return nil }
        var environment: [String: String] = [:]
        for entry in output[start.upperBound..<end.lowerBound].split(separator: 0) {
            let text = String(decoding: entry, as: UTF8.self)
            guard let equals = text.firstIndex(of: "="), equals != text.startIndex else { continue }
            let name = String(text[..<equals])
            guard !shellSessionVariables.contains(name) else { continue }
            environment[name] = String(text[text.index(after: equals)...])
        }
        return environment.isEmpty ? nil : environment
    }

    private static func read(
        shell: String, flags: [String], baseEnvironment: [String: String], timeout: Duration, action: ActionContext
    ) async -> Result<[String: String], ReadFailure> {
        let marker = "__GITFUSE_ENV_\(UUID().uuidString.prefix(8))__"
        let script = "printf %s \(marker); /usr/bin/env -0; printf %s \(marker)"
        let result = await RecordedExecution.runTool(
            URL(filePath: shell), arguments: flags + ["-c", script], environment: baseEnvironment,
            displayName: shell, timeout: timeout, action: action,
            redactOutput: { stdout in
                let count = parse(stdout, marker: marker)?.count ?? 0
                return "Output not kept: it is your shell environment (\(count) variables read). GitFuse passes it to git so PATH, hooks and git-lfs work."
            }
        )
        guard result.succeeded else { return .failure(ReadFailure(description: "\(result.status)")) }
        guard let environment = parse(result.stdout, marker: marker), environment["PATH"] != nil else {
            return .failure(ReadFailure(description: "no environment in output"))
        }
        return .success(environment)
    }

    private struct ReadFailure: Error, CustomStringConvertible {
        var description: String
    }
}
