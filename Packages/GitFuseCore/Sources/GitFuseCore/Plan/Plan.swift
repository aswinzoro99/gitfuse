import Foundation

/// How careful the owner should be before approving a step.
public enum RiskLevel: String, Codable, Sendable, CaseIterable, Comparable {
    case safe
    case caution
    /// Loses work or rewrites shared history; approval needs an extra explicit confirmation.
    case destructive

    public static func < (lhs: RiskLevel, rhs: RiskLevel) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }
}

/// One git command in a plan: which repo, the exact arguments, and a plain-English explanation.
public struct PlanStep: Identifiable, Hashable, Sendable {
    public let id: UUID
    /// Repository path relative to the project root (`libs/core`); empty for the root repository.
    public var repository: String
    /// git arguments without `-C <repository>`, e.g. `["commit", "-m", "Fix null session"]`.
    public var arguments: [String]
    public var explanation: String
    public var risk: RiskLevel

    public init(id: UUID = UUID(), repository: String, arguments: [String], explanation: String, risk: RiskLevel = .safe) {
        self.id = id
        self.repository = repository
        self.arguments = arguments
        self.explanation = explanation
        self.risk = risk
    }

    /// The full argument vector GitRunner executes from the project root: `-C <repository>` plus `arguments`.
    public var gitArguments: [String] {
        repository.isEmpty ? arguments : ["-C", repository] + arguments
    }

    public var classification: CommandClassification { CommandClassifier.classify(gitArguments) }

    /// The declared risk, raised to `.destructive` when the classifier says the command is destructive.
    public var effectiveRisk: RiskLevel {
        classification.isDestructive ? .destructive : risk
    }
}

/// An ordered list of steps the owner reviews (as a plan card) before anything runs.
///
/// Phase 1 only defines the types and the approval guard; the plan card UI and runner arrive with the plan engine.
public struct Plan: Identifiable, Sendable {
    public let id: UUID
    public var title: String
    /// Every step runs with this directory as its working directory.
    public var projectRoot: URL
    public var steps: [PlanStep]

    public init(id: UUID = UUID(), title: String, projectRoot: URL, steps: [PlanStep]) {
        self.id = id
        self.title = title
        self.projectRoot = projectRoot
        self.steps = steps
    }

    public var hasDestructiveSteps: Bool { steps.contains { $0.effectiveRisk == .destructive } }

    /// Records the owner's approval. This is the only way to create an `ApprovedPlan`, which `GitRunner` requires
    /// before it runs a `historyOrRemote` command.
    public func approve(confirmingDestructiveSteps: Bool = false, at date: Date = .now) throws(PlanApprovalError) -> ApprovedPlan {
        guard !steps.isEmpty else { throw .empty }
        if hasDestructiveSteps, !confirmingDestructiveSteps {
            throw .destructiveStepsNeedConfirmation(steps.filter { $0.effectiveRisk == .destructive }.map(\.id))
        }
        return ApprovedPlan(plan: self, approvedAt: date)
    }
}

public enum PlanApprovalError: Error, Equatable, Sendable {
    case empty
    case destructiveStepsNeedConfirmation([PlanStep.ID])
}

/// A plan the owner approved. Steps from it are the only `historyOrRemote` commands `GitRunner` will run.
///
/// The guard protects against accidental code paths (a feature calling `runner.run(["push"])` directly); it is not a
/// security boundary against code inside the app.
public struct ApprovedPlan: Sendable {
    public let plan: Plan
    public let approvedAt: Date

    fileprivate init(plan: Plan, approvedAt: Date) {
        self.plan = plan
        self.approvedAt = approvedAt
    }

    public func contains(_ step: PlanStep) -> Bool {
        plan.steps.contains(step)
    }
}
