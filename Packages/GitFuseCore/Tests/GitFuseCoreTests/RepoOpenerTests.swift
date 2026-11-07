import Foundation
import Testing
@testable import GitFuseCore

@Suite struct RepoOpenerTests {
    let sink = RecordingSink()
    let opener = RepoOpener(runner: GitRunner(installation: testInstallation()))

    private func assess(_ url: URL) async throws -> RepoAssessment {
        try await opener.assess(url, action: sink.context("Open project")).get()
    }

    @Test func assessesTheFixtureParent() async throws {
        let repo = try await Fixtures.androidApp

        let assessment = try await assess(repo)

        #expect(assessment.root.path == repo.path)
        #expect(assessment.name == "android-app")
        #expect(!assessment.openedFromSubfolder)
        #expect(assessment.superprojects.isEmpty)
        #expect(assessment.head == .branch("feature/login"))
        #expect(assessment.submodules == SubmoduleSummary(total: 4, nested: 1, uninitialized: []))
        #expect(assessment.submodules.label == "4 submodules (1 nested)")

        // Every command was recorded, read-only, and none counts as a failure.
        let records = await sink.records
        #expect(records.count >= 8)
        #expect(records.allSatisfy { $0.commandClass == .readOnly && !$0.isFailure && $0.action.title == "Open project" })
        #expect(records.contains { $0.commandLine == "git -C libs/design-system config --file .gitmodules -z --get-regexp '^submodule\\..*\\.(path|branch)$'" })
        #expect(records.contains { $0.commandLine == "git -C libs/design-system/icons rev-parse --show-toplevel --absolute-git-dir" })
        #expect(assessment.graph.depthFirst.map(\.path) == [
            "", "libs/core", "libs/network", "libs/design-system", "libs/design-system/icons",
        ])
    }

    @Test func opensTheTopFolderFromASubfolderOrTheGitFolder() async throws {
        let repo = try await Fixtures.androidApp

        let fromSubfolder = try await assess(repo.appending(path: "app/src/main"))
        #expect(fromSubfolder.root.path == repo.path)
        #expect(fromSubfolder.openedFromSubfolder)

        let fromGitFolder = try await assess(repo.appending(path: ".git"))
        #expect(fromGitFolder.root.path == repo.path)
    }

    @Test func offersTheSuperprojectForASubmodule() async throws {
        let repo = try await Fixtures.androidApp

        let core = try await assess(repo.appending(path: "libs/core/src"))
        #expect(core.root.path == repo.appending(path: "libs/core").path)
        #expect(core.superprojects.map(\.path) == [repo.path])
        #expect(core.head == .branch("feature/login"))
        #expect(core.submodules == .none)

        let icons = try await assess(repo.appending(path: "libs/design-system/icons"))
        #expect(icons.superprojects.map(\.path) == [repo.appending(path: "libs/design-system").path, repo.path])
        #expect(icons.outermostSuperproject?.path == repo.path)
    }

    @Test func reportsADetachedHead() async throws {
        let network = try await Fixtures.androidApp.appending(path: "libs/network")
        let expected = try rawGit(["rev-parse", "--short", "HEAD"], in: network)

        #expect(try await assess(network).head == .detached(expected))
    }

    @Test func findsUninitializedSubmodules() async throws {
        let assessment = try await assess(try await Fixtures.androidAppUninit)

        #expect(assessment.submodules == SubmoduleSummary(
            total: 3, nested: 0, uninitialized: ["libs/core", "libs/design-system", "libs/network"]
        ))
    }

    @Test func rejectsAFolderThatIsNotARepository() async throws {
        let folder = try TemporaryDirectory()

        let result = await opener.assess(folder.path, action: sink.context())

        guard case .failure(.notARepository(let path, let message)) = result else {
            Issue.record("expected notARepository, got \(result)")
            return
        }
        #expect(path == folder.path.path)
        #expect(!message.isEmpty)  // git's own words, shown verbatim
    }

    @Test func rejectsABareRepository() async throws {
        let bare = try await Fixtures.remotes.appending(path: "android-app.git")
        #expect(await opener.assess(bare, action: sink.context()) == .failure(.bareRepository(bare.path)))
    }

    @Test func rejectsMissingPathsAndFiles() async throws {
        let repo = try await Fixtures.androidApp
        let missing = repo.appending(path: "no-such-folder")
        let file = repo.appending(path: "settings.gradle")

        #expect(await opener.assess(missing, action: sink.context()) == .failure(.notFound(missing.path)))
        #expect(await opener.assess(file, action: sink.context()) == .failure(.notAFolder(file.path)))
        #expect(await sink.records.isEmpty)  // decided without running git
    }

    @Test func reportsPermissionDenied() async throws {
        let folder = try TemporaryDirectory()
        let locked = folder.path.appending(path: "locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }

        #expect(await opener.assess(locked, action: sink.context()) == .failure(.permissionDenied(locked.path)))
    }
}

