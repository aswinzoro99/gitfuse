import AppKit
import GitFuseCore
import Observation
import SwiftUI

/// How a project opens: as a tab in the current project window, or in a window of its own.
enum OpenMode: Sendable {
    case tab
    case newWindow
}

/// The value a project window is created from (and restored with).
struct ProjectRef: Hashable, Codable, Sendable {
    var id: ProjectID
    var path: String
}

enum GitState {
    case locating
    case ready(GitRunner)
    case failed(GitLocatorError)
}

/// App-wide state: the git installation, recent projects, open project sessions and the app's own command log.
@MainActor @Observable
final class AppModel {
    static let shared = AppModel()

    let paths = AppPaths.standard()
    let appLog: CommandLog
    let appLogModel: CommandLogModel
    private(set) var gitState: GitState = .locating
    private(set) var setupReport: SetupReport?
    private(set) var isCheckingSetup = false
    private(set) var recents: [RecentProject]
    private(set) var sessions: [ProjectID: ProjectSession] = [:]
    /// Folder names currently being checked before opening (for a progress indicator).
    private(set) var opening: [String] = []

    @ObservationIgnored var openWindowAction: OpenWindowAction?
    @ObservationIgnored let router = WindowRouter()
    @ObservationIgnored private let recentsStore: RecentProjectsStore
    @ObservationIgnored private var gitTask: Task<GitRunner?, Never>?
    @ObservationIgnored private var pendingOpens: [ProjectID: PendingOpen] = [:]

    struct PendingOpen {
        var assessment: RepoAssessment
        var records: [CommandRecord]
    }

    private init() {
        PreferenceKey.registerDefaults()
        appLog = CommandLog(scope: .app, paths: paths)
        appLogModel = CommandLogModel(log: appLog, rootLabel: nil)
        recentsStore = RecentProjectsStore(paths: paths)
        recents = recentsStore.load()
        Task { await appLog.load() }
        let patches = paths.patchDirectory
        Task.detached(priority: .background) { Stager.prunePatches(in: patches) }
        locateGit()
    }

    // MARK: - git

    var runner: GitRunner? {
        if case .ready(let runner) = gitState { runner } else { nil }
    }

    var installation: GitInstallation? { runner?.installation }

    /// Waits until git has been located (or failed).
    func waitForRunner() async -> GitRunner? {
        await gitTask?.value
    }

    /// Finds git again, e.g. after the owner chose another binary or installed the Command Line Tools.
    func locateGit() {
        gitState = .locating
        setupReport = nil
        let override = UserDefaults.standard.string(forKey: PreferenceKey.gitPathOverride)
        let context = ActionContext(.background("Find git"), recorder: appLog)
        gitTask = Task {
            let result = await GitLocator(overridePath: override).locate(action: context)
            switch result {
            case .success(let installation):
                let runner = GitRunner(installation: installation)
                gitState = .ready(runner)
                refreshRecents()
                return runner
            case .failure(let error):
                gitState = .failed(error)
                return nil
            }
        }
    }

    func chooseGitBinary() {
        let panel = NSOpenPanel()
        panel.title = "Choose git"
        panel.message = "Choose the git binary GitFuse should use."
        panel.prompt = "Use This git"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.treatsFilePackagesAsDirectories = true
        panel.directoryURL = URL(filePath: "/opt/homebrew/bin")
        Task {
            guard await panel.begin() == .OK, let url = panel.url else { return }
            UserDefaults.standard.set(url.path, forKey: PreferenceKey.gitPathOverride)
            locateGit()
        }
    }

    func useDefaultGit() {
        UserDefaults.standard.removeObject(forKey: PreferenceKey.gitPathOverride)
        locateGit()
    }

    func installCommandLineTools() {
        let context = ActionContext(ActionInfo(title: "Install Command Line Tools"), recorder: appLog)
        Task { _ = await SetupActions.installCommandLineTools(action: context) }
    }

    /// Runs the first-launch checks (identity, SSH, git-lfs) as a user action.
    func runSetupChecks(background: Bool = false) {
        guard !isCheckingSetup else { return }
        isCheckingSetup = true
        Task {
            defer { isCheckingSetup = false }
            guard let runner = await waitForRunner() else { return }
            let action = background ? ActionInfo.background("Setup checks") : ActionInfo(title: "Setup checks")
            setupReport = await SetupChecks.run(runner: runner, action: ActionContext(action, recorder: appLog))
        }
    }

    // MARK: - Opening projects

    func presentOpenPanel(mode: OpenMode = .tab) {
        let panel = NSOpenPanel()
        panel.title = "Open a Repository"
        panel.message = "Choose a repository folder. Submodules, nested ones too, are found automatically."
        panel.prompt = "Open"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        Task {
            guard await panel.begin() == .OK else { return }
            await open(panel.urls, mode: mode)
        }
    }

    func open(_ urls: [URL], mode: OpenMode = .tab) async {
        for url in urls {
            await open(url, mode: mode)
        }
    }

