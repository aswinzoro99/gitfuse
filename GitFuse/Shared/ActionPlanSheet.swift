import GitFuseCore
import SwiftUI

/// One action as a plan card: what it will do (with a prediction), the exact commands, then live progress. Used for
/// branch actions, stashes, conflict steps, sequences and undo. Destructive plans need an extra confirmation.
@MainActor @Observable
final class ActionPlan: Identifiable {
    enum Phase { case review, running, finished, stopped }

    let id = UUID()
    let plan: Plan
    let summary: String
    var prediction: ActionPrediction?
    /// Shown under the summary (e.g. "Keeps history · conflicts in libs/core to resolve").
    var notes: [String]
    /// Text a command reads, shown under the commands (e.g. the todo list GitFuse gives `git rebase -i`).
    var attachment: (title: String, text: String)?
    private(set) var phase: Phase = .review
    private(set) var execution: PlanRunController?
    var confirmedDestructive = false
    /// An undo plan (it doesn't save another undo point).
    var isUndo = false
    /// Called after the plan finished (successfully or not), e.g. to reload a list.
    @ObservationIgnored var onFinish: (@MainActor (PlanRunSummary) -> Void)?
    /// Offered when the plan stops (e.g. "Delete anyway…" after `branch -d` refused).
    @ObservationIgnored var alternative: (title: String, action: @MainActor () -> Void)?
    @ObservationIgnored private weak var session: ProjectSession?
    @ObservationIgnored private var undoPoint: UndoPoint?

    init(plan: Plan, summary: String, notes: [String] = [], session: ProjectSession) {
        self.plan = plan
        self.summary = summary
        self.notes = notes
        self.session = session
    }

    func run() async {
        guard let session, let runner = session.appModelRunner,
              let approved = try? plan.approve(confirmingDestructiveSteps: confirmedDestructive)
        else { return }
        let action = ActionContext(ActionInfo(title: plan.title), recorder: session.log)
        phase = .running
        undoPoint = isUndo ? nil : await session.saveUndoPoint(for: plan, action: action)
        let execution = PlanRunController(approved: approved, gitRunner: runner, action: action)
        self.execution = execution
        let result = await execution.run()
        await finish(result)
    }

    func retry() async {
        guard let execution else { return }
        phase = .running
        guard let result = await execution.retry() else { return }
        await finish(result)
    }

    private func finish(_ result: PlanRunSummary) async {
        if let session {
            await session.refreshAndWait(repositories: Set(plan.steps.map(\.repository)))
            await session.offerUndo(undoPoint)
        }
        phase = result.succeeded ? .finished : .stopped
        onFinish?(result)
    }
}

extension ActionPlan: PlanProgressSource {
    var states: [PlanStep.ID: PlanStepState] { execution?.states ?? [:] }
    var output: [PlanStep.ID: String] { execution?.output ?? [:] }
    var isReviewing: Bool { phase == .review }
}

struct ActionPlanSheet: View {
    @Bindable var model: ActionPlan
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: icon)
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(tint)
                        .frame(width: 36, height: 36)
                        .background(RoundedRectangle(cornerRadius: 9).fill(tint.opacity(0.14)))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(model.plan.title).font(.title3.weight(.semibold))
                        Text(model.summary).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    if model.phase == .review {
                        Text("Nothing has run yet").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Capsule().fill(Color.primary.opacity(0.07)))
                    }
                }
                if let prediction = model.prediction, model.phase == .review {
                    PredictionLabel(prediction: prediction)
                }
                ForEach(model.notes, id: \.self) { note in
                    Label(note, systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(18)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(model.plan.stages) { stage in
                        ForEach(stage.steps) { step in
                            PlanCommandLine(flow: model, step: step)
                            Text(step.explanation).font(.subheadline).foregroundStyle(step.effectiveRisk == .destructive ? .red : .secondary)
                                .padding(.leading, model.isReviewing ? 0 : 22)
                            if case .failed? = model.states[step.id] { FailureOutput(flow: model, step: step) }
                        }
                    }
                    if let attachment = model.attachment {
                        Text(attachment.title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 4)
                        Text(attachment.text)
                            .font(.subheadline.monospaced())
                            .textSelection(.enabled)
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05)))
                    }
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 120, maxHeight: 360)
            Divider()
            footer
        }
        .frame(width: 640)
    }

    private var icon: String {
        switch model.phase {
        case .finished: "checkmark"
        case .stopped: "xmark"
        default: model.plan.hasDestructiveSteps ? "exclamationmark.triangle" : "arrow.triangle.branch"
        }
    }

    private var tint: Color {
        switch model.phase {
        case .finished: .green
        case .stopped: .red
        default: model.plan.hasDestructiveSteps ? .red : .accentColor
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            switch model.phase {
            case .review:
                if model.plan.hasDestructiveSteps {
                    Toggle("I understand this can't be undone", isOn: $model.confirmedDestructive)
                        .toggleStyle(.checkbox)
                        .foregroundStyle(.red)
                }
                Spacer()
                if !model.isUndo { UndoPointNote(plan: model.plan) }
                Button {
                    Pasteboard.copy(model.plan.script())
                } label: {
                    Label("Copy as script", systemImage: "doc.on.doc")
                }
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                Button(model.plan.steps.count == 1 ? "Run" : "Run \(model.plan.steps.count) steps") { Task { await model.run() } }
                    .buttonStyle(.borderedProminent)
                    .tint(model.plan.hasDestructiveSteps ? .red : .accentColor)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(model.plan.hasDestructiveSteps && !model.confirmedDestructive)
            case .running:
                ProgressView().controlSize(.small)
                Text("Running…").foregroundStyle(.secondary)
                Spacer()
                Button("Stop") { model.execution?.stop() }
            case .finished:
                Label("Done", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                Spacer()
                Button("Close", action: close).buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: .command)
            case .stopped:
                Label("Stopped. Steps that finished are kept.", systemImage: "xmark.octagon").foregroundStyle(.red).font(.callout)
                Spacer()
                Button("Close", action: close).keyboardShortcut(.cancelAction)
                if let alternative = model.alternative {
                    Button(alternative.title) { alternative.action() }
                        .tint(.red)
                } else {
                    Button("Retry") { Task { await model.retry() } }
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }
}

/// "Fast-forward", "Clean merge predicted", "2 conflicts predicted"…
struct PredictionLabel: View {
    let prediction: ActionPrediction

    var body: some View {
        switch prediction {
        case .upToDate: Label("Already up to date: nothing would change", systemImage: "equal.circle").foregroundStyle(.secondary)
        case .fastForward: Label("Fast-forward: no merge commit, nothing rewritten", systemImage: "checkmark.circle").foregroundStyle(.green)
        case .clean: Label("Clean: no conflicts predicted", systemImage: "checkmark.circle").foregroundStyle(.green)
        case .conflicts(let files):
            Label("\(files == 1 ? "1 file" : "\(files) files") with conflicts predicted: you'll resolve them before it finishes",
                  systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
        case .notPossible(let reason): Label("Not possible: \(reason)", systemImage: "nosign").foregroundStyle(.red)
        case .unknown: EmptyView()
        }
    }
}
