import Foundation
import GitFuseCore
import Observation

/// One run of a sequence: values for its variables, the dry run, then step by step, waiting at pauses and before
/// pulls and pushes. Every command goes under one Command log action ("Start feature branch — 10:12").
@MainActor @Observable
final class SequenceRun: Identifiable {
    enum Phase: Equatable {
        /// Values and the dry run ("What will run"); nothing has run.
        case review
        case running
        /// Waiting for the owner at a pause, or to confirm a pull/push.
        case waiting
        case finished
        case stopped
    }

    enum StepState: Equatable {
        case pending, running, waiting, done, skipped
        case failed(String)
    }

    let id = UUID()
    let sequence: GitSequence
    var values: [String: String] {
        didSet { if phase == .review { expand() } }
    }
    private(set) var phase: Phase = .review
    private(set) var expanded: [ExpandedStep] = []
    private(set) var stepStates: [UUID: StepState] = [:]
    /// Plan runs per git/pull/push step (for command-level status in the sheet).
    private(set) var controllers: [UUID: PlanRunController] = [:]
    /// The pull/push plan waiting for confirmation, with its checks.
    private(set) var pendingSync: SyncDraft?
    /// A push or destructive git step waiting for confirmation.
    private(set) var pendingSteps: [PlanStep]?
    var confirmedDestructive = false
    private(set) var currentStep: UUID?

    @ObservationIgnored private weak var session: ProjectSession?
    @ObservationIgnored private var waiter: CheckedContinuation<Bool, Never>?
    @ObservationIgnored private var stopRequested = false
    @ObservationIgnored private let action: ActionInfo
    /// Something was pushed during the run, so it can't be offered for undo ("until you push").
    @ObservationIgnored private var pushed = false

    init(sequence: GitSequence, session: ProjectSession) {
        self.sequence = sequence
        self.session = session
        values = Dictionary(uniqueKeysWithValues: sequence.variables.map { ($0, sequence.lastValues[$0] ?? "") })
        action = ActionInfo(title: "\(sequence.name) — \(Format.clock(.now))")
        expand()
    }

    var problems: [String: String] { SequenceExpander.validate(values, for: sequence) }

    var hasDestructiveSteps: Bool {
        expanded.contains { step in
            if case .git(let steps) = step.body { steps.contains { $0.effectiveRisk == .destructive } } else { false }
        }
    }

    var canStart: Bool { problems.isEmpty && (!hasDestructiveSteps || confirmedDestructive) && !expanded.isEmpty }

    private func expand() {
        guard let session, let graph = session.graph else { return }
        let branches = (session.status?.statuses ?? [:]).compactMapValues(\.branch)
        expanded = SequenceExpander.expand(sequence, graph: graph, branches: branches, values: values, settings: session.settings)
    }

    // MARK: Running

    func start() async {
        guard canStart, let session else { return }
        expand()
        session.rememberRun(of: sequence, values: values)
        phase = .running
        stepStates = Dictionary(uniqueKeysWithValues: expanded.map { ($0.id, StepState.pending) })
        // One undo point for the run's git steps (pulls and pushes inside it are planned as they come).
        let gitSteps = expanded.flatMap { step -> [PlanStep] in if case .git(let steps) = step.body { steps } else { [] } }
        let undoPoint = await session.saveUndoPoint(for: Plan(title: action.title, projectRoot: session.root, steps: gitSteps),
                                                    action: ActionContext(action, recorder: session.log))
        var succeeded = true
        for step in expanded {
            if stopRequested { break }
            currentStep = step.id
            stepStates[step.id] = .running
            let outcome = await run(step)
            if stopRequested { stepStates[step.id] = .skipped; break }
            switch outcome {
            case .success:
                stepStates[step.id] = .done
            case .skipped:
                stepStates[step.id] = .skipped
            case .failure(let message):
                stepStates[step.id] = .failed(message)
                if step.step.onFailure == .stop {
                    succeeded = false
                    stopRequested = true
                }
            }
        }
        for step in expanded where stepStates[step.id] == .pending { stepStates[step.id] = .skipped }
        currentStep = nil
        if !pushed { await session.offerUndo(undoPoint) }
        session.finishRun(of: sequence, succeeded: succeeded && !stopRequested)
        phase = succeeded && !stopRequested ? .finished : .stopped
    }

    private enum Outcome {
        case success, skipped
        case failure(String)
    }

