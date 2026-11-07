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

/// A program other than git that a plan runs, e.g. `flutter pub get` after submodules moved (a project setting).
/// It runs without a shell, from the login shell's PATH, in the step's repository folder.
public struct ToolCommand: Hashable, Sendable, Codable {
    /// The program's name (`flutter`) or path.
    public var program: String
    public var arguments: [String]

    public init(program: String, arguments: [String]) {
        self.program = program
        self.arguments = arguments
    }

    /// Splits a typed command line like a shell would (quotes, backslashes), without running a shell.
    /// nil when it's empty or has an unbalanced quote.
    public init?(commandLine: String) {
        let words = SequenceExpander.tokenize(commandLine)
        guard let program = words.first, !program.isEmpty else { return nil }
        self.init(program: program, arguments: Array(words.dropFirst()))
    }

    public var commandLine: String { ShellQuoting.commandLine(executable: program, arguments: arguments) }
}

/// One command in a plan: which repo, the exact arguments, and a plain-English explanation. Almost always git; a
/// `tool` step runs another program (see `ToolCommand`).
public struct PlanStep: Identifiable, Hashable, Sendable {
    public let id: UUID
    /// Repository path relative to the project root (`libs/core`); empty for the root repository.
    public var repository: String
    /// git arguments without `-C <repository>`, e.g. `["commit", "-m", "Fix null session"]`. Empty for a tool step.
    public var arguments: [String]
    public var explanation: String
    public var risk: RiskLevel
    /// Variables set for this command only, shown inline before it (e.g. `GIT_EDITOR=true` for `rebase --continue`).
    public var environment: [String: String]
    /// Set when the step runs another program instead of git.
    public var tool: ToolCommand?

    public init(id: UUID = UUID(), repository: String, arguments: [String], explanation: String, risk: RiskLevel = .safe,
                environment: [String: String] = [:]) {
        self.id = id
        self.repository = repository
        self.arguments = arguments
        self.explanation = explanation
        self.risk = risk
        self.environment = environment
    }

    /// A step that runs `tool` in `repository`'s folder.
    public init(id: UUID = UUID(), repository: String, tool: ToolCommand, explanation: String, risk: RiskLevel = .caution) {
        self.init(id: id, repository: repository, arguments: [], explanation: explanation, risk: risk)
        self.tool = tool
    }

    /// The full argument vector GitRunner executes from the project root: `-C <repository>` plus `arguments`.
    public var gitArguments: [String] {
        repository.isEmpty ? arguments : ["-C", repository] + arguments
    }

    /// What's shown and run: `git` or the tool's program.
    public var executableName: String { tool?.program ?? "git" }

    /// The arguments after `executableName`.
    public var commandArguments: [String] { tool?.arguments ?? gitArguments }

    /// The step as a copy-pasteable shell line (`git -C libs/core merge --ff-only 1a2b3c4`, `flutter pub get`).
    public var commandLine: String {
        ShellQuoting.commandLine(executable: executableName, arguments: commandArguments,
                                 environmentPrefix: environment.sorted { $0.key < $1.key }.map { (name: $0.key, value: $0.value) })
    }

    public var classification: CommandClassification { CommandClassifier.classify(gitArguments) }

    /// The declared risk, raised to `.destructive` when the classifier says the command is destructive.
    public var effectiveRisk: RiskLevel {
        tool == nil && classification.isDestructive ? .destructive : risk
    }
}

/// The steps of a plan that belong together, usually everything done in one repository ("libs/core: add, commit").
public struct PlanStage: Identifiable, Hashable, Sendable {
    public let id: UUID
    /// Repository path relative to the project root; empty for the root repository.
    public var repository: String
    /// What the stage does, in a few words ("Commit 2 files", "Record icons' new commit").
    public var summary: String
    public var steps: [PlanStep]

    public init(id: UUID = UUID(), repository: String, summary: String, steps: [PlanStep]) {
        self.id = id
        self.repository = repository
        self.summary = summary
        self.steps = steps
    }
}

/// An ordered list of steps the owner reviews (as a plan card) before anything runs, grouped into stages.
public struct Plan: Identifiable, Sendable {
    public let id: UUID
    public var title: String
    /// Every step runs with this directory as its working directory.
    public var projectRoot: URL
    public var stages: [PlanStage]

    public init(id: UUID = UUID(), title: String, projectRoot: URL, stages: [PlanStage]) {
        self.id = id
        self.title = title
        self.projectRoot = projectRoot
        self.stages = stages
    }

    /// A plan whose consecutive steps in the same repository form one stage each.
    public init(id: UUID = UUID(), title: String, projectRoot: URL, steps: [PlanStep]) {
        var stages: [PlanStage] = []
        for step in steps {
            if let last = stages.last, last.repository == step.repository {
                stages[stages.count - 1].steps.append(step)
            } else {
                stages.append(PlanStage(repository: step.repository, summary: step.explanation, steps: [step]))
            }
        }
        self.init(id: id, title: title, projectRoot: projectRoot, stages: stages)
    }

    /// Every step, in the order they run.
    public var steps: [PlanStep] { stages.flatMap(\.steps) }

    public var hasDestructiveSteps: Bool { steps.contains { $0.effectiveRisk == .destructive } }

    /// The plan as a zsh script (`set -e`, stops at the first failure like the plan does), for "Copy as script".
    public func script(displayExecutable: String = "git") -> String {
        var lines: [ShellQuoting.ScriptLine] = []
        for stage in stages {
            for (index, step) in stage.steps.enumerated() {
                lines.append(ShellQuoting.ScriptLine(
                    // git steps use `-C <repository>`; a tool runs in the repository's folder.
                    directory: step.tool != nil && !step.repository.isEmpty
                        ? projectRoot.appending(path: step.repository).path : projectRoot.path,
                    command: ShellQuoting.commandLine(executable: step.tool?.program ?? displayExecutable, arguments: step.commandArguments,
                                                      environmentPrefix: step.environment.sorted { $0.key < $1.key }
                                                          .map { (name: $0.key, value: $0.value) }),
                    comment: index == 0 ? "\(stage.repository.isEmpty ? projectRoot.lastPathComponent : stage.repository): \(stage.summary)" : nil
                ))
            }
        }
        return ShellQuoting.script(lines)
    }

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
