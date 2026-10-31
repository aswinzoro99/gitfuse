import Foundation

/// The git binary GitFuse uses, and the environment its processes get.
public struct GitInstallation: Sendable, Hashable {
    public var executable: URL
    public var version: GitVersion
    /// `git --version` output, trimmed (e.g. `git version 2.54.0 (Apple Git-157)`).
    public var versionText: String
    /// How the executable appears in displayed commands: `git` when the login shell's `git` is this binary,
    /// otherwise the full path.
    public var displayName: String
    /// The resolved login-shell environment (PATH, SSH_AUTH_SOCK, …) with repo-redirecting variables removed.
    /// May contain secrets: never persist or log it.
    public var environment: [String: String]
    public var environmentSource: EnvironmentSource
    /// Chosen by the owner instead of found on the login PATH.
    public var isOverride: Bool

    public init(
        executable: URL, version: GitVersion, versionText: String, displayName: String,
        environment: [String: String], environmentSource: EnvironmentSource, isOverride: Bool
    ) {
        self.executable = executable
        self.version = version
        self.versionText = versionText
        self.displayName = displayName
        self.environment = Self.sanitized(environment)
        self.environmentSource = environmentSource
        self.isOverride = isOverride
    }

    /// Variables that would silently point every git command at another repository or index.
    public static let repositoryRedirectingVariables: Set<String> = [
        "GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY", "GIT_ALTERNATE_OBJECT_DIRECTORIES",
        "GIT_COMMON_DIR", "GIT_NAMESPACE", "GIT_PREFIX", "GIT_INTERNAL_SUPER_PREFIX", "GIT_QUARANTINE_PATH",
    ]

    static func sanitized(_ environment: [String: String]) -> [String: String] {
        environment.filter { name, _ in
            !repositoryRedirectingVariables.contains(name) && !name.hasPrefix("DYLD_")
                && !name.hasPrefix("__XPC_") && name != "GIT_OPTIONAL_LOCKS"
        }
    }
}

public enum EnvironmentSource: Sendable, Hashable {
    /// Read from `<shell> -l -i` so `.zprofile`/`.zshrc` PATH changes apply.
    case loginShell(String)
    /// The login shell couldn't be read; GitFuse uses its own environment plus the usual tool folders.
    case fallback(reason: String)
}
