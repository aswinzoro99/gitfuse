import Foundation
import Synchronization
import Testing
@testable import GitFuseCore

@Suite struct GitRunnerTests {
    let sink = RecordingSink()

    // MARK: Real git on fixtures

    @Test func runsReadOnlyCommandAndRecordsIt() async throws {
        let repo = try await Fixtures.androidApp
        let runner = GitRunner(installation: testInstallation())

        let result = try await runner.run(["rev-parse", "--show-toplevel"], in: repo, action: sink.context("Open project"))

        #expect(result.succeeded)
        #expect(result.trimmedStdout == repo.path)
        let records = await sink.records
        let updates = await sink.updates
        #expect(records.count == 1)
        #expect(updates.count == 2)
        #expect(updates.first?.status == .running)
        let record = try #require(records.first)
        #expect(record.commandLine == "git rev-parse --show-toplevel")
        #expect(record.directory == repo.path)
        #expect(record.repository == "android-app")
        #expect(record.commandClass == .readOnly)
        #expect(record.action.title == "Open project")
        #expect(record.status == .exited(0))
        #expect(record.stdout.text == repo.path + "\n")
        #expect((record.duration ?? -1) >= 0)
        #expect(record.environment == ["GIT_TERMINAL_PROMPT": "0", "GIT_EDITOR": "false", "GIT_OPTIONAL_LOCKS": "0"])
    }

    @Test func runsInSubmoduleWithDashC() async throws {
        let repo = try await Fixtures.androidApp
        let runner = GitRunner(installation: testInstallation())

        let arguments = GitRunner.arguments(inRepository: "libs/core", ["rev-parse", "--abbrev-ref", "HEAD"])
        let result = try await runner.run(arguments, in: repo, action: sink.context())

        #expect(result.trimmedStdout == "feature/login")
        #expect(result.record.repository == "libs/core")
        #expect(result.record.commandLine == "git -C libs/core rev-parse --abbrev-ref HEAD")
    }

    @Test func reportsNonZeroExitWithoutThrowing() async throws {
        let repo = try await Fixtures.androidApp
        let runner = GitRunner(installation: testInstallation())

        let result = try await runner.run(["rev-parse", "--verify", "refs/heads/does-not-exist"], in: repo, action: sink.context())

        #expect(!result.succeeded)
        #expect(result.exitCode == 128)
        #expect(!result.stderrText.isEmpty)
        #expect(result.record.stderr.text == result.stderrText)
        #expect(throws: CommandFailure.self) { try result.requireSuccess() }
    }

    @Test func refusesHistoryCommandsOutsideAPlan() async throws {
        let repo = try await Fixtures.androidApp
        let runner = GitRunner(installation: testInstallation())
        let headBefore = try rawGit(["rev-parse", "HEAD"], in: repo)

        await #expect(throws: GitRunnerError.requiresApprovedPlan(commandLine: "git commit --allow-empty -m 'Should not run'")) {
            try await runner.run(["commit", "--allow-empty", "-m", "Should not run"], in: repo, action: sink.context())
        }

