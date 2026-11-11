import GitFuseCore
import SwiftUI

/// The latest action that can be undone (board 7a's toast).
@MainActor @Observable
final class UndoOffer: Identifiable {
    let id = UUID()
    let point: UndoPoint
    let plan: Plan
    var showsDetails = false

    init(point: UndoPoint, plan: Plan) {
        self.point = point
        self.plan = plan
    }
}

extension ProjectSession {
    /// Before an approved plan runs: reads where each repo is, then saves `refs/gitfuse/snapshots/<id>` in the repos
    /// whose HEAD the plan moves (logged under the same action). Nil when the plan moves no HEAD.
    func saveUndoPoint(for plan: Plan, action: ActionContext) async -> UndoPoint? {
        guard let runner = appModelRunner, let graph else { return nil }
        let id = UndoPlanner.makeID()
        guard let point = await UndoPlanner.capture(plan: plan, id: id, title: plan.title, graph: graph, runner: runner,
                                                    action: ActionContext(.background("Prepare an undo point"), recorder: log))
        else { return nil }
        let snapshot = UndoPlanner.snapshotPlan(id: id, title: plan.title, repositories: point.repos.map(\.repository),
                                                root: root, rootName: name)
        guard let approved = try? snapshot.approve() else { return nil }
        return await approved.run(with: runner, action: action).failure == nil ? point : nil
    }

    /// After the plan: offers Undo when any repository moved (also after a stopped run, for the steps that ran).
    func offerUndo(_ point: UndoPoint?) async {
        guard let point, let runner = appModelRunner else { return }
        let done = await UndoPlanner.complete(point, root: root, runner: runner,
                                              action: ActionContext(.background("Finish the undo point"), recorder: log))
        guard !done.movedRepos.isEmpty else { return }
        undoOffer = UndoOffer(point: done, plan: UndoPlanner.undoPlan(done, root: root, rootName: name))
    }

    /// Checks undo is still safe, then opens its plan card.
    func beginUndo() {
        guard let offer = undoOffer, let runner = appModelRunner else { return }
        Task {
            let problems = await UndoPlanner.problems(offer.point, root: root, rootName: name, runner: runner,
                                                      action: ActionContext(.background("Check before undoing"), recorder: log))
            guard problems.isEmpty else {
                undoOffer = nil
                let alert = NSAlert()
                alert.messageText = "This can't be undone safely anymore"
                alert.informativeText = problems.joined(separator: "\n")
                alert.runModal()
                return
            }
            let model = ActionPlan(plan: offer.plan,
                                   summary: "Restores the undo point from \(Format.clock(offer.point.date)) (\(offer.point.reference)). "
                                       + (offer.point.movedRepos.allSatisfy(\.commitOnly)
                                           ? "Your changes come back staged, exactly as before." : "Local edits are kept; git refuses if they'd be overwritten."),
                                   notes: ["Nothing was pushed, so the remotes are untouched."], session: self)
            model.isUndo = true
            // Holds the session only while the card is shown (it's released when the sheet closes).
            model.onFinish = { result in
                if result.succeeded { self.undoOffer = nil }
            }
            actionPlan = model
        }
    }
}

/// "Saves an undo point first", next to a plan's buttons, with the exact commands in its tooltip.
struct UndoPointNote: View {
    let plan: Plan
    var rootName = ""

    var body: some View {
        let repositories = UndoPlanner.repositories(changingHeadIn: plan)
        if !repositories.isEmpty {
            Label("Undo point first", systemImage: "arrow.uturn.backward.circle")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .help("Before running, GitFuse saves an undo point in "
                      + repositories.map { $0.isEmpty ? (rootName.isEmpty ? "the parent" : rootName) : $0 }.joined(separator: ", ")
                      + ":\ngit update-ref -m 'GitFuse: before …' refs/gitfuse/snapshots/<time> HEAD")
        }
    }
}

/// The toast after an action that can be undone, with the undo commands under Details.
struct UndoToast: View {
    @Bindable var offer: UndoOffer
    let session: ProjectSession

    var body: some View {
        VStack(spacing: 8) {
            if offer.showsDetails {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Undo restores the snapshot from \(Format.clock(offer.point.date))").fontWeight(.semibold)
                        Spacer()
                        Text(offer.point.reference).font(.subheadline.monospaced()).foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(offer.plan.steps) { step in
                            Text("$ " + step.commandLine)
                                .font(.callout.monospaced())
                                .textSelection(.enabled)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05)))
                    Text("Parent first, then each submodule. Nothing was pushed, so the remotes are untouched.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                .padding(14)
                .frame(width: 560)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .windowBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
                .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
            }
            HStack(spacing: 12) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.title3)
                VStack(alignment: .leading, spacing: 1) {
                    Text(offer.point.title).fontWeight(.semibold).lineLimit(1)
                    Text("Undo stays available until you push").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                Button(offer.showsDetails ? "Details ⌃" : "Details ⌄") { offer.showsDetails.toggle() }
                    .buttonStyle(.borderless)
                Button {
                    session.beginUndo()
                } label: {
                    Label("Undo", systemImage: "arrow.uturn.backward")
                }
                .help("Undo this (⌥⌘Z)")
                if (session.health?.commitsToPush ?? 0) > 0 {
                    Button("Push…") { session.beginSync(.push, scope: .some(nil)) }
                        .buttonStyle(.borderedProminent)
                        .disabled(session.syncFlow != nil || session.commitFlow != nil)
                        .help("Check readiness, then push submodules first and the parent last (⇧⌘U)")
                }
                Button {
                    session.undoOffer = nil
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Dismiss")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(width: 540)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .windowBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
            .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
        }
        .padding(.bottom, 14)
    }
}
