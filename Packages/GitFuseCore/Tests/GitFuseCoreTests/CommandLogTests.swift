import Foundation
import Testing
@testable import GitFuseCore

@Suite struct CommandLogTests {
    private func makeRecord(
        _ arguments: [String], action: ActionInfo, repository: String = "android-app", status: CommandStatus = .exited(0),
        stdout: String = "", stderr: String = "", startedAt: Date = .now, accepted: Set<Int32> = [0]
    ) -> CommandRecord {
        CommandRecord(
            action: action, executablePath: "/usr/bin/git", displayExecutable: "git", arguments: arguments,
            directory: "/Work/android-app", repository: repository, commandClass: .readOnly, startedAt: startedAt,
            duration: status == .running ? nil : 0.25, status: status,
            stdout: CapturedOutput(Data(stdout.utf8), limit: 1 << 20), stderr: CapturedOutput(Data(stderr.utf8), limit: 1 << 20),
            acceptedExitCodes: accepted
        )
    }

    @Test func keepsOneRecordPerCommandAndPersistsOnlyFinishedOnes() async throws {
        let folder = try TemporaryDirectory()
        let store = CommandLogStore(directory: folder.path)
        let log = CommandLog(scope: .app, store: store)
        let action = ActionInfo(title: "Open project")
        var record = makeRecord(["status"], action: action, status: .running)

        await log.record(record)
        #expect(store.load().isEmpty)
        record.status = .exited(0)
        record.duration = 0.1
        await log.record(record)

        #expect(await log.all.count == 1)
        #expect(await log.all.first?.status == .exited(0))
        #expect(store.load().map(\.id) == [record.id])
    }

    @Test func reloadsPersistedRecordsInANewSession() async throws {
        let folder = try TemporaryDirectory()
        let action = ActionInfo(title: "Fetch all")
        let first = makeRecord(["fetch", "--all"], action: action, stdout: "From /remotes/core\n")
        let second = makeRecord(["-C", "libs/core", "fetch"], action: action, repository: "libs/core",
                                status: .exited(1), stderr: "fatal: 'origin' does not appear to be a git repository\n")
        do {
            let log = CommandLog(scope: .project(ProjectID(rawValue: "android-app-1")), store: CommandLogStore(directory: folder.path))
            await log.record(first)
            await log.record(second)
        }

        let reopened = CommandLog(scope: .project(ProjectID(rawValue: "android-app-1")), store: CommandLogStore(directory: folder.path))
        await reopened.load()
        let records = await reopened.all

        #expect(records.map(\.id) == [first.id, second.id])
        #expect(records[1].stderr.text == "fatal: 'origin' does not appear to be a git repository\n")
        #expect(records[1].arguments == ["-C", "libs/core", "fetch"])
        #expect(abs(records[0].startedAt.timeIntervalSince(first.startedAt)) < 0.001)
    }

    @Test func storesShortenedOutputAndNoOutputForSuccessfulBackgroundCommands() throws {
        let store = CommandLogStore(directory: URL(filePath: "/unused"), outputLimit: 1_000)
        let big = String(repeating: "x", count: 50_000)

        let user = store.persistedForm(of: makeRecord(["log"], action: ActionInfo(title: "Show history"), stdout: big))
        #expect(user.stdout.isTruncated)
        #expect(user.stdout.byteCount == 50_000)
        #expect(user.stdout.text.utf8.count < 1_200)

        let background = store.persistedForm(of: makeRecord(["status"], action: .background("Refresh"), stdout: big, stderr: "noise"))
        #expect(background.stdout == .empty)
        #expect(background.stderr == .empty)

        let failedBackground = store.persistedForm(
            of: makeRecord(["status"], action: .background("Refresh"), status: .exited(128), stdout: big, stderr: "fatal: bad")
        )
        #expect(failedBackground.stdout == .empty)
        #expect(failedBackground.stderr.text == "fatal: bad")
    }

    @Test func backgroundCommandsNeverPushOutUserCommands() {
        var window = CommandRecordWindow(limit: 3, backgroundLimit: 2, slack: 0)
        let user = (0..<3).map { makeRecord(["log", "-\($0)"], action: ActionInfo(title: "Show history")) }
        user.forEach { window.upsert($0) }
        for index in 0..<50 {
            window.upsert(makeRecord(["status", "-\(index)"], action: .background("Refresh status")))
        }

        #expect(window.records.filter { !$0.action.isBackground }.map(\.id) == user.map(\.id))
        #expect(window.records.filter(\.action.isBackground).map(\.arguments) == [["status", "-48"], ["status", "-49"]])

        let newest = makeRecord(["log", "-3"], action: ActionInfo(title: "Show history"))
        window.upsert(newest)
        #expect(window.records.filter { !$0.action.isBackground }.map(\.id) == user.dropFirst().map(\.id) + [newest.id])
    }

