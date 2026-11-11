import AppKit
import Foundation
import GitFuseCore
import Observation

/// What the sidebar has selected: the whole project or one repository (path relative to the root).
enum SidebarSelection: Hashable {
    case all
    case repository(String)
}

/// One open project: what GitFuse knows about it, its live status and its command log.
@MainActor @Observable
final class ProjectSession: Identifiable {
    enum State {
        case opening
        case ready(RepoAssessment)
        case failed(RepoOpenError)
    }

    let id: ProjectID
    let ref: ProjectRef
    let name: String
    let root: URL
    let log: CommandLog
    let logModel: CommandLogModel
    let paths: AppPaths
    private(set) var state: State = .opening
    /// Live status of every repository; nil until the project is open.
    private(set) var status: ProjectStatusSnapshot?
    var selection: SidebarSelection? = .all
    /// The Changes list's "Filter files" text (kept here so Discard All Changes… acts on what the list shows).
    var changesFilter = ""
    /// A discard waiting for the owner's confirmation (shown as a sheet).
    var discardRequest: DiscardRequest?
    /// The text in the commit box ("What did you change?").
    var commitMessage = ""
    /// The commit box's "Amend last commit" checkbox.
    var amendLastCommit = false
    /// The message Amend loaded from the last commit (cleared again if Amend is turned off untouched).
    @ObservationIgnored var amendLoadedMessage: String?
    /// A short note under the commit box (e.g. after Prefill), cleared after a few seconds.
    var commitBoxNote: String?
    /// Prefill is asking Gemini.
    var isPrefilling = false
    /// The last Prefill (what was sent, what came back, what the box held before).
    var prefillResult: PrefillResult?
    /// Prefill was pressed without a Gemini key: the commit box offers Settings.
    var prefillNeedsKey = false
    /// "What was sent" is open.
    var prefillSent: PrefillResult?
    @ObservationIgnored var prefillTask: Task<Void, Never>?
    /// The commit plan sheet, while it's open.
    var commitFlow: CommitFlow?
    /// A commit is being prepared or is running without its sheet (the commit box shows a spinner).
    var isCommitting = false
    /// The pull or push sheet, while it's open.
    var syncFlow: SyncFlow?
    /// A single action's plan card (branch actions, stash, conflicts, sequences, undo), while it's open.
    var actionPlan: ActionPlan?
    /// The Stash sheet is open.
    var showsStash = false
    /// Shelve… is waiting for a name (shown as a sheet).
    var shelveRequest: ShelveRequest?
    /// Bumped when a stash or shelf was made, applied or removed, so the Stashes view reads them again.
    var savedRevision = 0
    /// A sheet for a branch, tag or commit action (rename, new tag, reset, compare…), while it's open.
    var refSheet: RefSheet?
    /// The toolbar's branch popup is open.
    var showsBranchPopover = false
    /// The last quick action (checkout, new branch, rename…) and its toast.
    var quickAction: QuickActionRun?
    /// History's branch and filters (kept here so "Show History of…" elsewhere can set them).
    var historyFilter = HistoryFilter()
    /// Asks the window to show another main view (e.g. History after "Show History of…").
    var requestedMode: MainMode?
    /// The owner's shells in the bottom panel's Terminal tab.
    let terminals = TerminalStore()
    /// What the bottom panel shows (the window keeps whether it's open).
    var drawerTab: DrawerTab = .commandLog
    /// The submodule suggestion the owner hid with "Not Now" (it comes back when the suggestion changes).
    var dismissedSuggestion: SubmoduleSuggestion?
    /// What's New (fetched commits not pulled yet) is open.
    var showsWhatsNew = false
    /// The incoming commits the owner hid with "Not Now" (`incomingKey`); the banner returns when more arrive.
    var dismissedIncoming: String?
    /// Stage/unstage actions queued or running (the Changes header shows a spinner when they take a moment).
    private(set) var pendingIndexWrites = 0
    /// The last queued stage/unstage action; the next one waits for it (see `enqueueIndexWrite`).
    @ObservationIgnored private var lastIndexWrite: Task<Void, Never>?
    /// This project's sequences plus the all-projects ones.
    var sequences: [GitSequence] = []
    /// The sequence run sheet, while it's open.
    var sequenceRun: SequenceRun?
    /// The ⌘K quick-run palette is open.
    var showsQuickRun = false
    /// The latest action that can be undone (the Undo toast).
    var undoOffer: UndoOffer?
    /// Project settings (board 9b), saved in Application Support whenever they change.
    var settings = ProjectSettings() {
        didSet { if settings != oldValue { try? ProjectSettingsStore(paths: paths).save(settings, for: id) } }
    }
    /// The Project Settings sheet is open.
    var showsProjectSettings = false

