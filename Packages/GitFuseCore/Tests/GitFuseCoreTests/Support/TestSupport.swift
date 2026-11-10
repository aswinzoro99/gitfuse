import Foundation
import Testing
@testable import GitFuseCore

/// Fixture repositories from `Scripts/make-fixtures.sh`, built once per test process.
///
/// Tests only run read-only git commands on these shared fixtures. Anything that writes uses its own temp folder.
enum Fixtures {
    static var root: URL {
        get async throws { try await FixtureBuilder.shared.root() }
    }

    static var androidApp: URL {
        get async throws { try await root.appending(path: "work/android-app") }
    }

    static var androidAppUninit: URL {
        get async throws { try await root.appending(path: "work/android-app-uninit") }
    }

    static var pointerLab: URL {
        get async throws { try await root.appending(path: "work/pointer-lab") }
    }

    static var remotes: URL {
        get async throws { try await root.appending(path: "remotes") }
    }

    static let repositoryRoot = URL(filePath: #filePath)
        .deletingLastPathComponent()  // Support
        .deletingLastPathComponent()  // GitFuseCoreTests
        .deletingLastPathComponent()  // Tests
        .deletingLastPathComponent()  // GitFuseCore
        .deletingLastPathComponent()  // Packages
        .deletingLastPathComponent()  // repository root
}

private actor FixtureBuilder {
    static let shared = FixtureBuilder()
    private var build: Task<URL, any Error>?

    func root() async throws -> URL {
        if build == nil {
            build = Task.detached {
                // A separate folder from the owner's manual fixtures, so tests never rebuild a repo the app has open.
                let target = FileManager.default.temporaryDirectory.appending(path: "gitfuse-test-fixtures")
                try await makeFixtures(at: target)
                return FilePaths.canonical(target)
            }
        }
        return try await build!.value
    }
}

/// Runs `Scripts/make-fixtures.sh <target>` and waits for it without holding a thread. It takes seconds, and two dozen
/// tests build fixtures at once: waiting with `waitUntilExit` held Swift's few concurrency threads and starved the
/// timing tests' timers (they then failed their bounds in the full parallel run). git's messages go to a file, not a
/// pipe, so a chatty script can't fill a pipe and stall.
func makeFixtures(at target: URL) async throws {
    let log = FileManager.default.temporaryDirectory.appending(path: "gitfuse-fixtures-\(UUID().uuidString).log")
    FileManager.default.createFile(atPath: log.path, contents: nil)
    let handle = try FileHandle(forWritingTo: log)
    defer {
        try? handle.close()
        try? FileManager.default.removeItem(at: log)
    }
    let process = Process()
    process.executableURL = URL(filePath: "/bin/bash")
    process.arguments = [Fixtures.repositoryRoot.appending(path: "Scripts/make-fixtures.sh").path, target.path]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = handle
    let status: Int32 = try await withCheckedThrowingContinuation { continuation in
        process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            continuation.resume(throwing: error)
        }
    }
    guard status == 0 else { throw FixtureError(message: (try? String(contentsOf: log, encoding: .utf8)) ?? "exit \(status)") }
}

/// A private set of fixtures (working clones and their bare remotes) for tests that push, pull or fetch.
struct FreshFixtures {
    let folder: TemporaryDirectory
    var root: URL { folder.url.appending(path: "fixtures") }
    var androidApp: URL { root.appending(path: "work/android-app") }
    var pointerLab: URL { root.appending(path: "work/pointer-lab") }
    var remotes: URL { root.appending(path: "remotes") }

    private init(folder: TemporaryDirectory) {
        self.folder = folder
    }

    /// A new private set, built without blocking a thread (see `makeFixtures`).
    static func make() async throws -> FreshFixtures {
        let folder = try TemporaryDirectory("gitfuse-fresh")
        try await makeFixtures(at: folder.url.appending(path: "fixtures"))
        return FreshFixtures(folder: folder)
    }

