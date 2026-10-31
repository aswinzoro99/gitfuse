import Foundation
import Testing
@testable import GitFuseCore

@Suite struct LoginShellEnvironmentTests {
    let sink = RecordingSink()

    @Test func parsesEnvironmentBetweenMarkers() {
        var output = Data("Last login: today\nWelcome to oh-my-zsh\n__M__".utf8)
        output.append(Data("PATH=/opt/homebrew/bin:/usr/bin\0MULTI=line 1\nline 2\0EMPTY=\0SHLVL=2\0_=/usr/bin/env\0".utf8))
        output.append(Data("__M__trailing junk".utf8))

        let environment = LoginShellEnvironment.parse(output, marker: "__M__")

        #expect(environment == ["PATH": "/opt/homebrew/bin:/usr/bin", "MULTI": "line 1\nline 2", "EMPTY": ""])
        #expect(LoginShellEnvironment.parse(Data("no markers".utf8), marker: "__M__") == nil)
    }

    @Test func readsAShellsEnvironmentAndNeverKeepsTheOutput() async throws {
        let folder = try TemporaryDirectory()
        let shell = folder.path.appending(path: "fake-shell")
        // Prints noise like a chatty .zshrc, sets a variable, then runs the -c script it was given ($4).
        try "#!/bin/sh\necho 'Welcome!'\nexport FROM_RC=yes\nexec /bin/sh -c \"$4\"\n"
            .write(to: shell, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shell.path)

        let resolution = await LoginShellEnvironment.resolve(
            shell: shell.path, baseEnvironment: ["PATH": "/usr/bin:/bin", "SECRET_TOKEN": "abc123"], action: sink.context()
        )

        #expect(resolution.source == .loginShell(shell.path))
        #expect(resolution.environment["FROM_RC"] == "yes")
        #expect(resolution.environment["SECRET_TOKEN"] == "abc123")
        let record = try #require(await sink.records.first)
        #expect(record.arguments.prefix(3) == ["-l", "-i", "-c"])
        #expect(record.stdout.text.isEmpty)
        #expect(record.note?.contains("variables read") == true)
        let encoded = String(decoding: try JSONEncoder().encode(record), as: UTF8.self)
        #expect(!encoded.contains("abc123"))
    }

    @Test func fallsBackWhenTheShellHangs() async throws {
        let folder = try TemporaryDirectory()
        let shell = folder.path.appending(path: "hanging-shell")
        try "#!/bin/sh\nexec sleep 30\n".write(to: shell, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shell.path)

        let resolution = await LoginShellEnvironment.resolve(
            shell: shell.path, baseEnvironment: ["PATH": "/usr/bin:/bin"], timeout: .milliseconds(300),
            action: sink.context()
        )

        guard case .fallback = resolution.source else {
            Issue.record("expected fallback, got \(resolution.source)")
            return
        }
        #expect(resolution.environment["PATH"] == "/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin:/usr/sbin:/sbin")
        #expect(await sink.records.count == 2)  // tried `-l -i`, then `-l`
    }

    /// Smoke test against the owner's real login shell (read-only: it only prints the environment).
    @Test func readsTheRealLoginShell() async throws {
        let resolution = await LoginShellEnvironment.resolve(action: sink.context())
        #expect(resolution.source == .loginShell(LoginShellEnvironment.userShell()))
        #expect(resolution.environment["PATH"]?.contains("/usr/bin") == true)
    }
}

@Suite struct GitLocatorTests {
    let sink = RecordingSink()

    private func fakeGit(in folder: URL, printing version: String) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let git = folder.appending(path: "git")
        try "#!/bin/sh\necho '\(version)'\n".write(to: git, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: git.path)
        return git
    }

    private func locate(_ locator: GitLocator = GitLocator(), path: String) async -> Result<GitInstallation, GitLocatorError> {
        await locator.locate(environment: ["PATH": path, "HOME": NSHomeDirectory()], source: .loginShell("/bin/zsh"),
                             action: sink.context())
    }

    @Test func findsTheFirstGitOnPATH() async throws {
        let folder = try TemporaryDirectory()
        let first = try fakeGit(in: folder.path.appending(path: "a"), printing: "git version 2.45.2 (Fake)")
        _ = try fakeGit(in: folder.path.appending(path: "b"), printing: "git version 2.50.0")

        let installation = try await locate(path: "\(folder.path.path)/a:\(folder.path.path)/b:/usr/bin").get()

        #expect(installation.executable == first)
        #expect(installation.version == GitVersion(2, 45, 2))
        #expect(installation.versionText == "git version 2.45.2 (Fake)")
        #expect(installation.displayName == "git")
        #expect(!installation.isOverride)
        #expect(await sink.records.last?.commandLine == "git --version")
    }

    @Test func rejectsGitOlderThanTheMinimum() async throws {
        let folder = try TemporaryDirectory()
        let git = try fakeGit(in: folder.path, printing: "git version 2.37.1")

        let result = await locate(path: folder.path.path)

        #expect(result == .failure(.tooOld(path: git.path, version: GitVersion(2, 37, 1),
                                           versionText: "git version 2.37.1", minimum: .minimumSupported)))
    }

    @Test func reportsUnreadableVersions() async throws {
        let folder = try TemporaryDirectory()
        let git = try fakeGit(in: folder.path, printing: "something else entirely")

        #expect(await locate(path: folder.path.path)
            == .failure(.versionUnreadable(path: git.path, output: "something else entirely")))
    }

    @Test func reportsMissingGit() async throws {
        let folder = try TemporaryDirectory()
        #expect(await locate(path: folder.path.path) == .failure(.notFound(searchedPath: folder.path.path)))
    }

    @Test func usesTheOverridePathAndShowsItInFull() async throws {
        let folder = try TemporaryDirectory()
        let custom = try fakeGit(in: folder.path.appending(path: "custom"), printing: "git version 2.56.0")

        let installation = try await locate(GitLocator(overridePath: custom.path), path: "/usr/bin:/bin").get()

        #expect(installation.executable == custom)
        #expect(installation.isOverride)
        #expect(installation.displayName == custom.path)
        #expect(await locate(GitLocator(overridePath: "/nonexistent/git"), path: "/usr/bin")
            == .failure(.overrideNotExecutable("/nonexistent/git")))
    }

    @Test func showsFullPathWhenEnvironmentIsAGuess() async throws {
        let folder = try TemporaryDirectory()
        _ = try fakeGit(in: folder.path, printing: "git version 2.45.0")

        let installation = try await GitLocator().locate(
            environment: ["PATH": folder.path.path], source: .fallback(reason: "test"), action: sink.context()
        ).get()

        #expect(installation.displayName == installation.executable.path)
    }

    /// Smoke test on the owner's Mac: the real login shell's git is found and new enough.
    @Test func locatesTheRealGit() async throws {
        let installation = try await GitLocator().locate(action: sink.context()).get()
        #expect(installation.version >= .minimumSupported)
        #expect(installation.displayName == "git")
    }
}
