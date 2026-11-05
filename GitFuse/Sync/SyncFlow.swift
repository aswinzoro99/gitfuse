import Foundation
import GitFuseCore
import Observation

/// Pull all or Push…: fetches/checks first, shows the checks and the order, runs the plan, and (for a rejected push)
/// explains why and offers a fix plan.
@MainActor @Observable
final class SyncFlow: Identifiable {
    enum Kind {
        case pull
        case push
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

    init(session: ProjectSession, kind: Kind) {
        self.session = session
        self.kind = kind
        phase = .preparing(kind == .pull ? "Fetching every repository…" : "Checking what would be pushed…")
    }

    var title: String { kind == .pull ? "Pull all" : "Push" }

    func prepare() async {
        guard let session, let runner = session.appModelRunner else { return }
        if kind == .pull {
            phase = .preparing("Fetching every repository…")
            await session.fetchAll(title: "Fetch all (before pulling)")
        }
        phase = .preparing(kind == .pull ? "Working out the pull…" : "Checking what would be pushed…")
        await recheck(runner: runner)
    }

    private func recheck(runner: GitRunner) async {
        guard let session else { return }
        await session.refreshAndWait(repositories: Set(session.graph?.initialized.map(\.path) ?? []))
        guard let snapshot = session.status else { return }
        let action = ActionContext(.background(kind == .pull ? "Plan the pull" : "Check before pushing"), recorder: session.log)
        draft = kind == .pull
            ? await PullPlanner.draft(snapshot, runner: runner, action: action, rootName: session.name, settings: session.settings)
            : await PushPlanner.draft(snapshot, runner: runner, action: action, rootName: session.name, notSecrets: notSecrets,
                                      settings: session.settings)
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
              let approved = try? draft.plan.approve()
        else { return }
        let action = ActionContext(ActionInfo(title: draft.plan.title), recorder: session.log)
        phase = .running
        undoPoint = await session.saveUndoPoint(for: draft.plan, action: action)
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
        await session.refreshAndWait(repositories: Set(session.graph?.initialized.map(\.path) ?? []))
        if kind == .push, result.succeeded {
            session.undoOffer = nil  // "Undo stays available until you push"
        } else {
            await session.offerUndo(undoPoint)
        }
        phase = result.succeeded ? .finished : .stopped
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
    /// Fetches every initialized repository (a network action, always logged), then refreshes status.
    /// - Parameter unattended: Auto-fetch: a shorter time limit, since nobody is there to cancel a stalled fetch.
    func fetchAll(title: String = "Fetch all", unattended: Bool = false) async {
        guard let runner = appModelRunner, let graph, !isFetching else { return }
        isFetching = true
        defer { isFetching = false }
        let failures = await Fetcher.fetchAll(graph.initialized.map(\.path).filter { !settings.isLeftAlone($0) }, root: root, runner: runner,
                                              action: ActionContext(ActionInfo(title: title), recorder: log),
                                              timeout: unattended ? Fetcher.unattendedTimeout : Fetcher.attendedTimeout)
        fetchFailures = failures
        lastFetchAttempt = .now
        await refreshAfterFetch()
    }

    func beginSync(_ kind: SyncFlow.Kind) {
        guard syncFlow == nil, commitFlow == nil else { return }
        let flow = SyncFlow(session: self, kind: kind)
        syncFlow = flow
        Task { await flow.prepare() }
    }
}