    /// Minutes between auto-fetches for this project, or nil when auto-fetch is off for it.
    var autoFetchInterval: Int? {
        switch settings.autoFetchMinutes {
        case 0?: return nil
        case let minutes?: return minutes
        case nil:
            guard UserDefaults.standard.bool(forKey: PreferenceKey.autoFetchEnabled) else { return nil }
            return max(UserDefaults.standard.integer(forKey: PreferenceKey.autoFetchMinutes), 5)
        }
    }

    /// Repositories GitFuse acts on: initialized and not left alone in Project settings.
    var activeRepositories: [String] {
        graph?.initialized.map(\.path).filter { !settings.isLeftAlone($0) } ?? []
    }
    /// A fetch (manual or scheduled) is running.
    var isFetching = false
    /// Repositories whose last fetch failed, with git's message.
    var fetchFailures: [String: GitCommandError] = [:]
    var lastFetchAttempt: Date?

    @ObservationIgnored private var pending: AppModel.PendingOpen?
    @ObservationIgnored private var engine: ProjectStatusEngine?
    @ObservationIgnored private var watcher: FileWatcher?
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var activationObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var lastActivationRefresh = ContinuousClock.now - .seconds(60)
    @ObservationIgnored private weak var appModel: AppModel?
    @ObservationIgnored private var lastSavedHealth: ProjectHealthSummary?

    init(ref: ProjectRef, paths: AppPaths, pending: AppModel.PendingOpen?) {
        id = ref.id
        self.ref = ref
        root = URL(filePath: ref.path, directoryHint: .isDirectory)
        name = root.lastPathComponent
        self.paths = paths
        log = CommandLog(scope: .project(ref.id), paths: paths)
        logModel = CommandLogModel(log: log, rootLabel: root.lastPathComponent)
        self.pending = pending
    }

    var assessment: RepoAssessment? {
        if case .ready(let assessment) = state { assessment } else { nil }
    }

    /// The tree to show: the live one once status has arrived, otherwise the one found when opening.
    var graph: RepoGraph? { status?.graph ?? assessment?.graph }

    var health: ProjectHealthSummary? {
        guard let status, status.refreshedAt != nil else { return nil }
        return status.health
    }

    /// Branch of the root repository, live when known.
    var head: HeadState? { status?.statuses[""]?.head ?? assessment?.head }