    @Test func trimsInBatches() {
        var window = CommandRecordWindow(limit: 10, backgroundLimit: 10, slack: 5)
        for index in 0..<15 { window.upsert(makeRecord(["status", "\(index)"], action: .background("Refresh"))) }
        #expect(window.records.count == 15)
        window.upsert(makeRecord(["status", "15"], action: .background("Refresh")))
        #expect(window.records.count == 10)
        #expect(window.records.first?.arguments == ["status", "6"])
    }

    @Test func persistsOnlyFailedBackgroundCommands() async throws {
        let folder = try TemporaryDirectory()
        let store = CommandLogStore(directory: folder.path)
        let log = CommandLog(scope: .app, store: store)

        let ok = makeRecord(["status"], action: .background("Refresh status"))
        let failed = makeRecord(["status"], action: .background("Refresh status"), status: .exited(128), stderr: "fatal: gone")
        let user = makeRecord(["log"], action: ActionInfo(title: "Show history"))
        for record in [ok, failed, user] { await log.record(record) }

        #expect(store.load().map(\.id) == [failed.id, user.id])
        #expect(await log.all.map(\.id) == [ok.id, failed.id, user.id])
    }

    @Test func prunesFilesOutsideTheRetentionWindowAndSkipsCorruptLines() async throws {
        let folder = try TemporaryDirectory()
        let store = CommandLogStore(directory: folder.path, retentionDays: 30)
        let now = Date.now
        let old = makeRecord(["status"], action: ActionInfo(title: "Old"), startedAt: now.addingTimeInterval(-40 * 86_400))
        let recent = makeRecord(["status"], action: ActionInfo(title: "Recent"), startedAt: now.addingTimeInterval(-2 * 86_400))
        try store.append(old)
        try store.append(recent)
        let recentFile = folder.path.appending(path: CommandLogStore.fileName(for: recent.startedAt))
        let handle = try FileHandle(forWritingTo: recentFile)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{not json\n".utf8))
        try handle.close()
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path.path).count == 2)

        let log = CommandLog(scope: .app, store: store)
        await log.load(now: now)

        #expect(await log.all.map(\.action.title) == ["Recent"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path.path) == [CommandLogStore.fileName(for: recent.startedAt)])
    }

    @Test func streamsASnapshotThenChanges() async throws {
        let log = CommandLog(scope: .app, store: nil)
        let existing = makeRecord(["status"], action: ActionInfo(title: "One"))
        await log.record(existing)

        var iterator = await log.events().makeAsyncIterator()
        guard case .snapshot(let snapshot)? = await iterator.next() else {
            Issue.record("expected a snapshot first")
            return
        }
        #expect(snapshot.map(\.id) == [existing.id])

        let added = makeRecord(["log"], action: ActionInfo(title: "Two"))
        await log.record(added)
        guard case .upsert(let record)? = await iterator.next() else {
            Issue.record("expected an upsert")
            return
        }
        #expect(record.id == added.id)
    }

    @Test func adoptsBufferedRecords() async throws {
        let buffer = BufferedRecorder()
        let action = ActionContext(ActionInfo(title: "Open project"), recorder: buffer)
        let runner = GitRunner(installation: testInstallation())
        _ = try await runner.run(["rev-parse", "--show-toplevel"], in: try await Fixtures.androidApp, action: action)

        let log = CommandLog(scope: .app, store: nil)
        await log.add(contentsOf: await buffer.drain())

        #expect(await log.all.map(\.commandLine) == ["git rev-parse --show-toplevel"])
        #expect(await buffer.drain().isEmpty)
    }
}

