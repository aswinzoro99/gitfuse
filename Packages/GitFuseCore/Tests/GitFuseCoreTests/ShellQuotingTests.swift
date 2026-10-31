import Foundation
import Testing
@testable import GitFuseCore

@Suite struct ShellQuotingTests {
    @Test(arguments: [
        ("status", "status"),
        ("--porcelain=v2", "--porcelain=v2"),
        ("libs/design-system/icons", "libs/design-system/icons"),
        ("--format=%H%x00%s", "--format=%H%x00%s"),
        ("user@host:repo.git", "user@host:repo.git"),
        ("", "''"),
        ("Fix null session", "'Fix null session'"),
        ("it's", #"'it'\''s'"#),
        (#"say "hi""#, #"'say "hi"'"#),
        ("$HOME", "'$HOME'"),
        ("`id`", "'`id`'"),
        ("wow!", "'wow!'"),
        ("*.kt", "'*.kt'"),
        ("~/Work", "'~/Work'"),
        ("=git", "'=git'"),
        ("#tag", "'#tag'"),
        ("a^b", "'a^b'"),
        ("{a,b}", "'{a,b}'"),
        ("a;b|c&d", "'a;b|c&d'"),
        ("Résumé", "'Résumé'"),
        ("日本語 パス", "'日本語 パス'"),
        ("🚀", "'🚀'"),
        ("line 1\nline 2", #"$'line 1\nline 2'"#),
        ("tab\there", #"$'tab\there'"#),
        ("it's\nhere \\ now", #"$'it\'s\nhere \\ now'"#),
        ("bell\u{07}", #"$'bell\x07'"#),
    ])
    func quotesSingleArguments(input: String, expected: String) {
        #expect(ShellQuoting.quote(input) == expected)
    }

    @Test func buildsCommandLines() {
        #expect(
            ShellQuoting.commandLine(executable: "git", arguments: ["-C", "libs/core", "commit", "-m", "Fix null session"])
                == "git -C libs/core commit -m 'Fix null session'"
        )
        #expect(
            ShellQuoting.commandLine(
                executable: "/opt/homebrew/bin/git", arguments: ["rebase", "--continue"],
                environmentPrefix: [("GIT_EDITOR", "true")]
            ) == "GIT_EDITOR=true /opt/homebrew/bin/git rebase --continue"
        )
        #expect(ShellQuoting.commandLine(executable: "/Applications/My Tools/git", arguments: ["status"])
            == "'/Applications/My Tools/git' status")
    }

    @Test func buildsScriptsThatChangeDirectoryOnlyWhenNeeded() {
        let script = ShellQuoting.script([
            .init(directory: "/Work/android app", command: "git -C libs/core push origin main", comment: "Push in order"),
            .init(directory: "/Work/android app", command: "git push origin main", comment: "Push in order"),
            .init(directory: "/tmp", command: "git status", comment: "Other\naction"),
        ])
        #expect(script == """
            #!/bin/zsh
            set -e

            # Push in order
            cd '/Work/android app'
            git -C libs/core push origin main
            git push origin main

            # Other action
            cd /tmp
            git status

            """)
    }

    /// The real proof: hand the quoted line to zsh and bash and check they rebuild exactly the same argv.
    @Test(arguments: ["/bin/zsh", "/bin/bash"])
    func shellsReproduceTheExactArguments(shell: String) throws {
        let arguments = [
            "plain", "", "with space", "it's", #"double "quoted""#, "$HOME", "`id`", "$(id)", "wow!", "!!",
            "*.kt", "~/x", "=git", "#c", "a^b", "{a,b}", "a;b|c&d>e<f", "back\\slash", "Résumé", "日本語 パス", "🚀",
            "line 1\nline 2", "tab\there", "cr\r", "esc\u{1B}[0m", "mixed 'q' \"d\" \n end", "--format=%H%x00%s",
        ]
        let line = ShellQuoting.commandLine(executable: "printf", arguments: ["%s\\0"] + arguments)
        let shellArguments = shell.hasSuffix("zsh") ? ["-f", "-c", line] : ["--noprofile", "--norc", "-c", line]

        let process = Process()
        process.executableURL = URL(filePath: shell)
        process.arguments = shellArguments
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": "/nonexistent", "LANG": "en_US.UTF-8"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)

        var fields = data.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        #expect(fields.last == "")
        fields.removeLast()
        #expect(fields == arguments)
    }
}

@Suite struct GitVersionTests {
    @Test(arguments: [
        ("git version 2.54.0 (Apple Git-157)", GitVersion(2, 54, 0)),
        ("git version 2.56.0", GitVersion(2, 56, 0)),
        ("git version 2.39.5 (Apple Git-154)\n", GitVersion(2, 39, 5)),
        ("git version 2.45.1.windows.1", GitVersion(2, 45, 1)),
        ("git version 3.0", GitVersion(3, 0, 0)),
    ])
    func parsesVersionOutput(output: String, expected: GitVersion) {
        #expect(GitVersion(versionOutput: output) == expected)
    }

    @Test(arguments: ["", "hub version 2.14.2", "git: command not found", "git version x.y"])
    func rejectsGarbage(output: String) {
        #expect(GitVersion(versionOutput: output) == nil)
    }

    @Test func comparesNumerically() {
        #expect(GitVersion(2, 9, 0) < GitVersion(2, 38, 0))
        #expect(GitVersion(2, 38, 0) < GitVersion(2, 38, 1))
        #expect(GitVersion(2, 39, 5) >= GitVersion.minimumSupported)
        #expect(GitVersion(2, 37, 9) < GitVersion.minimumSupported)
        #expect(GitVersion(3, 0, 0) > GitVersion(2, 99, 99))
    }
}