    /// Loads the log, then uses the open flow's assessment, or re-checks the folder (a restored window).
    func start(appModel: AppModel) {
        self.appModel = appModel
        settings = ProjectSettingsStore(paths: paths).load(id)
        loadSequences()
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.applicationBecameActive() }
        }
        Task {
            await log.load()
            if let pending {
                self.pending = nil
                await log.add(contentsOf: pending.records)
                state = .ready(pending.assessment)
                await startStatus(graph: pending.assessment.graph, appModel: appModel)
                return
            }
            await reassess(appModel: appModel, action: .background("Restore project"))
        }
    }

    func reassess(appModel: AppModel, action: ActionInfo = ActionInfo(title: "Refresh project")) async {
        guard let runner = await appModel.waitForRunner() else { return }
        let result = await RepoOpener(runner: runner).assess(root, action: ActionContext(action, recorder: log))
        switch result {
        case .success(let assessment):
            state = .ready(assessment)
            appModel.updateRecent(id, head: assessment.head, submodules: assessment.submodules)
            await startStatus(graph: assessment.graph, appModel: appModel)
        case .failure(let error):
            stopStatus()
            state = .failed(error)
        }
    }

    /// The git runner, once git has been located.
    var appModelRunner: GitRunner? { appModel?.runner }

    /// Finds the project's repositories again (after submodules were set up), then restarts status.
    func rebuildTree() async {
        guard let appModel else { return }
        await reassess(appModel: appModel, action: .background("Find repositories again"))
    }

    /// Runs a stage/unstage action once the ones queued before it have finished. Run side by side, two quick clicks
    /// both call git on the same index and the second fails with "Unable to create '.git/index.lock': File exists"
    /// (staging hundreds of new files can take seconds, long enough to click again).
    func enqueueIndexWrite(_ work: @escaping @MainActor () async -> Void) {
        let previous = lastIndexWrite
        pendingIndexWrites += 1
        lastIndexWrite = Task {
            await previous?.value
            await work()
            pendingIndexWrites -= 1
        }
    }

    /// Waits for the stage/unstage actions queued so far.
    func indexWritesFinished() async {
        await lastIndexWrite?.value
    }

    /// Re-reads these repositories' status now (after GitFuse changed them), in the background.
    func refresh(repositories: Set<String>) async {
        await engine?.refresh(RefreshRequest(repositories: repositories))
    }

    /// After a fetch: everything's status, with remote facts re-checked.
    func refreshAfterFetch() async {
        guard let engine else { return }
        await engine.refresh(.everything)
        await engine.waitUntilIdle()
        apply(await engine.current)
    }

    /// Re-reads these repositories' status and waits for the result.
    func refreshAndWait(repositories: Set<String>) async {
        guard let engine else { return }
        await engine.refresh(RefreshRequest(repositories: repositories))
        await engine.waitUntilIdle()
        apply(await engine.current)
    }

    /// Re-reads the submodule tree and every repository's status (⌘R), as a user action.
    func refreshAll() {
        Task { await engine?.refresh(.full, action: ActionInfo(title: "Refresh")) }
    }

    func close() {
        terminals.closeAll()
        stopStatus()
        if let activationObserver { NotificationCenter.default.removeObserver(activationObserver) }
        activationObserver = nil
        logModel.stop()
    }

    // MARK: - Live status

    private func startStatus(graph: RepoGraph, appModel: AppModel) async {
        stopStatus()
        guard let runner = await appModel.waitForRunner() else { return }
        let engine = ProjectStatusEngine(runner: runner, graph: graph, recorder: log)
        self.engine = engine
        status = await engine.current
        if case .repository(let path) = selection, graph[path] == nil { selection = .all }
        #if DEBUG
        // DebugHarness: GITFUSE_DEBUG_SELECT=<project>:<repo path> selects that repository once.
        if let request = ProcessInfo.processInfo.environment["GITFUSE_DEBUG_SELECT"],
           let colon = request.firstIndex(of: ":"), request[..<colon] == name {
            let path = String(request[request.index(after: colon)...])
            if graph[path] != nil { selection = .repository(path) }
        }
        #endif

        tasks.append(Task { [weak self] in
            for await snapshot in await engine.updates() {
                guard let self else { return }
                self.apply(snapshot)
            }
        })
        let watcher = FileWatcher()
        if watcher.start(paths: await engine.watchedPaths) {
            self.watcher = watcher
            tasks.append(Task.detached {
                for await events in watcher.events {
                    await engine.noteFileEvents(events)
                }
            })
        }
        // The graph was just built (open or restore), so only status is needed.
        await engine.refresh(.everything)
        // Auto-fetch while the project is open, when the owner has it on (Settings / first launch), every
        // `autoFetchMinutes` (15 by default).
        tasks.append(Task { [weak self] in
            while !Task.isCancelled {
                let interval = self?.autoFetchInterval
                try? await Task.sleep(for: .seconds((interval ?? 5) * 60))
                guard !Task.isCancelled, let self else { return }
                if let interval = self.autoFetchInterval, interval > 0, !ProcessInfo.processInfo.isLowPowerModeEnabled,
                   self.syncFlow == nil, self.commitFlow == nil, self.sequenceRun == nil {
                    await self.fetchAll(title: "Auto-fetch", unattended: true)
                }
            }
        })
    }

    private func stopStatus() {
        tasks.forEach { $0.cancel() }
        tasks = []
        watcher?.stop()
        watcher = nil
        if let engine { Task { await engine.stop() } }
        engine = nil
    }

    private func apply(_ snapshot: ProjectStatusSnapshot) {
        status = snapshot
        if case .repository(let path) = selection, snapshot.graph[path] == nil { selection = .all }
        guard snapshot.refreshedAt != nil, !snapshot.isRefreshing else { return }
        // Keep the welcome window's badge for this project current, without rewriting the file for nothing.
        var health = snapshot.health
        var comparable = health
        comparable.asOf = .distantPast
        var previous = lastSavedHealth
        previous?.asOf = .distantPast
        guard comparable != previous else { return }
        health.asOf = snapshot.refreshedAt ?? .now
        lastSavedHealth = health
        appModel?.updateRecent(id, head: snapshot.statuses[""]?.head, submodules: snapshot.graph.summary, health: health)
    }

    /// Coming back to GitFuse: something may have changed while it was in the background (FSEvents covers most of
    /// it; this also catches remote refs and dropped events). At most once every 2 seconds.
    private func applicationBecameActive() {
        let now = ContinuousClock.now
        guard now - lastActivationRefresh > .seconds(2), let engine else { return }
        lastActivationRefresh = now
        Task { await engine.refresh(.everything) }
    }
}
