import Foundation
import GitFuseCore
import Observation

/// Pull, Push…, Sync / Update / Set up submodules: fetches/checks first, shows the checks and the order, runs the plan,
/// and (for a rejected push) explains why and offers a fix plan. Acts on the sidebar selection (`scope`).
@MainActor @Observable
final class SyncFlow: Identifiable {
    enum Kind {
        case pull
        case push
        /// Every submodule at the commit its parent uses, on its branch (`git submodule update`, done carefully).
        case sync
        /// Every submodule to the newest commit of the branch it follows, staged in its parent.
        case update
        /// Submodules that were never downloaded (`git submodule update --init`).
        case setUp
    }

    enum Phase: Equatable {
        case preparing(String)
        case review
        case running
        case finished
        case stopped
    }

    let id = UUID()
    let kind: Kind
    /// The repository the action is limited to (sidebar selection); nil for the whole project.
    let scope: String?
    /// Run the project's "after versions change" command (e.g. flutter pub get) at the end; the owner can turn it off
    /// for this run.
    var runsAfterUpdate = true
    private(set) var phase: Phase
    private(set) var draft: SyncDraft?
    private(set) var execution: PlanRunController?
    /// Secrets the owner marked as not secrets (this push only).
    private(set) var notSecrets: Set<SyncCheck.Kind> = []
    private(set) var checkedAt: Date?

    /// A push the remote rejected because it has commits the branch doesn't.
    private(set) var rejection: PushRejection?
    var strategy: PushRejection.Strategy = .rebase
    private(set) var fixExecution: PlanRunController?

    @ObservationIgnored private weak var session: ProjectSession?

    @ObservationIgnored private var undoPoint: UndoPoint?

    init(session: ProjectSession, kind: Kind, scope: String?) {
        self.session = session
        self.kind = kind
        self.scope = scope
        phase = .preparing("Getting ready…")
    }

    /// The scope's display name ("android-app", "libs/core"), nil for the whole project.
    var scopeName: String? { scope.map { $0.isEmpty ? (session?.name ?? "") : $0 } }

    /// The plan's last step runs the project's after-update command.
    var hasAfterUpdateStep: Bool { draft?.plan.steps.contains { $0.tool != nil } ?? false }

    /// The plan as it will run (without the after-update step when the owner turned it off).
    var runnablePlan: Plan? {
        guard var plan = draft?.plan else { return nil }
        if !runsAfterUpdate { plan.stages.removeAll { stage in stage.steps.contains { $0.tool != nil } } }
        return plan
    }

    func prepare() async {
        guard let session, let runner = session.appModelRunner else { return }
        switch kind {
        case .pull:
            phase = .preparing(scope == nil ? "Fetching every repository…" : "Fetching \(scopeName ?? "")…")
            await session.fetchAll(title: "Fetch (before pulling)", only: scope.map { [$0] })
        case .update:
            let submodules = session.activeRepositories.filter { path in
                !path.isEmpty && (scope == nil || scope == "" || path == scope)
            }
            phase = .preparing(submodules.count == 1 ? "Checking \(submodules[0])'s remote…"
                               : "Checking \(submodules.count) submodules' remotes, 8 at a time…")
            await session.fetchAll(title: "Fetch submodules (before updating)", only: submodules)
        case .push, .sync, .setUp:
            break
        }
        phase = .preparing(preparingMessage)
        await recheck(runner: runner)
        // Sync: fetch only the submodules that don't have the commit their parent uses yet, then plan again.
        if kind == .sync, let missing = draft?.checks.compactMap({ check -> String? in
            if case .fetchFailed(let repository) = check.kind { repository } else { nil }
        }), !missing.isEmpty {
            phase = .preparing(missing.count == 1 ? "Fetching \(missing[0])…" : "Fetching \(missing.count) submodules…")
            await session.fetchAll(title: "Fetch (before syncing)", only: missing)
            phase = .preparing(preparingMessage)
            await recheck(runner: runner)
        }
    }

    private var preparingMessage: String {
        switch kind {
        case .pull: "Working out the pull…"
        case .push: "Checking what would be pushed…"
        case .sync: "Comparing each submodule with the commit its parent uses…"
        case .update: "Working out the update…"
        case .setUp: "Finding submodules that aren't initialized…"
        }
    }

