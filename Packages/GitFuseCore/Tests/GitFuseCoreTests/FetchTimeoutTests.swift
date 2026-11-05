import Foundation
import Testing
@testable import GitFuseCore

@Suite struct FetchTimeoutTests {
    /// A git whose `fetch` never answers (like a stalled SSH connection) and whose `remote` lists origin.
    private func stalledGit(in directory: URL) throws -> URL {
        let script = """
            #!/bin/sh
            for argument in "$@"; do
              case "$argument" in
                remote) echo origin; exit 0 ;;
                fetch) exec sleep 30 ;;
              esac
            done
            """
        let url = directory.appending(path: "stalled-git")
        try script.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    @Test func aStalledFetchTimesOutAndSaysSo() async throws {
        let folder = try TemporaryDirectory()
        let runner = GitRunner(installation: testInstallation(executable: try stalledGit(in: folder.url)))
        let sink = RecordingSink()
        let started = ContinuousClock.now
        let failures = await Fetcher.fetchAll(["", "libs/core"], root: folder.url, runner: runner, action: sink.context(),
                                              timeout: .milliseconds(400))
        #expect(started.duration(to: .now) < .seconds(20))  // not the fake's 30 s
        #expect(failures.keys.sorted() == ["", "libs/core"])
        #expect(failures[""]?.message.contains("No answer from the remote") == true)
        #expect(await sink.records.filter { $0.arguments.contains("fetch") }.allSatisfy { $0.status == .timedOut })
        #expect(Fetcher.unattendedTimeout < Fetcher.attendedTimeout)
    }
}
