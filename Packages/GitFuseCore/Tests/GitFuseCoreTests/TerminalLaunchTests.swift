import Foundation
import Testing
@testable import GitFuseCore

@Suite struct TerminalLaunchTests {
    @Test func startsTheAccountShellAsALoginShellWithAColourTerminal() {
        let launch = TerminalLaunch.make(
            loginEnvironment: ["PATH": "/opt/homebrew/bin:/usr/bin:/bin", "HOME": "/Users/me", "SHELL": "/bin/bash",
                               "SHLVL": "2", "PWD": "/", "LANG": "de_DE.UTF-8"],
            directory: URL(filePath: "/tmp/app/packages/fia"), accountShell: "/bin/zsh")
        #expect(launch.shell == "/bin/zsh")
        #expect(launch.execName == "-zsh")
        #expect(launch.directory == "/tmp/app/packages/fia")
        #expect(launch.environment.contains("PATH=/opt/homebrew/bin:/usr/bin:/bin"))
        #expect(launch.environment.contains("TERM=xterm-256color"))
        #expect(launch.environment.contains("TERM_PROGRAM=GitFuse"))
        #expect(launch.environment.contains("SHELL=/bin/zsh"))
        #expect(launch.environment.contains("LANG=de_DE.UTF-8"))
        #expect(launch.environment.contains("PWD=/tmp/app/packages/fia"))
        #expect(!launch.environment.contains { $0.hasPrefix("SHLVL=") })
    }

    @Test func fallsBackWhenTheAccountShellIsMissing() {
        let launch = TerminalLaunch.make(loginEnvironment: ["SHELL": "/bin/bash"], directory: URL(filePath: "/tmp"),
                                         accountShell: "/no/such/shell")
        #expect(launch.shell == "/bin/bash")
        #expect(launch.execName == "-bash")
        #expect(launch.environment.contains("LANG=en_US.UTF-8"))
    }
}