    private func recheck(runner: GitRunner) async {
        guard let session else { return }
        await session.refreshAndWait(repositories: Set(session.graph?.initialized.map(\.path) ?? []))
        guard let snapshot = session.status else { return }
        let action = ActionContext(.background(preparingMessage), recorder: session.log)
        let settings = session.settings
        let afterUpdate = settings.afterUpdateTool(projectRoot: session.root)
        let name = session.name
        switch kind {
        case .pull:
            draft = await PullPlanner.draft(snapshot, runner: runner, action: action, rootName: name, settings: settings,
                                            only: scope, afterUpdate: afterUpdate)
        case .push:
            draft = await PushPlanner.draft(snapshot, runner: runner, action: action, rootName: name, notSecrets: notSecrets,
                                            settings: settings, only: scope)
        case .sync:
            draft = await SubmoduleSyncPlanner.draft(snapshot, runner: runner, action: action, rootName: name, settings: settings,
                                                     only: scope, afterUpdate: afterUpdate)
        case .update:
            draft = await SubmoduleUpdatePlanner.draft(snapshot, runner: runner, action: action, rootName: name,
                                                       settings: settings, only: scope, afterUpdate: afterUpdate)
        case .setUp:
            let plan = SubmoduleSetupPlanner.plan(snapshot.graph, rootName: name, settings: settings, only: scope)
            draft = SyncDraft(plan: plan, checks: plan.steps.isEmpty
                ? [SyncCheck(kind: .nothingToDo, level: .passed, title: "Every submodule is set up", detail: "Nothing to download.")]
                : [])
        }
        checkedAt = .now
        phase = .review
    }

    func markNotSecret(_ kind: SyncCheck.Kind) {
        notSecrets.insert(kind)
        guard let runner = session?.appModelRunner else { return }
        phase = .preparing("Checking again…")
        Task { await recheck(runner: runner) }
    }

    // MARK: Running

    func run() async {
        guard let session, let runner = session.appModelRunner, let draft, !draft.isBlocked, !draft.isEmpty,
              let plan = runnablePlan, let approved = try? plan.approve()
        else { return }
        let action = ActionContext(ActionInfo(title: plan.title), recorder: session.log)
        phase = .running
        if kind != .setUp { undoPoint = await session.saveUndoPoint(for: plan, action: action) }
        let execution = PlanRunController(approved: approved, gitRunner: runner, action: action)
        self.execution = execution
        let result = await execution.run()
        await finish(execution, result)
    }

    func retry() async {
        guard let execution else { return }
        phase = .running
        rejection = nil
        guard let result = await execution.retry() else { return }
        await finish(execution, result)
    }

    func stop() {
        execution?.stop()
        fixExecution?.stop()
    }

    private func finish(_ execution: PlanRunController, _ result: PlanRunSummary) async {
        guard let session else { return }
        if kind == .push, let failed = execution.failedStep, failed.arguments.first == "push", let runner = session.appModelRunner {
            rejection = await PushRejection.analyze(
                repository: failed.repository, pushStep: failed, root: session.root, runner: runner,
                action: ActionContext(ActionInfo(title: "Check the rejected push"), recorder: session.log)
            )
        }
        if kind == .setUp {
            // New repositories: find them again (their own submodules too) before reading status.
            await session.rebuildTree()
        }
        await session.refreshAndWait(repositories: Set(session.graph?.initialized.map(\.path) ?? []))
        if kind == .push, result.succeeded {
            session.undoOffer = nil  // "Undo stays available until you push"
        } else {
            await session.offerUndo(undoPoint)
        }
        phase = result.succeeded ? .finished : .stopped
        await closeIfClean()
    }

    /// A run that finished with nothing to report closes its sheet: a toast says what happened (with Undo when
    /// there's something to undo), and every command is in the Command log. Warnings keep the sheet open to be read.
    private func closeIfClean() async {
        guard phase == .finished, let session, session.syncFlow === self, !(draft?.hasWarnings ?? false) else { return }
        try? await Task.sleep(for: .milliseconds(900))
        guard session.syncFlow === self, phase == .finished else { return }
        session.syncFlow = nil
        if session.undoOffer == nil, let plan = execution?.plan {
            session.showNotice(doneTitle, commandLine: plan.steps.map(\.commandLine).joined(separator: "  &&  "))
        }
    }

