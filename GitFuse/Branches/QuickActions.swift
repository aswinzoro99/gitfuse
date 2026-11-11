import GitFuseCore
import SwiftUI

/// Simple, local, single-repository actions (checkout, new branch, rename, track, tag) run straight away, as in
/// other git clients, instead of opening a plan card. Clicking the menu item is the approval: GitFuse still builds a
/// one-step plan and runs it through PlanRunner, logs it, and shows the exact command in a toast with Undo.
/// Risky, remote and multi-repository actions keep their plan card. Settings › Safety can bring the card back for
/// these too.
@MainActor @Observable
final class QuickActionRun: Identifiable {
    enum State {
        case running
        case succeeded
        case failed(String)
    }

    let id = UUID()
    let title: String
    let commandLine: String
    let repository: String
    /// The first step's git arguments (for "Why did this fail?").
    var arguments: [String] = []
    var state: State = .running
    /// The action that puts things back (nil when there's nothing sensible to undo).
    var undo: BranchAction?

    init(title: String, commandLine: String, repository: String) {
        self.title = title
        self.commandLine = commandLine
        self.repository = repository
    }
}

extension ProjectSession {
    /// Whether `action` runs straight away (unless Settings › Safety asks for plan cards).
    func isQuick(_ action: BranchAction) -> Bool {
        guard !UserDefaults.standard.bool(forKey: PreferenceKey.planCardsForSimpleActions) else { return false }
        switch action {
        case .switchTo, .checkoutRemote, .checkoutRevision, .rename, .setUpstream:
            return true
        case .create(_, _, _, let alsoIn, _):
            return alsoIn.isEmpty
        case .createTag(_, _, _, _, let pushTo):
            return pushTo == nil
        default:
            return false
        }
    }

    /// Runs a quick action and shows its toast. Reads what Undo needs first (the branch you were on, the old upstream).
    func runQuick(_ action: BranchAction, in repository: String) {
        guard let runner = appModelRunner else { return }
        let plan = BranchPlanner.plan(action, repository: repository, root: root, repositoryName: repositoryName(repository))
        let run = QuickActionRun(title: plan.title.components(separatedBy: " · ").first ?? plan.title,
                                 commandLine: plan.steps.map(\.commandLine).joined(separator: "  &&  "), repository: repository)
        run.arguments = plan.steps.first?.arguments ?? []
        quickAction = run
        let previousBranch = status?.statuses[repository]?.branch
        let previousCommit = status?.statuses[repository]?.headCommit
        Task {
            let undo = await undoAction(for: action, in: repository, previousBranch: previousBranch, previousCommit: previousCommit,
                                        runner: runner)
            guard let approved = try? plan.approve() else { return }
            let summary = await PlanRunner(plan: approved, runner: runner, action: ActionContext(ActionInfo(title: plan.title), recorder: log)).run()
            await refreshAndWait(repositories: [repository])
            if summary.succeeded {
                run.state = .succeeded
                run.undo = undo
            } else {
                let message = summary.failedStep.flatMap { summary.states[$0] }.flatMap { state -> String? in
                    if case .failed(let error, _) = state { return error.message(limit: 300).text }
                    return nil
                }
                run.state = .failed(message ?? "git stopped.")
            }
            try? await Task.sleep(for: .seconds(summary.succeeded ? 10 : 30))
            if quickAction === run { quickAction = nil }
        }
    }

    private func undoAction(for action: BranchAction, in repository: String, previousBranch: String?, previousCommit: String?,
                            runner: GitRunner) async -> BranchAction? {
        let back: BranchAction? = previousBranch.map { .switchTo(branch: $0) }
            ?? previousCommit.map { .checkoutRevision(revision: $0, label: String($0.prefix(7))) }
        switch action {
        case .switchTo, .checkoutRevision:
            return back
        case .checkoutRemote, .create(_, _, true, _, _):
            // Going back is enough: the new branch stays (delete it from its menu if you don't want it).
            return back
        case .create(let name, _, false, _, _):
            return .delete(branch: name, force: false)
        case .rename(let from, let to):
            return .rename(branch: to, to: from)
        case .setUpstream(let branch, _):
            let branches = await BranchLoader.load(repository: repository, root: root, runner: runner,
                                                   action: ActionContext(.background("Read \(branch)'s tracked branch"), recorder: log))
            return .setUpstream(branch: branch, upstream: branches.first { $0.kind == .local && $0.name == branch }?.upstream)
        case .createTag(let name, _, _, _, _):
            return .deleteTag(name: name)
        default:
            return nil
        }
    }
}

extension ProjectSession {
    /// A short "done" toast with the commands that ran, for actions whose sheet closed itself.
    func showNotice(_ title: String, commandLine: String) {
        let run = QuickActionRun(title: title, commandLine: commandLine, repository: "")
        run.state = .succeeded
        quickAction = run
        Task {
            try? await Task.sleep(for: .seconds(6))
            if quickAction === run { quickAction = nil }
        }
    }
}

/// The toast after a quick action: what ran (the exact command), and Undo.
struct QuickActionToast: View {
    @Bindable var run: QuickActionRun
    let session: ProjectSession

    var body: some View {
        HStack(spacing: 10) {
            switch run.state {
            case .running: ProgressView().controlSize(.small)
            case .succeeded: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            case .failed: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(run.title).fontWeight(.semibold)
                if case .failed(let message) = run.state {
                    Text(message).font(.callout).foregroundStyle(.red).lineLimit(3).textSelection(.enabled)
                    FailureHelpButton(arguments: run.arguments, output: message)
                } else {
                    Text("$ " + run.commandLine).font(.callout.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                        .truncationMode(.middle).textSelection(.enabled).help(run.commandLine)
                }
            }
            Spacer(minLength: 8)
            if case .succeeded = run.state, let undo = run.undo {
                Button("Undo") {
                    session.quickAction = nil
                    session.runQuickUndo(undo, in: run.repository)
                }
            }
            Button {
                session.quickAction = nil
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: 560)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
        .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
        .padding(.bottom, 14)
    }
}

extension ProjectSession {
    /// Undo of a quick action: quick itself when it's simple, otherwise (e.g. deleting a branch) a plan card.
    func runQuickUndo(_ undo: BranchAction, in repository: String) {
        if isQuick(undo) || { if case .deleteTag = undo { return true } else { return false } }() {
            runQuickAlways(undo, in: repository)
        } else {
            present(undo, in: repository)
        }
    }

    /// Runs without asking even when it isn't on the quick list (only for Undo of a tag).
    private func runQuickAlways(_ action: BranchAction, in repository: String) {
        guard let runner = appModelRunner else { return }
        let plan = BranchPlanner.plan(action, repository: repository, root: root, repositoryName: repositoryName(repository))
        let run = QuickActionRun(title: "Undone: " + (plan.title.components(separatedBy: " · ").first ?? plan.title),
                                 commandLine: plan.steps.map(\.commandLine).joined(separator: "  &&  "), repository: repository)
        quickAction = run
        Task {
            guard let approved = try? plan.approve() else { return }
            let summary = await PlanRunner(plan: approved, runner: runner, action: ActionContext(ActionInfo(title: plan.title), recorder: log)).run()
            await refreshAndWait(repositories: [repository])
            run.state = summary.succeeded ? .succeeded : .failed("git stopped. See the Command log.")
            try? await Task.sleep(for: .seconds(8))
            if quickAction === run { quickAction = nil }
        }
    }
}
