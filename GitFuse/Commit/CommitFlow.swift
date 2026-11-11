import Foundation
import GitFuseCore
import Observation

/// One commit, from "Commit…" to done: builds the plan, lets the owner pick fixes and edit messages, re-checks
/// everything right before running, runs it step by step, and retries from a failed step.
@MainActor @Observable
final class CommitFlow: Identifiable {
    enum Phase: Equatable {
        case preparing
        case review
        case running
        case finished
        /// Stopped at a failed step (or by the owner).
        case stopped
    }

    let id = UUID()
    private(set) var phase: Phase = .preparing
    var request: CommitRequest {
        didSet { if phase == .review { rebuild() } }
    }
    private(set) var draft: CommitDraft?
    /// The plan that ran (frozen when Run was pressed).
    private(set) var runningPlan: Plan?
    /// Runs the approved plan once Run is pressed.
    private(set) var execution: PlanRunController?
    /// The plan changed between opening the sheet and pressing Run (someone staged or committed meanwhile).
    private(set) var isOutOfDate = false
    /// New HEAD per repository after the run (short hash), for the "done" view.
    private(set) var newHeads: [String: String] = [:]
    /// Pointer reports as they were when Run was pressed, so the plan keeps showing what it recorded after status
    /// refreshes.
    private(set) var reviewedPointers: [String: PointerReport] = [:]

    @ObservationIgnored private weak var session: ProjectSession?
    /// Commit & Push: open Push when the commit is done.
    var pushAfterwards = false

    @ObservationIgnored private var undoPoint: UndoPoint?
    @ObservationIgnored private var facts: [String: RepoCommitFacts] = [:]

    init(session: ProjectSession, message: String) {
        self.session = session
        // Submodules left alone in Project settings start out left out of the commit (the owner can still add them).
        request = CommitRequest(message: message,
                                excluded: Set(session.graph?.initialized.map(\.path).filter { session.settings.isLeftAlone($0) } ?? []))
    }

    var displayPlan: Plan? { runningPlan ?? draft?.plan }

    /// The pointer report to show for a submodule: frozen once the plan runs.
    func pointerReport(_ submodule: String, live: ProjectStatusSnapshot?) -> PointerReport? {
        runningPlan != nil ? reviewedPointers[submodule] : live?.pointers[submodule]
    }

    /// Probes the repositories that can take part, then builds the first draft.
    func prepare() async {
        guard let session, let runner = session.appModelRunner, let snapshot = session.status else { return }
        let candidates = Self.relevantRepositories(snapshot)
        facts = await CommitProbe.facts(for: candidates, snapshot: snapshot, runner: runner,
                                        action: ActionContext(.background("Check before committing"), recorder: session.log))
        phase = .review
        rebuild()
    }

    /// Staged repositories, plus every ancestor (they may record pointers) and every repo with a detached HEAD.
    private static func relevantRepositories(_ snapshot: ProjectStatusSnapshot) -> [String] {
        var paths = Set(CommitPlanner.stagedRepositories(snapshot))
        for path in Array(paths) { paths.formUnion(snapshot.graph.ancestry(of: path)) }
        return Array(paths)
    }

    /// A commit in one repository with nothing to fix or review runs straight away, like other git clients: the
    /// click is the approval, the toast shows what ran and offers Undo. Settings › Safety can bring the card back.
    var runsWithoutCard: Bool {
        guard let draft, !UserDefaults.standard.bool(forKey: PreferenceKey.planCardsForSimpleActions) else { return false }
        return draft.stages.count == 1 && !draft.isBlocked && draft.items.allSatisfy { $0.level == .passed }
    }

    func rebuild() {
        guard let session, let snapshot = session.status else { return }
        draft = CommitPlanner.draft(snapshot, facts: facts, request: request, rootName: session.name)
    }

    // MARK: Running

    /// Re-reads status and facts, and runs only if the plan is still the same as what the owner reviewed.
    func run() async {
        guard let session, let runner = session.appModelRunner, let reviewed = draft, !reviewed.isBlocked else { return }
        isOutOfDate = false
        await session.refreshAndWait(repositories: Set(reviewed.stages.map(\.repository)))
        guard let snapshot = session.status else { return }
        let candidates = Self.relevantRepositories(snapshot)
        facts = await CommitProbe.facts(for: candidates, snapshot: snapshot, runner: runner,
                                        action: ActionContext(.background("Check before committing"), recorder: session.log))
        let fresh = CommitPlanner.draft(snapshot, facts: facts, request: request, rootName: session.name)
        guard fresh.plan.steps.map(\.gitArguments) == reviewed.plan.steps.map(\.gitArguments), !fresh.isBlocked else {
            draft = fresh
            isOutOfDate = true
            return
        }
        guard let approved = try? fresh.plan.approve() else { return }
        draft = fresh
        runningPlan = fresh.plan
        reviewedPointers = snapshot.pointers
        let action = ActionContext(ActionInfo(title: fresh.plan.title), recorder: session.log)
        phase = .running
        undoPoint = await session.saveUndoPoint(for: fresh.plan, action: action)
        let execution = PlanRunController(approved: approved, gitRunner: runner, action: action)
        self.execution = execution
        await finish(execution, await runWithPhase { await execution.run() })
    }

