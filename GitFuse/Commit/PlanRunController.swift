import Foundation
import GitFuseCore
import Observation

/// Runs one approved plan for a sheet and mirrors its progress on the main actor (step states, live output,
/// the summary). Shared by commit, pull, push and fix plans.
@MainActor @Observable
final class PlanRunController {
    let plan: Plan
    private(set) var states: [PlanStep.ID: PlanStepState]
    private(set) var output: [PlanStep.ID: String] = [:]
    private(set) var summary: PlanRunSummary?
    private(set) var isRunning = false

    @ObservationIgnored private let runner: PlanRunner
    @ObservationIgnored private var listener: Task<Void, Never>?

    init(approved: ApprovedPlan, gitRunner: GitRunner, action: ActionContext) {
        plan = approved.plan
        runner = PlanRunner(plan: approved, runner: gitRunner, action: action)
        states = Dictionary(uniqueKeysWithValues: approved.plan.steps.map { ($0.id, PlanStepState.pending) })
    }

    @discardableResult
    func run(from index: Int = 0) async -> PlanRunSummary {
        isRunning = true
        summary = nil
        for step in plan.steps[index...] {
            states[step.id] = .pending
            output[step.id] = nil
        }
        listener?.cancel()
        let events = await runner.events()
        listener = Task { [weak self] in
            for await event in events {
                guard let self else { return }
                switch event {
                case .stepStarted(let id): self.states[id] = .running
                case .output(let id, let text): self.output[id, default: ""] += text
                case .stepFinished(let id, let state): self.states[id] = state
                case .finished: break
                }
            }
        }
        let result = await runner.run(from: index)
        states = await runner.stepStates
        output = await runner.stepOutput
        listener?.cancel()
        summary = result
        isRunning = false
        return result
    }

    /// Runs again from the step that failed (or the first that didn't run).
    func retry() async -> PlanRunSummary? {
        guard let index = await runner.retryIndex else { return nil }
        return await run(from: index)
    }

    func stop() {
        Task { await runner.stop() }
    }

    // MARK: Derived

    func number(of step: PlanStep) -> Int {
        (plan.steps.firstIndex { $0.id == step.id } ?? 0) + 1
    }

    var failedStep: PlanStep? {
        guard let id = summary?.failedStep else { return nil }
        return plan.steps.first { $0.id == id }
    }

    var completedSteps: Int {
        states.values.filter { if case .succeeded = $0 { true } else { false } }.count
    }

    func state(of stage: PlanStage) -> PlanStepState {
        PlanRunController.combined(stage.steps.map { states[$0.id] ?? .pending })
    }

    static func combined(_ stepStates: [PlanStepState]) -> PlanStepState {
        if let failed = stepStates.first(where: { if case .failed = $0 { true } else { false } }) { return failed }
        if stepStates.contains(.running) { return .running }
        if !stepStates.isEmpty, stepStates.allSatisfy({ if case .succeeded = $0 { true } else { false } }) {
            let total = stepStates.reduce(0.0) { sum, state in
                if case .succeeded(let duration) = state { sum + duration } else { sum }
            }
            return .succeeded(duration: total)
        }
        if stepStates.contains(.notRun) { return .notRun }
        return .pending
    }
}

/// What the shared step views need from a sheet's model.
@MainActor
protocol PlanProgressSource: AnyObject {
    var states: [PlanStep.ID: PlanStepState] { get }
    var output: [PlanStep.ID: String] { get }
    /// Nothing has run yet (commands show without status icons).
    var isReviewing: Bool { get }
}

extension PlanProgressSource {
    func state(of stage: PlanStage) -> PlanStepState {
        PlanRunController.combined(stage.steps.map { states[$0.id] ?? .pending })
    }
}

extension PlanRunController: PlanProgressSource {
    var isReviewing: Bool { false }
}