@Suite struct SetupChecksTests {
    let sink = RecordingSink()

    @Test func readsTheGlobalIdentity() async throws {
        let folder = try TemporaryDirectory()
        let config = folder.path.appending(path: "gitconfig")
        try "[user]\n\tname = Fixture Owner\n\temail = owner@gitfuse.invalid\n".write(to: config, atomically: true, encoding: .utf8)
        let runner = GitRunner(installation: testInstallation(extraEnvironment: ["GIT_CONFIG_GLOBAL": config.path]))

        let report = await SetupChecks.run(runner: runner, action: sink.context(), sshDirectory: folder.path)

        #expect(report.identity == IdentityCheck(name: "Fixture Owner", email: "owner@gitfuse.invalid"))
        #expect(report.identity.isComplete)
        let commandLines = await sink.records.map(\.commandLine)
        #expect(commandLines.contains("git config --global --get user.name"))
        #expect(commandLines.contains("ssh-add -l"))
    }

    @Test func reportsMissingIdentityAndLFSWithoutFailures() async throws {
        let folder = try TemporaryDirectory()
        let runner = GitRunner(installation: testInstallation())  // GIT_CONFIG_GLOBAL=/dev/null, PATH without git-lfs

        let report = await SetupChecks.run(runner: runner, action: sink.context(), sshDirectory: folder.path)

        #expect(report.identity == IdentityCheck(name: nil, email: nil))
        #expect(report.lfs == .notInstalled)
        #expect(report.ssh.keyFiles.isEmpty)
        #expect(await sink.records.allSatisfy { !$0.isFailure })
    }

    @Test func listsKeyPairsOnly() throws {
        let folder = try TemporaryDirectory()
        for name in ["id_rsa", "id_rsa.pub", "id_ed25519", "id_ed25519.pub", "orphan.pub", "known_hosts", "work_key", "work_key.pub"] {
            FileManager.default.createFile(atPath: folder.path.appending(path: name).path, contents: Data())
        }
        let keys = SetupChecks.keyFiles(in: folder.path).map { URL(filePath: $0).lastPathComponent }
        #expect(keys == ["id_ed25519", "id_rsa", "work_key"])
    }
}

@Suite struct RecentProjectsTests {
    private func project(_ name: String, opened: TimeInterval) -> RecentProject {
        RecentProject(id: ProjectID(rootPath: "/Work/\(name)"), path: "/Work/\(name)", name: name,
                      head: .branch("main"), submodules: SubmoduleSummary.none, lastOpened: Date(timeIntervalSince1970: opened))
    }

    @Test func movesReopenedProjectsToTheFrontAndKeepsTwenty() {
        var list: [RecentProject] = []
        for index in 0..<25 {
            list = RecentProjectsStore.recordingOpen(project("p\(index)", opened: Double(index)), in: list)
        }
        #expect(list.count == 20)
        #expect(list.first?.name == "p24")
        #expect(list.last?.name == "p5")

        list = RecentProjectsStore.recordingOpen(project("p10", opened: 100), in: list)
        #expect(list.first?.name == "p10")
        #expect(list.count == 20)
        #expect(list.filter { $0.name == "p10" }.count == 1)
    }

    @Test func savesAndLoads() throws {
        let folder = try TemporaryDirectory()
        let store = RecentProjectsStore(file: folder.path.appending(path: "nested/recent-projects.json"))
        let projects = [project("android-app", opened: 1_000), project("backend-services", opened: 900)]

        try store.save(projects)

        #expect(store.load() == projects)
        #expect(RecentProjectsStore(file: folder.path.appending(path: "missing.json")).load().isEmpty)
    }

    @Test func updatesAndRemoves() {
        let list = [project("a", opened: 2), project("b", opened: 1)]
        let updated = RecentProjectsStore.updating(list[1].id, head: .detached("abc1234"), in: list)
        #expect(updated.map(\.name) == ["a", "b"])
        #expect(updated[1].head == .detached("abc1234"))
        #expect(RecentProjectsStore.removing(list[0].id, from: list).map(\.name) == ["b"])
    }

    @Test func marksMissingFoldersAndMakesInitials() async throws {
        let repo = try await Fixtures.androidApp
        var existing = project("android-app", opened: 0)
        existing.path = repo.path
        #expect(!existing.isMissing)
        #expect(project("gone", opened: 0).isMissing)
        #expect(existing.initials == "AA")
        #expect(project("infra_terraform", opened: 0).initials == "IT")
        #expect(project("tokens", opened: 0).initials == "TO")
    }
}