    func retry() async {
        guard let execution else { return }
        guard let result = await runWithPhase({ await execution.retry() }) else { return }
        await finish(execution, result)
    }

    func stop() {
        execution?.stop()
    }

    private func runWithPhase<Result>(_ work: () async -> Result) async -> Result {
        phase = .running
        return await work()
    }

    private func finish(_ execution: PlanRunController, _ result: PlanRunSummary) async {
        if let session {
            let touched = Set(execution.plan.stages.map(\.repository))
            await session.refreshAndWait(repositories: touched)
            newHeads = Dictionary(uniqueKeysWithValues: touched.compactMap { path in
                session.status?.statuses[path]?.headCommit.map { (path, String($0.prefix(7))) }
            })
            if result.succeeded { session.commitMessage = "" }
            await session.offerUndo(undoPoint)
        }
        phase = result.succeeded ? .finished : .stopped
        // Done: the card closes by itself (the toast says what happened and offers Undo and Push; every command is
        // in the Command log). A stopped run stays open with git's output and Retry.
        guard result.succeeded, let session else { return }
        if session.commitFlow === self {
            try? await Task.sleep(for: .milliseconds(700))
            if session.commitFlow === self { session.commitFlow = nil }
            try? await Task.sleep(for: .milliseconds(300))
        }
        // Commit & Push: open Push (its checks and review are the confirmation).
        if pushAfterwards { session.beginSync(.push, scope: .some(nil)) }
    }

    // MARK: Derived

    var states: [PlanStep.ID: PlanStepState] { execution?.states ?? [:] }
    var output: [PlanStep.ID: String] { execution?.output ?? [:] }
    var summary: PlanRunSummary? { execution?.summary }

    /// 1-based position of a step in the plan.
    func number(of step: PlanStep) -> Int {
        (displayPlan?.steps.firstIndex { $0.id == step.id } ?? 0) + 1
    }

    var failedStep: PlanStep? { execution?.failedStep }
    var completedSteps: Int { execution?.completedSteps ?? 0 }
}

extension CommitFlow: PlanProgressSource {
    var isReviewing: Bool { phase == .review || phase == .preparing }
}

extension ProjectSession {
    /// Opens the commit plan for what's checked (and, with `thenPush`, Push once it's committed).
    ///
    /// With nothing checked it commits every change the list shows (VS Code's "smart commit"): they're staged first.
    /// A commit in one repository with nothing to fix runs straight away; anything else opens its plan card.
    func beginCommit(thenPush: Bool = false) {
        guard commitFlow == nil, !isCommitting else { return }
        isCommitting = true
        Task {
            defer { isCommitting = false }
            let hasSummary = !CommitMessageParts(commitMessage).subject.trimmingCharacters(in: .whitespaces).isEmpty
            if commitCandidates.isEmpty, hasSummary {
                let rows = visibleChangeRows.filter(\.canToggle)
                guard !rows.isEmpty else { return }
                setStaged(rows, staged: true)
                await indexWritesFinished()
                await refreshAndWait(repositories: Set(rows.map(\.id.repository)))
            }
            let flow = CommitFlow(session: self, message: commitMessage)
            flow.pushAfterwards = thenPush
            await flow.prepare()
            if flow.runsWithoutCard {
                await flow.run()
                if flow.phase == .finished { return }
            }
            // The plan card: several repositories, something to fix or review, or a run that stopped.
            commitFlow = flow
        }
    }

    /// Changes the list shows that Commit would take when nothing is checked.
    var commitAllCount: Int {
        commitCandidates.isEmpty ? visibleChangeRows.filter(\.canToggle).count : 0
    }

    /// The repository Amend works on: the sidebar's selection, or the parent for All repos.
    var amendRepository: String { actionScope ?? "" }
    var amendRepositoryName: String { repositoryName(amendRepository) }

    /// Turning Amend on checks the last commit isn't pushed and loads its message (as other clients do).
    func setAmend(_ on: Bool) {
        guard on else {
            amendLastCommit = false
            if commitMessage == amendLoadedMessage { commitMessage = "" }
            return
        }
        let repository = amendRepository
        ifNotPushed(after: "HEAD~1", in: repository, what: "Amending the last commit") { [weak self] in
            guard let self, let runner = appModelRunner else { return }
            Task {
                let message = await HistoryLoader.message(of: "HEAD", repository: repository, root: self.root, runner: runner,
                                                          action: ActionContext(.background("Read the last commit's message"), recorder: self.log))
                self.amendLastCommit = true
                if self.commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let message {
                    self.commitMessage = message.trimmingCharacters(in: .whitespacesAndNewlines)
                    self.amendLoadedMessage = self.commitMessage
                }
            }
        }
    }

    /// The Amend plan card: `git commit --amend -m <message>`, including what's staged in that repository.
    func beginAmend() {
        let message = commitMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return }
        present(.amend(message: message), in: amendRepository) { [weak self] result in
            guard result.succeeded, let self else { return }
            self.amendLastCommit = false
            self.commitMessage = ""
        }
    }

    /// Repositories that would commit right now with the message box's text (for the button's label).
    var commitCandidates: [String] {
        guard let status else { return [] }
        return CommitPlanner.includedRepositories(status, request: CommitRequest(message: commitMessage))
    }
}
