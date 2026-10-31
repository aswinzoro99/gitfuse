import Foundation

/// Finds the git binary GitFuse should use and checks it is new enough (CLAUDE.md → rule 5).
///
/// Default: the first `git` on the login shell's PATH (what Terminal runs). An override path from Settings wins.
/// `/usr/bin/git` is a stub that pops up the "install command line developer tools" dialog when the tools are
/// missing, so GitFuse asks `xcode-select -p` first and never runs the stub in that state.
public struct GitLocator: Sendable {
    public var overridePath: String?
    public var minimumVersion: GitVersion

    public init(overridePath: String? = nil, minimumVersion: GitVersion = .minimumSupported) {
        self.overridePath = overridePath?.isEmpty == true ? nil : overridePath
        self.minimumVersion = minimumVersion
    }

    /// Resolves the login-shell environment, then finds and checks git.
    public func locate(action: ActionContext) async -> Result<GitInstallation, GitLocatorError> {
        let resolution = await LoginShellEnvironment.resolve(action: action)
        return await locate(environment: resolution.environment, source: resolution.source, action: action)
    }

    /// Finds and checks git with an already-resolved environment.
    public func locate(
        environment: [String: String], source: EnvironmentSource, action: ActionContext
    ) async -> Result<GitInstallation, GitLocatorError> {
        let path = environment["PATH"]
        let executable: URL
        if let overridePath {
            executable = URL(filePath: (overridePath as NSString).expandingTildeInPath)
            guard FileManager.default.isExecutableFile(atPath: executable.path) else {
                return .failure(.overrideNotExecutable(executable.path))
            }
        } else {
            guard let found = ExecutableSearch.find("git", path: path) else {
                return .failure(.notFound(searchedPath: path ?? ""))
            }
            executable = found
        }

        if executable.path == "/usr/bin/git" {
            let developerDirectory = await RecordedExecution.runTool(
                URL(filePath: "/usr/bin/xcode-select"), arguments: ["-p"], environment: environment, action: action
            )
            guard developerDirectory.succeeded else { return .failure(.commandLineToolsMissing) }
        }

        // Shown as plain `git` only when typing `git` in the owner's shell runs this exact binary.
        let displayName: String =
            switch source {
            case .loginShell: ExecutableSearch.displayName(for: executable, path: path)
            case .fallback: executable.path
            }
        var installation = GitInstallation(
            executable: executable, version: GitVersion(0, 0, 0), versionText: "", displayName: displayName,
            environment: environment, environmentSource: source, isOverride: overridePath != nil
        )

        let probe = GitRunner(installation: installation)
        let versionResult: CommandResult
        do {
            versionResult = try await probe.run(["--version"], in: FileManager.default.homeDirectoryForCurrentUser,
                                                action: action, timeout: .after(.seconds(15)))
        } catch {
            return .failure(.versionUnreadable(path: executable.path, output: "\(error)"))
        }
        let versionText = versionResult.trimmedStdout
        guard versionResult.succeeded, let version = GitVersion(versionOutput: versionText) else {
            let output = versionText.isEmpty ? versionResult.stderrText : versionText
            return .failure(.versionUnreadable(path: executable.path, output: output))
        }
        guard version >= minimumVersion else {
            return .failure(.tooOld(path: executable.path, version: version, versionText: versionText, minimum: minimumVersion))
        }
        installation.version = version
        installation.versionText = versionText
        return .success(installation)
    }
}

public enum GitLocatorError: Error, Sendable, Equatable {
    /// No `git` on the login shell's PATH.
    case notFound(searchedPath: String)
    /// `/usr/bin/git` is only a stub until the Command Line Tools (or Xcode) are installed.
    case commandLineToolsMissing
    /// The git chosen in Settings doesn't exist or isn't executable.
    case overrideNotExecutable(String)
    /// `git --version` failed or printed something unexpected.
    case versionUnreadable(path: String, output: String)
    case tooOld(path: String, version: GitVersion, versionText: String, minimum: GitVersion)
}
