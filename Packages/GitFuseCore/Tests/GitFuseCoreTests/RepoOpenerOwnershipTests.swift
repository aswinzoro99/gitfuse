import Foundation
import Testing
@testable import GitFuseCore

@Suite struct RepoOpenerOwnershipTests {
    /// Runs the check on a thread of its own and gives up after 30 s, so a regression (an endless walk up the
    /// folders) fails this test instead of hanging the suite. A dedicated thread, not a GCD queue: with the whole
    /// suite running, queued work could wait longer than a short timeout and fail the test spuriously.
    private func check(_ folder: URL) -> Bool? {
        let done = DispatchSemaphore(value: 0)
        let result = OSAllocatedResult()
        Thread {
            result.value = RepoOpener.repositoryIsOwnedByAnotherUser(startingAt: folder)
            done.signal()
        }.start()
        return done.wait(timeout: .now() + 30) == .success ? result.value : nil
    }

    @Test func stopsAtTheRootOutsideAnyRepository() throws {
        let folder = try TemporaryDirectory()
        let nested = folder.url.appending(path: "a/b/c")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        #expect(check(nested) == false)
        #expect(check(URL(filePath: "/")) == false)
        // What NSOpenPanel hands over: an NSURL. Bridged URLs use Core Foundation's rules, where the parent of
        // `file:///` is `file:///../`, then `file:///../../`… so the old deletingLastPathComponent walk never stopped.
        #expect(check(NSURL(fileURLWithPath: nested.path, isDirectory: true) as URL) == false)
        #expect(check(NSURL(fileURLWithPath: "/", isDirectory: true) as URL) == false)
    }

    @Test func findsTheRepositoryAbove() throws {
        let folder = try TemporaryDirectory()
        try FileManager.default.createDirectory(at: folder.url.appending(path: ".git"), withIntermediateDirectories: true)
        let nested = folder.url.appending(path: "src/app")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        #expect(check(nested) == false)  // owned by the current user
    }

    @Test func openingAFolderOutsideAnyRepositoryAnswersQuickly() async throws {
        let folder = try TemporaryDirectory()
        let started = ContinuousClock.now
        let result = await RepoOpener(runner: GitRunner(installation: testInstallation())).assess(folder.url, action: RecordingSink().context())
        guard case .failure(.notARepository) = result else {
            Issue.record("expected notARepository, got \(result)")
            return
        }
        // Generous: the whole suite runs in parallel. A regression (an endless walk) never finishes at all.
        #expect(started.duration(to: .now) < .seconds(60))
    }
}

private final class OSAllocatedResult: @unchecked Sendable {
    var value: Bool?
}