    private var doneTitle: String {
        let stages = execution?.plan.stages.count ?? 0
        return switch kind {
        case .push: "Pushed \(stages == 1 ? "1 repository" : "\(stages) repositories")"
        case .pull: "Pulled"
        case .sync: "Submodules updated"
        case .update: "Submodules updated to the latest remote commits"
        case .setUp: "Submodules initialized"
        }
    }

    /// Runs the rejected push's fix (rebase or merge, then the same push), then the rest of the original plan.
    func runFix() async {
        guard let session, let runner = session.appModelRunner, let rejection,
              let plan = rejection.fixPlans[strategy], let approved = try? plan.approve()
        else { return }
        let fix = PlanRunController(approved: approved, gitRunner: runner,
                                    action: ActionContext(ActionInfo(title: plan.title), recorder: session.log))
        fixExecution = fix
        phase = .running
        let result = await fix.run()
        await session.refreshAndWait(repositories: [rejection.repository])
        guard result.succeeded else {
            phase = .stopped
            return
        }
        self.rejection = nil
        fixExecution = nil
        // The fix pushed the rejected repository; continue with whatever came after it.
        if let execution, let failed = execution.failedStep,
           let index = execution.plan.steps.firstIndex(where: { $0.id == failed.id }), index + 1 < execution.plan.steps.count {
            phase = .running
            let rest = await execution.run(from: index + 1)
            await finish(execution, rest)
        } else {
            phase = .finished
            await closeIfClean()
        }
    }
}

extension SyncFlow: PlanProgressSource {
    var states: [PlanStep.ID: PlanStepState] { execution?.states ?? [:] }
    var output: [PlanStep.ID: String] { execution?.output ?? [:] }
    var isReviewing: Bool {
        if case .preparing = phase { return true }
        return phase == .review
    }
}

extension ProjectSession {
    /// Fetches every initialized repository, or just `only` (a network action, always logged), in parallel, then
    /// refreshes status.
    /// - Parameter unattended: Auto-fetch: a shorter time limit, since nobody is there to cancel a stalled fetch.
    func fetchAll(title: String = "Fetch all", only: [String]? = nil, unattended: Bool = false) async {
        guard let runner = appModelRunner, graph != nil, !isFetching else { return }
        isFetching = true
        defer { isFetching = false }
        let repositories = activeRepositories.filter { only?.contains($0) ?? true }
        let failures = await Fetcher.fetchAll(repositories, root: root, runner: runner,
                                              action: ActionContext(ActionInfo(title: title), recorder: log),
                                              timeout: unattended ? Fetcher.unattendedTimeout : Fetcher.attendedTimeout)
        if only == nil {
            fetchFailures = failures
        } else {
            for repository in repositories { fetchFailures[repository] = failures[repository] }
        }
        lastFetchAttempt = .now
        await refreshAfterFetch()
    }

    /// The repository the sidebar selects (the toolbar and menu actions act on it), nil for All repos.
    var actionScope: String? {
        if case .repository(let path)? = selection, graph?[path] != nil { return path }
        return nil
    }

    /// "all", or the selected repository's name, for button titles ("Pull all", "Pull libs/core").
    var actionScopeName: String {
        actionScope.map { $0.isEmpty ? name : $0 } ?? "all"
    }

    /// Opens Pull / Push / Sync / Update / Set up for the sidebar selection.
    func beginSync(_ kind: SyncFlow.Kind, scope: String?? = nil) {
        guard syncFlow == nil, commitFlow == nil else { return }
        let flow = SyncFlow(session: self, kind: kind, scope: scope ?? actionScope)
        syncFlow = flow
        Task { await flow.prepare() }
    }

    /// The selected submodule's path for Sync / Update titles; nil when the selection is All repos or the parent
    /// (then they cover every submodule).
    var submoduleScopeName: String? {
        guard let scope = actionScope, !scope.isEmpty else { return nil }
        return scope
    }

    /// Whether the project has submodules (Sync / Update / Set up only make sense then).
    var hasSubmodules: Bool { !(graph?.submodules.isEmpty ?? true) }
}