    /// Checks the folder, asks about superprojects, then opens (or focuses) the project.
    func open(_ url: URL, mode: OpenMode = .tab) async {
        guard let runner = await waitForRunner() else {
            await Alerts.show(Alerts.gitUnavailable(gitState))
            return
        }
        let buffer = BufferedRecorder()
        let action = ActionContext(ActionInfo(title: "Open \(url.lastPathComponent)"), recorder: buffer)
        let opener = RepoOpener(runner: runner)
        opening.append(url.lastPathComponent)
        defer { opening.removeAll { $0 == url.lastPathComponent } }

        var result = await opener.assess(url, action: action)
        if case .success(let assessment) = result, let outermost = assessment.outermostSuperproject {
            switch await Alerts.askAboutSuperproject(assessment: assessment, outermost: outermost) {
            case .openSuperproject:
                result = await opener.assess(outermost, action: action)
            case .openSubmodule:
                break
            case .cancel:
                await appLog.add(contentsOf: await buffer.drain())
                return
            }
        }

        switch result {
        case .failure(let error):
            await appLog.add(contentsOf: await buffer.drain())
            await Alerts.showOpenFailed(error)
        case .success(let assessment):
            UserDefaults.standard.set(true, forKey: PreferenceKey.didCompleteFirstLaunch)
            rememberOpen(assessment)
            let records = await buffer.drain()
            if let session = sessions[assessment.projectID] {
                await session.log.add(contentsOf: records)
                if mode == .newWindow { router.moveToOwnWindow(assessment.projectID) }
                router.focus(assessment.projectID)
            } else {
                pendingOpens[assessment.projectID] = PendingOpen(assessment: assessment, records: records)
                router.requestMode(mode, for: assessment.projectID)
                openWindowAction?(value: ProjectRef(id: assessment.projectID, path: assessment.root.path))
            }
        }
    }

    func open(_ recent: RecentProject, mode: OpenMode = .tab) {
        if sessions[recent.id] != nil, mode == .tab {
            router.focus(recent.id)
            return
        }
        Task { await open(URL(filePath: recent.path, directoryHint: .isDirectory), mode: mode) }
    }

    /// The session for a project window, created on first use.
    func session(for ref: ProjectRef) -> ProjectSession {
        if let session = sessions[ref.id] { return session }
        let session = ProjectSession(ref: ref, paths: paths, pending: pendingOpens.removeValue(forKey: ref.id))
        sessions[ref.id] = session
        session.start(appModel: self)
        return session
    }

    func sessionClosed(_ id: ProjectID) {
        sessions[id]?.close()
        sessions[id] = nil
        router.forget(id)
    }

    /// Open projects in tab order (current window's tabs first), for the switcher and ⌘1–⌘9.
    var orderedSessions: [ProjectSession] {
        let order = router.orderedProjects()
        let ordered = order.compactMap { sessions[$0] }
        let rest = sessions.values.filter { !order.contains($0.id) }.sorted { $0.name < $1.name }
        return ordered + rest
    }

    // MARK: - Recents

    private func rememberOpen(_ assessment: RepoAssessment) {
        let known = recents.first { $0.id == assessment.projectID }?.health
        recents = RecentProjectsStore.recordingOpen(RecentProject(assessment, health: known), in: recents)
        saveRecents()
    }

    func updateRecent(_ id: ProjectID, head: HeadState?, submodules: SubmoduleSummary?, health: ProjectHealthSummary? = nil) {
        let updated = RecentProjectsStore.updating(id, head: head, submodules: submodules, health: health, in: recents)
        guard updated != recents else { return }
        recents = updated
        saveRecents()
    }

    func removeRecent(_ id: ProjectID) {
        recents = RecentProjectsStore.removing(id, from: recents)
        saveRecents()
    }

    func clearRecents() {
        recents = recents.filter { sessions[$0.id] != nil }
        saveRecents()
    }

    /// Lets the owner point a missing project at its new location.
    func locate(_ recent: RecentProject) {
        let panel = NSOpenPanel()
        panel.message = "Where is “\(recent.name)” now?"
        panel.prompt = "Open"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        Task {
            guard await panel.begin() == .OK, let url = panel.url else { return }
            removeRecent(recent.id)
            await open(url)
        }
    }

    /// Re-reads the branch of each recent project that isn't open (background, read-only).
    func refreshRecents() {
        guard let runner else { return }
        let targets = recents.filter { sessions[$0.id] == nil && !$0.isMissing }
        guard !targets.isEmpty else { return }
        let context = ActionContext(.background("Refresh recent projects"), recorder: appLog)
        let opener = RepoOpener(runner: runner)
        Task {
            for project in targets {
                let head = try? await opener.readHead(of: URL(filePath: project.path, directoryHint: .isDirectory), action: context)
                if let head, head != project.head {
                    updateRecent(project.id, head: head, submodules: nil)
                }
            }
        }
    }

    private func saveRecents() {
        try? recentsStore.save(recents)
    }

    // MARK: - Windows

    /// At launch the welcome window opens by itself unless macOS restored project windows. Restored or not, the
    /// "Show this window when GitFuse opens" preference (and an unfinished first launch) decides.
    func firstWindowAppeared() {
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: PreferenceKey.showWelcomeOnLaunch) || !defaults.bool(forKey: PreferenceKey.didCompleteFirstLaunch) {
            showWelcome()
        }
    }

    func showWelcome() {
        openWindowAction?(id: WindowID.welcome)
    }

    func showAppLog() {
        openWindowAction?(id: WindowID.appLog)
    }
}

enum WindowID {
    static let welcome = "welcome"
    static let appLog = "app-log"
}