    private func run(_ step: ExpandedStep) async -> Outcome {
        guard let session, let runner = session.appModelRunner else { return .failure("git isn't available") }
        let context = ActionContext(action, recorder: session.log)
        switch step.body {
        case .pause:
            return await wait() ? .success : .skipped
        case .action(.fetchAll):
            await session.fetchAll(title: action.title)
            return session.fetchFailures.isEmpty ? .success
                : .failure("Fetch failed in \(session.fetchFailures.keys.sorted().map { $0.isEmpty ? session.name : $0 }.joined(separator: ", "))")
        case .action(.pullAll), .action(.push):
            let isPush = { if case .action(.push) = step.body { true } else { false } }()
            await session.refreshAndWait(repositories: Set(session.graph?.initialized.map(\.path) ?? []))
            guard let snapshot = session.status else { return .failure("No status") }
            let draft = isPush
                ? await PushPlanner.draft(snapshot, runner: runner, action: context, rootName: session.name, settings: session.settings)
                : await PullPlanner.draft(snapshot, runner: runner, action: context, rootName: session.name, settings: session.settings,
                                          afterUpdate: session.settings.afterUpdateTool(projectRoot: session.root))
            if draft.isEmpty { return .success }
            if draft.isBlocked {
                return .failure(draft.checks.filter { $0.level == .blocked }.map(\.title).joined(separator: "; "))
            }
            pendingSync = draft
            let confirmed = await wait()
            pendingSync = nil
            guard confirmed else { return .skipped }
            return await execute(draft.plan, step: step, runner: runner, context: context)
        case .git(let steps):
            if steps.isEmpty { return .skipped }
            if step.step.alwaysAsks {
                pendingSteps = steps
                let confirmed = await wait()
                pendingSteps = nil
                guard confirmed else { return .skipped }
            }
            if step.step.onFailure == .continue {
                // Each repo on its own, so one failure doesn't stop the others.
                var failures: [String] = []
                for planStep in steps {
                    if case .failure(let message) = await execute(Plan(title: step.step.title, projectRoot: session.root, steps: [planStep]),
                                                                  step: step, runner: runner, context: context) {
                        failures.append(message)
                    }
                }
                return failures.isEmpty ? .success : .failure(failures.joined(separator: "\n"))
            }
            return await execute(Plan(title: step.step.title, projectRoot: session.root, steps: steps), step: step, runner: runner,
                                 context: context)
        }
    }

    private func execute(_ plan: Plan, step: ExpandedStep, runner: GitRunner, context: ActionContext) async -> Outcome {
        guard let approved = try? plan.approve(confirmingDestructiveSteps: confirmedDestructive) else {
            return .failure("Destructive steps need confirmation.")
        }
        let controller = PlanRunController(approved: approved, gitRunner: runner, action: context)
        controllers[step.id] = controller
        let summary = await controller.run()
        let pushedNow = plan.steps.contains { step in
            guard CommandClassifier.classify(step.arguments).subcommand == "push", case .succeeded? = controller.states[step.id] else { return false }
            return true
        }
        if pushedNow {
            pushed = true
        }
        await session?.refreshAndWait(repositories: Set(plan.steps.map(\.repository)))
        if summary.succeeded { return .success }
        if let failed = controller.failedStep, case .failed(let error, _)? = controller.states[failed.id] {
            return .failure(error.message)
        }
        return .failure("Stopped")
    }

    private func wait() async -> Bool {
        phase = .waiting
        stepStates[currentStep ?? UUID()] = .waiting
        let result = await withCheckedContinuation { continuation in waiter = continuation }
        phase = .running
        return result
    }

    /// Continue at a pause, or confirm the pull/push.
    func proceed() {
        waiter?.resume(returning: true)
        waiter = nil
    }

    /// Skip the waiting step (the run continues with the next one).
    func skip() {
        waiter?.resume(returning: false)
        waiter = nil
    }

    func stop() {
        stopRequested = true
        for controller in controllers.values where controller.isRunning { controller.stop() }
        waiter?.resume(returning: false)
        waiter = nil
    }
}

extension ProjectSession {
    func startSequence(_ sequence: GitSequence, values: [String: String]? = nil, runImmediately: Bool = false) {
        guard sequenceRun == nil, commitFlow == nil, syncFlow == nil else { return }
        let run = SequenceRun(sequence: sequence, session: self)
        if let values { run.values.merge(values) { _, new in new } }
        sequenceRun = run
        if runImmediately, run.canStart { Task { await run.start() } }
    }

    func rememberRun(of sequence: GitSequence, values: [String: String]) {
        guard let index = sequences.firstIndex(where: { $0.id == sequence.id }) else { return }
        sequences[index].lastValues = values
        saveSequences()
    }

    func finishRun(of sequence: GitSequence, succeeded: Bool) {
        guard let index = sequences.firstIndex(where: { $0.id == sequence.id }) else { return }
        sequences[index].lastRun = .now
        sequences[index].lastRunSucceeded = succeeded
        saveSequences()
    }

    func loadSequences() {
        sequences = SequenceStore(paths: paths).load(project: id)
    }

    func saveSequences() {
        try? SequenceStore(paths: paths).save(sequences, project: id)
    }
}