    /// A teammate's clone of android-app (submodules initialized), with an identity.
    func teammateClone() throws -> URL {
        let clone = folder.url.appending(path: "teammate")
        _ = try rawGit(["-c", "protocol.file.allow=always", "clone", "-q", "--recurse-submodules", "-b", "feature/login",
                        remotes.appending(path: "android-app.git").path, clone.path], in: folder.url)
        return clone
    }
}

/// git as a teammate: identity, local file transport allowed.
func teammateGit(_ arguments: [String], in directory: URL) throws -> String {
    try rawGit(["-c", "user.name=Teammate", "-c", "user.email=mate@gitfuse.invalid", "-c", "protocol.file.allow=always"]
               + arguments, in: directory)
}

struct FixtureError: Error, CustomStringConvertible {
    var message: String
    var description: String { "make-fixtures.sh failed: \(message)" }
}

/// A git installation for tests: the system git, isolated from the owner's global and system config.
func testInstallation(executable: URL = URL(filePath: "/usr/bin/git"), extraEnvironment: [String: String] = [:]) -> GitInstallation {
    var environment = [
        "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
        "HOME": FileManager.default.homeDirectoryForCurrentUser.path,
        "LANG": "en_US.UTF-8",
        "GIT_CONFIG_GLOBAL": "/dev/null",
        "GIT_CONFIG_NOSYSTEM": "1",
    ]
    environment.merge(extraEnvironment) { _, new in new }
    return GitInstallation(
        executable: executable, version: GitVersion(2, 54, 0), versionText: "git version (test)",
        displayName: executable.path == "/usr/bin/git" ? "git" : executable.path, environment: environment,
        environmentSource: .fallback(reason: "tests"), isOverride: false
    )
}

/// Collects records like a CommandLog would (upsert by id).
actor RecordingSink: CommandRecorder {
    private(set) var records: [CommandRecord] = []
    private(set) var updates: [CommandRecord] = []

    func record(_ record: CommandRecord) {
        updates.append(record)
        if let index = records.firstIndex(where: { $0.id == record.id }) {
            records[index] = record
        } else {
            records.append(record)
        }
    }

    nonisolated func context(_ title: String = "Test", background: Bool = false) -> ActionContext {
        ActionContext(ActionInfo(title: title, isBackground: background), recorder: self)
    }
}

/// A fresh, empty temporary folder, deleted when the test ends.
final class TemporaryDirectory: @unchecked Sendable {
    let url: URL

    init(_ name: String = "gitfuse-test") throws {
        let created = FileManager.default.temporaryDirectory.appending(path: "\(name)-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: created, withIntermediateDirectories: true)
        url = FilePaths.canonical(created)  // the real path, as git reports it
    }

    var path: URL { url }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }
}

/// A shell script standing in for git, for behaviour real git can't produce on demand (hanging, ignoring SIGTERM,
/// flooding output). Called as `fake-git <subcommand> <mode>`, so the classifier sees a normal subcommand.
func makeFakeGit(in directory: URL) throws -> URL {
    let script = """
        #!/bin/sh
        case "$2" in
          sleep) exec sleep 30 ;;
          nap) exec sleep 0.3 ;;
          ignore-term) trap '' TERM; echo ready; exec sleep 30 ;;
          flood) head -c 10485760 /dev/zero | tr '\\000' o & head -c 10485760 /dev/zero | tr '\\000' e >&2; wait ;;
          stream) for i in 1 2 3; do echo "line $i"; sleep 0.05; done ;;
          env) /usr/bin/env ;;
          exit3) echo out; echo err >&2; exit 3 ;;
        esac
        """
    let url = directory.appending(path: "fake-git")
    try script.write(to: url, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    return url
}

/// Runs git directly (not through GitRunner) to inspect state in tests.
func rawGit(_ arguments: [String], in directory: URL) throws -> String {
    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/git")
    process.arguments = arguments
    process.currentDirectoryURL = directory
    process.environment = testInstallation().environment.merging(["GIT_OPTIONAL_LOCKS": "0"]) { _, new in new }
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}