        #expect(try rawGit(["rev-parse", "HEAD"], in: repo) == headBefore)
        let record = try #require(await sink.records.first)
        #expect(record.commandClass == .historyOrRemote)
        guard case .refused = record.status else {
            Issue.record("expected a refused record, got \(record.status)")
            return
        }
    }

    @Test func runsHistoryCommandsFromAnApprovedPlan() async throws {
        let folder = try TemporaryDirectory()
        let runner = GitRunner(installation: testInstallation())
        let step = PlanStep(repository: "", arguments: ["init", "-q", "-b", "main"], explanation: "Create a repository")
        let approved = try Plan(title: "New repository", projectRoot: folder.path, steps: [step]).approve()

        let result = try await runner.run(step, of: approved, action: sink.context("New repository"))

        #expect(result.succeeded)
        #expect(result.record.commandClass == .historyOrRemote)
        #expect(result.record.environment["GIT_OPTIONAL_LOCKS"] == nil)
        #expect(FileManager.default.fileExists(atPath: folder.path.appending(path: ".git/HEAD").path))

        var tampered = step
        tampered.arguments = ["init", "--bare"]
        await #expect(throws: GitRunnerError.stepNotInApprovedPlan) {
            try await runner.run(tampered, of: approved, action: sink.context())
        }
    }

    @Test func failsToLaunchInAMissingFolder() async throws {
        let runner = GitRunner(installation: testInstallation())
        let result = try await runner.run(["status"], in: URL(filePath: "/nonexistent/gitfuse"), action: sink.context())
        guard case .failedToLaunch = result.status else {
            Issue.record("expected failedToLaunch, got \(result.status)")
            return
        }
        #expect(await sink.records.count == 1)
    }

    // MARK: Fake git for timing behaviour
    //
    // The fake commands sleep 30 s, so finishing well under that proves the timeout / cancel / kill worked. The bounds
    // are generous because a full parallel run (fixture builds, synchronous helpers) can delay timers by seconds.
    private static let bound: Duration = .seconds(20)

    @Test func timesOut() async throws {
        let folder = try TemporaryDirectory()
        let runner = GitRunner(installation: testInstallation(executable: try makeFakeGit(in: folder.path)))
        let started = ContinuousClock.now

        let result = try await runner.run(["status", "sleep"], in: folder.path, action: sink.context(), timeout: .after(.milliseconds(300)))

        #expect(result.status == .timedOut)
        #expect(!result.record.forceKilled)
        #expect(started.duration(to: .now) < Self.bound)
    }

    @Test func killsAProcessThatIgnoresSIGTERM() async throws {
        let folder = try TemporaryDirectory()
        let runner = GitRunner(installation: testInstallation(executable: try makeFakeGit(in: folder.path)),
                               terminationGrace: .milliseconds(300))
        let action = sink.context()
        // Stop only after the script has installed its SIGTERM trap (it prints "ready"), however slow the machine is.
        let (ready, readyContinuation) = AsyncStream<Void>.makeStream()
        let started = ContinuousClock.now

        let task = Task {
            try await runner.run(["status", "ignore-term"], in: folder.path, action: action) { _ in
                readyContinuation.yield()
            }
        }
        for await _ in ready { break }
        task.cancel()
        let result = try await task.value

        #expect(result.status == .cancelled)
        #expect(result.record.forceKilled)
        #expect(result.record.note?.contains("lock file") == true)
        #expect(started.duration(to: .now) < Self.bound)
    }

    @Test func cancelsARunningCommand() async throws {
        let folder = try TemporaryDirectory()
        let runner = GitRunner(installation: testInstallation(executable: try makeFakeGit(in: folder.path)))
        let action = sink.context()
        let started = ContinuousClock.now

        let task = Task { try await runner.run(["status", "sleep"], in: folder.path, action: action) }
        try await Task.sleep(for: .milliseconds(300))
        task.cancel()
        let result = try await task.value

        #expect(result.status == .cancelled)
        #expect(started.duration(to: .now) < Self.bound)
        #expect(await sink.records.first?.status == .cancelled)
    }

    @Test func doesNotStartWhenAlreadyCancelled() async throws {
        let folder = try TemporaryDirectory()
        let runner = GitRunner(installation: testInstallation(executable: try makeFakeGit(in: folder.path)))
        let action = sink.context()

        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await runner.run(["status", "sleep"], in: folder.path, action: action)
        }
        let result = try await task.value

        #expect(result.status == .cancelled)
        #expect(result.record.duration == 0)
    }

    @Test func readsLargeOutputOnBothStreamsWithoutDeadlock() async throws {
        let folder = try TemporaryDirectory()
        let runner = GitRunner(installation: testInstallation(executable: try makeFakeGit(in: folder.path)))

        let result = try await runner.run(["status", "flood"], in: folder.path, action: sink.context(), timeout: .after(.seconds(30)))

        #expect(result.succeeded)
        #expect(result.stdout.count == 10_485_760)
        #expect(result.stderr.count == 10_485_760)
        #expect(result.record.stdout.isTruncated)
        #expect(result.record.stdout.byteCount == 10_485_760)
        #expect(result.record.stdout.text.utf8.count < 300 * 1024)
    }

    @Test func streamsOutputAsItArrives() async throws {
        let folder = try TemporaryDirectory()
        let runner = GitRunner(installation: testInstallation(executable: try makeFakeGit(in: folder.path)))
        let chunks = Mutex<[Data]>([])

        let result = try await runner.run(["status", "stream"], in: folder.path, action: sink.context()) { chunk in
            if chunk.stream == .stdout { chunks.withLock { $0.append(chunk.data) } }
        }

        let streamed = chunks.withLock { $0 }
        #expect(streamed.count >= 2, "output should arrive in several pieces, not all at the end")
        #expect(streamed.reduce(Data(), +) == result.stdout)
        #expect(result.stdoutText == "line 1\nline 2\nline 3\n")
    }

    @Test func setsGitEnvironmentPerCommandClass() async throws {
        let folder = try TemporaryDirectory()
        let installation = testInstallation(
            executable: try makeFakeGit(in: folder.path),
            extraEnvironment: ["GIT_DIR": "/bogus/.git", "GIT_WORK_TREE": "/bogus", "GIT_OPTIONAL_LOCKS": "1"]
        )
        let runner = GitRunner(installation: installation)

        let readOnly = try await runner.run(["status", "env"], in: folder.path, action: sink.context())
        let indexOnly = try await runner.run(["add", "env"], in: folder.path, action: sink.context())
        let extra = try await runner.run(["status", "env"], in: folder.path, action: sink.context(), environment: ["GIT_TRACE": "1"])

        let readOnlyEnv = Set(readOnly.stdoutText.split(separator: "\n").map(String.init))
        #expect(readOnlyEnv.contains("GIT_TERMINAL_PROMPT=0"))
        #expect(readOnlyEnv.contains("GIT_EDITOR=false"))
        #expect(readOnlyEnv.contains("GIT_OPTIONAL_LOCKS=0"))
        #expect(!readOnlyEnv.contains { $0.hasPrefix("GIT_DIR=") || $0.hasPrefix("GIT_WORK_TREE=") })

        let indexEnv = Set(indexOnly.stdoutText.split(separator: "\n").map(String.init))
        #expect(indexEnv.contains("GIT_TERMINAL_PROMPT=0"))
        #expect(!indexEnv.contains { $0.hasPrefix("GIT_OPTIONAL_LOCKS=") })

        #expect(extra.stdoutText.contains("GIT_TRACE=1"))
        #expect(extra.record.commandLine.hasPrefix("GIT_TRACE=1 "))
    }

    @Test func limitsConcurrentProcesses() async throws {
        let folder = try TemporaryDirectory()
        let runner = GitRunner(installation: testInstallation(executable: try makeFakeGit(in: folder.path)),
                               maxConcurrentProcesses: 1)
        let action = sink.context()
        let started = ContinuousClock.now

        async let first = runner.run(["status", "nap"], in: folder.path, action: action)
        async let second = runner.run(["status", "nap"], in: folder.path, action: action)
        _ = try await (first, second)

        #expect(started.duration(to: .now) >= .milliseconds(550))
    }

    @Test func labelsRepositoriesFromDashC() {
        let root = URL(filePath: "/Work/android-app")
        #expect(GitRunner.repositoryLabel(arguments: ["status"], directory: root) == "android-app")
        #expect(GitRunner.repositoryLabel(arguments: ["-C", "libs/core", "status"], directory: root) == "libs/core")
        #expect(GitRunner.repositoryLabel(arguments: ["-c", "a=b", "-C", "/x/y/icons", "log"], directory: root) == "icons")
    }
}

/// Every command's pipes are closed once it finishes. They used to leak (a retain cycle through the termination
/// handler), so a project with ~80 submodules ran out of file descriptors and git stopped launching.
@Suite struct ProcessDescriptorTests {
    private func openDescriptors() -> Int {
        (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? 0
    }

    @Test func manyCommandsLeaveNoPipesOpen() async throws {
        let runner = GitRunner(installation: testInstallation())
        let sink = RecordingSink()
        // Warm up (lazily opened files, the limiter) before counting.
        _ = try await runner.run(["--version"], in: FileManager.default.temporaryDirectory, action: sink.context())
        try await Task.sleep(for: .milliseconds(200))
        let before = openDescriptors()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<200 {
                group.addTask { _ = try? await runner.run(["--version"], in: FileManager.default.temporaryDirectory, action: sink.context()) }
            }
        }
        try await Task.sleep(for: .milliseconds(500))
        let after = openDescriptors()
        #expect(after - before < 20, "open descriptors went from \(before) to \(after)")
    }
}
