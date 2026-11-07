import Foundation

/// How GitFuse's built-in terminal starts the owner's shell: the account's login shell (from the user database, else
/// `$SHELL`, else zsh), started as a login shell (`-zsh` as its name, like Terminal does), with the login shell's
/// environment GitFuse resolved at startup plus what a colour terminal needs, in the chosen repository's folder.
public struct TerminalLaunch: Equatable, Sendable {
    public var shell: String
    /// argv[0]: the shell's name with a leading `-`, which makes it a login shell (reads ~/.zprofile, ~/.zshrc…).
    public var execName: String
    /// "KEY=VALUE" entries.
    public var environment: [String]
    public var directory: String

    /// - Parameters:
    ///   - loginEnvironment: The environment GitFuse resolved from the login shell (PATH with Homebrew, FVM…).
    ///   - accountShell: The shell from the user database; nil to look it up.
    public static func make(loginEnvironment: [String: String], directory: URL,
                            accountShell: String? = TerminalLaunch.accountShell()) -> TerminalLaunch {
        let candidates = [accountShell, loginEnvironment["SHELL"], "/bin/zsh"].compactMap { $0 }
        let shell = candidates.first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/bin/zsh"
        var environment = loginEnvironment
        environment["SHELL"] = shell
        environment["TERM"] = "xterm-256color"
        environment["COLORTERM"] = "truecolor"
        environment["TERM_PROGRAM"] = "GitFuse"
        if environment["LANG"] == nil { environment["LANG"] = "en_US.UTF-8" }
        // Variables that only describe GitFuse's own process, not a shell the owner types into.
        for key in ["PWD", "OLDPWD", "SHLVL", "_", "TERM_SESSION_ID", "__CFBundleIdentifier", "XPC_SERVICE_NAME"] {
            environment[key] = nil
        }
        environment["PWD"] = directory.path
        return TerminalLaunch(
            shell: shell,
            execName: "-" + URL(filePath: shell).lastPathComponent,
            environment: environment.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" },
            directory: directory.path
        )
    }

    /// The login shell of the account running GitFuse (`dscl . -read ~ UserShell`, via getpwuid).
    public static func accountShell() -> String? {
        guard let entry = getpwuid(getuid()), let shell = entry.pointee.pw_shell else { return nil }
        let path = String(cString: shell)
        return path.isEmpty ? nil : path
    }
}
