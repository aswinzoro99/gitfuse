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
    private(set) var states: [PlanStep.ID: PlanStepState] = [:]
    private(set) var output: [PlanStep.ID: String] = [:]
    private(set) var summary: PlanRunSummary?
    /// The plan changed between opening the sheet and pressing Run (someone staged or committed meanwhile).
    private(set) var isOutOfDate = false
    /// New HEAD per repository after the run (short hash), for the "done" view.
    private(set) var newHeads: [String: String] = [:]
    /// Pointer reports as they were when Run was pressed, so the plan keeps showing what it recorded after status
    /// refreshes.
    private(set) var reviewedPointers: [String: PointerReport] = [:]

    @ObservationIgnored private weak var session: ProjectSession?
    @ObservationIgnored private var facts: [String: RepoCommitFacts] = [:]
    @ObservationIgnored private var planRunner: PlanRunner?
    @ObservationIgnored private var listener: Task<Void, Never>?

    init(session: ProjectSession, message: String) {
        self.session = session
        request = CommitRequest(message: message)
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
        let planRunner = PlanRunner(plan: approved, runner: runner,
                                    action: ActionContext(ActionInfo(title: fresh.plan.title), recorder: session.log))
        self.planRunner = planRunner
        await start(planRunner, from: 0)
    }

    func retry() async {
        guard let planRunner, let index = await planRunner.retryIndex else { return }
        await start(planRunner, from: index)
    }

    func stop() {
        guard let planRunner else { return }
        Task { await planRunner.stop() }
    }

    private func start(_ planRunner: PlanRunner, from index: Int) async {
        phase = .running
        summary = nil
        let steps = planRunner.plan.plan.steps
        for step in steps[index...] {
            states[step.id] = .pending
            output[step.id] = nil
        }
        listener?.cancel()
        let events = await planRunner.events()
        listener = Task { [weak self] in
            for await event in events {
                guard let self else { return }
                self.apply(event)
            }
        }
        let result = await planRunner.run(from: index)
        // Pick up anything the event stream hasn't delivered yet.
        states = await planRunner.stepStates
        output = await planRunner.stepOutput
        summary = result
        listener?.cancel()
        if let session {
            let touched = Set(planRunner.plan.plan.stages.map(\.repository))
            await session.refreshAndWait(repositories: touched)
            newHeads = Dictionary(uniqueKeysWithValues: touched.compactMap { path in
                session.status?.statuses[path]?.headCommit.map { (path, String($0.prefix(7))) }
            })
            if result.succeeded { session.commitMessage = "" }
        }
        phase = result.succeeded ? .finished : .stopped
    }

    private func apply(_ event: PlanRunEvent) {
        switch event {
        case .stepStarted(let id):
            states[id] = .running
        case .output(let id, let text):
            output[id, default: ""] += text
        case .stepFinished(let id, let state):
            states[id] = state
        case .finished:
            break
        }
    }

    // MARK: Derived

    /// 1-based position of a step in the plan.
    func number(of step: PlanStep) -> Int {
        (displayPlan?.steps.firstIndex { $0.id == step.id } ?? 0) + 1
    }

    var failedStep: PlanStep? {
        guard let id = summary?.failedStep else { return nil }
        return displayPlan?.steps.first { $0.id == id }
    }

    var completedSteps: Int {
        states.values.filter { if case .succeeded = $0 { true } else { false } }.count
    }

    func state(of stage: PlanStage) -> PlanStepState {
        let stepStates = stage.steps.map { states[$0.id] ?? .pending }
        if let failed = stepStates.first(where: { if case .failed = $0 { true } else { false } }) { return failed }
        if stepStates.contains(.running) { return .running }
        if stepStates.allSatisfy({ if case .succeeded = $0 { true } else { false } }) {
            let total = stepStates.reduce(0.0) { sum, state in
                if case .succeeded(let duration) = state { sum + duration } else { sum }
            }
            return .succeeded(duration: total)
        }
        if stepStates.contains(.notRun) { return .notRun }
        return .pending
    }
}

extension ProjectSession {
    /// Opens the commit plan for what's checked.
    func beginCommit() {
        guard commitFlow == nil else { return }
        let flow = CommitFlow(session: self, message: commitMessage)
        commitFlow = flow
        Task { await flow.prepare() }
    }

    /// Repositories that would commit right now with the message box's text (for the button's label).
    var commitCandidates: [String] {
        guard let status else { return [] }
        return CommitPlanner.includedRepositories(status, request: CommitRequest(message: commitMessage))
    }
}