@Suite struct CommandLogGroupingTests {
    private func record(_ arguments: [String], _ action: ActionInfo, repository: String = "android-app",
                        status: CommandStatus = .exited(0), offset: TimeInterval, accepted: Set<Int32> = [0],
                        stdout: String = "") -> CommandRecord {
        CommandRecord(
            action: action, executablePath: "/usr/bin/git", displayExecutable: "git", arguments: arguments,
            directory: "/Work/android app", repository: repository, commandClass: .readOnly,
            startedAt: Date(timeIntervalSince1970: 1_000 + offset), duration: 0.5, status: status,
            stdout: CapturedOutput(Data(stdout.utf8), limit: 1000), acceptedExitCodes: accepted
        )
    }

    let open = ActionInfo(title: "Open project", startedAt: Date(timeIntervalSince1970: 1_000))
    let push = ActionInfo(title: "Push in order", startedAt: Date(timeIntervalSince1970: 1_100))
    let refresh = ActionInfo(title: "Refresh status", isBackground: true, startedAt: Date(timeIntervalSince1970: 1_050))

    var records: [CommandRecord] {
        [
            record(["rev-parse", "--show-toplevel"], open, offset: 0, stdout: "/Work/android app\n"),
            record(["symbolic-ref", "--quiet", "--short", "HEAD"], open, status: .exited(1), offset: 1, accepted: [0, 1]),
            record(["status"], refresh, offset: 50),
            record(["-C", "libs/core", "push", "origin", "feature/login"], push, repository: "libs/core", offset: 100),
            record(["push", "origin", "feature/login"], push, status: .exited(1), offset: 101),
            record(["push", "--force", "origin", "main"], push, status: .refused("needs a plan"), offset: 102),
        ]
    }

    @Test func groupsByActionAndHidesBackgroundByDefault() {
        let groups = CommandLogGrouping.groups(records, filter: CommandLogFilter())
        #expect(groups.map(\.action.title) == ["Open project", "Push in order"])
        #expect(groups[0].status == .succeeded)  // exit 1 from symbolic-ref is an accepted answer
        #expect(groups[1].status == .failed(position: 2, of: 3))
        #expect(groups[1].totalDuration == 1.5)

        let all = CommandLogGrouping.groups(records, filter: CommandLogFilter(showBackground: true))
        #expect(all.map(\.action.title) == ["Open project", "Refresh status", "Push in order"])
    }

    @Test func filtersByRepositoryAndSearch() {
        let core = CommandLogGrouping.groups(records, filter: CommandLogFilter(repository: "libs/core"))
        #expect(core.flatMap(\.records).map(\.repository) == ["libs/core"])

        let search = CommandLogGrouping.groups(records, filter: CommandLogFilter(searchText: "ANDROID APP"))
        #expect(search.flatMap(\.records).map(\.arguments) == [["rev-parse", "--show-toplevel"]])

        #expect(CommandLogGrouping.repositories(in: records, showBackground: false, rootLabel: "android-app")
            == ["android-app", "libs/core"])
    }

    @Test func copiesGroupsAsAScript() {
        let groups = CommandLogGrouping.groups(records, filter: CommandLogFilter())
        let script = CommandLogGrouping.script(for: [groups[1]])
        #expect(script.contains("cd '/Work/android app'\ngit -C libs/core push origin feature/login\ngit push origin feature/login\n"))
        #expect(!script.contains("--force"))
        #expect(script.hasPrefix("#!/bin/zsh\nset -e\n\n# Push in order — "))
    }
}

@Suite struct ProjectIDTests {
    @Test func isStableAndDistinguishesSameNamedFolders() {
        let a = ProjectID(rootPath: "/Users/me/Work/android-app")
        #expect(a == ProjectID(rootPath: "/Users/me/Work/android-app"))
        #expect(a != ProjectID(rootPath: "/Users/me/Old/android-app"))
        #expect(a.rawValue.wholeMatch(of: /android-app-[0-9a-f]{8}/) != nil)
        #expect(ProjectID(rootPath: "/x/My Repo: 2").rawValue.hasPrefix("My_Repo__2-"))
    }

    @Test func pathsResolveLikeGit() throws {
        let folder = try TemporaryDirectory()
        #expect(folder.path.path.hasPrefix("/private/"))  // $TMPDIR lives under /var → /private/var
        #expect(FilePaths.relativePath(of: "/a/b/libs/core", in: "/a/b") == "libs/core")
        #expect(FilePaths.relativePath(of: "/a/b", in: "/a/b/") == "")
        #expect(FilePaths.relativePath(of: "/a/bc", in: "/a/b") == nil)
        #expect(FilePaths.abbreviatingHome(NSHomeDirectory() + "/Work/x") == "~/Work/x")
    }
}
