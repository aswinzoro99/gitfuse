import AppKit
import GitFuseCore
import SwiftUI

/// Pull all / Push readiness (board 3) and the rejected-push fix (board 7c).
struct SyncSheet: View {
    @Bindable var flow: SyncFlow
    let session: ProjectSession
    let close: () -> Void
    @AppStorage(PreferenceKey.reviewBeforePush) private var reviewBeforePush = true
    @State private var showsReview = false
    /// The review opened by itself once (it doesn't reopen after Back).
    @State private var openedReview = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            switch flow.phase {
            case .preparing(let message):
                ProgressView(message).frame(maxWidth: .infinity, minHeight: 260)
            default:
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let rejection = flow.rejection, flow.phase == .stopped || flow.fixExecution != nil {
                            RejectionPanel(flow: flow, rejection: rejection, session: session)
                        }
                        if let draft = flow.draft {
                            if flow.phase == .review { ChecksSection(flow: flow, checks: draft.checks) }
                            if flow.kind == .push, !draft.outgoing.isEmpty, flow.phase == .review {
                                OutgoingTable(outgoing: draft.outgoing, rootName: session.name)
                            }
                            if !draft.plan.stages.isEmpty { order(draft) }
                        }
                    }
                    .padding(18)
                }
            }
            Divider()
            footer
        }
        .frame(width: 760)
        .frame(minHeight: 380, idealHeight: 680, maxHeight: 880)
        #if DEBUG
        .task {
            // GITFUSE_DEBUG_SYNC=<project>:push:review opens the review once the checks are done.
            guard ProcessInfo.processInfo.environment["GITFUSE_DEBUG_SYNC"]?.hasSuffix(":push:review") == true else { return }
            for _ in 0..<200 where flow.draft == nil || flow.phase != .review { try? await Task.sleep(for: .milliseconds(100)) }
            try? await Task.sleep(for: .seconds(1))
            showsReview = true
        }
        #endif
        // Checks all passed: go straight to the review, whose own button pushes (one click less). Back returns here,
        // where the checks and the push order are. Anything to warn about stays on this sheet first.
        .onChange(of: flow.phase == .review, initial: true) { _, isReview in
            guard isReview, !openedReview, flow.kind == .push, reviewBeforePush,
                  let draft = flow.draft, !draft.isEmpty, !draft.isBlocked, !draft.hasWarnings
            else { return }
            openedReview = true
            showsReview = true
        }
        .sheet(isPresented: $showsReview) {
            PushReviewSheet(flow: flow, session: session, push: {
                showsReview = false
                Task { await flow.run() }
            }) { showsReview = false }
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: icon)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(iconTint)
                    .frame(width: 38, height: 38)
                    .background(RoundedRectangle(cornerRadius: 9).fill(iconTint.opacity(0.14)))
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.title3.weight(.semibold))
                    Text(subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                // Push only: elsewhere the lines below ("3 checks passed", "6 left as they are") say the same.
                if let draft = flow.draft, flow.phase == .review, flow.kind == .push { badges(draft.checks) }
            }
            if let execution = flow.execution, flow.phase != .review {
                ProgressSegments(flow: flow, plan: execution.plan)
            }
        }
        .padding(18)
    }

    private var icon: String {
        switch flow.phase {
        case .finished: "checkmark"
        case .stopped: flow.rejection != nil ? "exclamationmark.icloud" : "xmark"
        default: flow.kind.symbol
        }
    }

    private var iconTint: Color {
        switch flow.phase {
        case .finished: .green
        case .stopped: .red
        default: .accentColor
        }
    }

    private var title: String {
        let scope = flow.scopeName
        switch (flow.kind, flow.phase) {
        case (.push, .review), (.push, .preparing): return scope.map { "Ready to push \($0)?" } ?? "Ready to push?"
        case (.pull, .review), (.pull, .preparing): return scope.map { "Pull \($0)" } ?? "Pull all"
        case (.sync, .review), (.sync, .preparing): return scope.map { "Update \($0)" } ?? "Update submodules"
        case (.update, .review), (.update, .preparing): return scope.map { "Update \($0) to latest remote" } ?? "Update submodules to latest remote"
        case (.setUp, .review), (.setUp, .preparing): return "Initialize submodules"
        case (_, .running):
            return switch flow.kind {
            case .push: "Pushing…"
            case .pull: "Pulling…"
            case .sync: "Updating submodules…"
            case .update: "Updating to latest…"
            case .setUp: "Downloading submodules…"
            }
        case (.push, .finished): return "Pushed"
        case (.pull, .finished), (.update, .finished): return "Up to date"
        case (.sync, .finished): return "Submodules match"
        case (.setUp, .finished): return "Set up"
        case (_, .stopped):
            return stoppedTitle
        }
    }

    private var stoppedTitle: String {
        switch flow.phase {
        case .stopped:
            if let rejection = flow.rejection {
                "\(rejection.upstream.split(separator: "/").first.map(String.init) ?? "The remote") rejected "
                    + "\(rejection.repository.isEmpty ? session.name : rejection.repository): it has "
                    + "\(rejection.incoming.count == 1 ? "1 commit" : "\(rejection.incoming.count) commits") you don't have"
            } else {
                "Stopped at step \(flow.execution?.failedStep.map { flow.execution?.number(of: $0) ?? 0 } ?? 0)"
            }
        default: ""
        }
    }

    private var subtitle: String {
        guard let draft = flow.draft else { return "" }
        switch flow.phase {
        case .review:
            let checked = flow.checkedAt.map { " · checked \(Format.clock($0))" } ?? ""
            let steps = "\(draft.plan.steps.count) step\(draft.plan.steps.count == 1 ? "" : "s")"
            switch flow.kind {
            case .push:
                let commits = draft.outgoing.map(\.commits).reduce(0, +)
                let repos = draft.outgoing.count
                return draft.isEmpty ? "Nothing to push\(checked)"
                    : "\(commits == 1 ? "1 commit" : "\(commits) commits") in \(repos == 1 ? "1 repo" : "\(repos) repos")\(checked)"
            case .pull:
                return draft.isEmpty ? "Everything is up to date\(checked)"
                    : "Fast-forward only, nothing local is rewritten · \(steps)\(checked)"
            case .sync:
                return draft.isEmpty ? "Every submodule is at the commit its parent uses\(checked)"
                    : "Each submodule to the commit its parent uses, on its branch where possible · \(steps)\(checked)"
            case .update:
                let moving = draft.plan.stages.filter { $0.steps.contains { $0.arguments.first == "merge" || $0.arguments.contains("--track") } }.count
                return draft.isEmpty ? "Every submodule is at the newest commit of its branch\(checked)"
                    : "\(moving == 1 ? "1 submodule has" : "\(moving) submodules have") newer commits · fast-forward only, then staged in the parent\(checked)"
            case .setUp:
                return draft.isEmpty ? "Nothing to download" : "Download and check out submodules that were never set up · \(steps)"
            }
        case .finished:
            let skipped = draft.checks.filter { $0.level == .warning }
            let leftAlone = skipped.count == 1 ? " Left as it was: \(skipped[0].title)."
                : skipped.isEmpty ? "" : " \(skipped.count) were left as they were (see the checks before running)."
            return switch flow.kind {
            case .push: "Every repository pushed, submodules before their parents."
            case .pull: "Every repository is where it should be." + leftAlone
            case .sync: (skipped.isEmpty ? "Every submodule is at the commit its parent uses." : "Done.") + leftAlone
            case .update: "The new submodule commits are staged in Changes. Commit to share them." + leftAlone
            case .setUp: "The submodules are downloaded. Update Submodules puts them on their branches."
            }
        case .stopped:
            if flow.rejection != nil {
                let done = flow.execution?.completedSteps ?? 0
                return done > 0 ? "The steps before it succeeded, so every submodule commit it points at is on its remote. Only this push is waiting."
                    : "Nothing was pushed."
            }
            return "Steps that finished are kept; nothing after the failed one ran."
        default:
            return ""
        }
    }

    private func badges(_ checks: [SyncCheck]) -> some View {
        HStack(spacing: 5) {
            badge(checks.filter { $0.level == .passed }.count, "pass", .green)
            badge(checks.filter { $0.level == .warning }.count, "warning", .orange)
            badge(checks.filter { $0.level == .blocked }.count, "blocking", .red)
        }
    }

    @ViewBuilder
    private func badge(_ count: Int, _ text: String, _ tint: Color) -> some View {
        if count > 0 {
            Text("\(count) \(text)\(count == 1 || text == "pass" ? "" : "s")")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(tint)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(tint.opacity(0.14)))
        }
    }

    // MARK: Order

    private func order(_ draft: SyncDraft) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(flow.kind == .push ? "Push order · children first, parent last" : "Steps · top to bottom, stop on first failure")
                .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            if flow.phase == .review, !flow.runsAfterUpdate, flow.hasAfterUpdateStep {
                Text("The after-update command is turned off for this run.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array((flow.execution?.plan ?? flow.runnablePlan ?? draft.plan).stages.enumerated()), id: \.element.id) { index, stage in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        StepMarker(number: index + 1, state: flow.isReviewing ? nil : flow.state(of: stage))
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(stage.steps) { step in
                                PlanCommandLine(flow: flow, step: step)
                                if case .failed? = flow.states[step.id], flow.rejection == nil {
                                    FailureOutput(flow: flow, step: step)
                                }
                            }
                            Text(stage.steps.first?.explanation ?? "").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
            if flow.kind == .push, draft.plan.steps.contains(where: { $0.arguments.contains("--recurse-submodules=check") }) {
                Text("Parents push with --recurse-submodules=check, so git itself refuses if a recorded submodule commit isn't on its remote.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 10) {
            footerNote
            Spacer()
            switch flow.phase {
            case .preparing:
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
            case .review:
                if flow.hasAfterUpdateStep, let tool = flow.draft?.plan.steps.last(where: { $0.tool != nil })?.tool {
                    Toggle(isOn: $flow.runsAfterUpdate) {
                        Text(tool.commandLine).font(.callout.monospaced())
                    }
                    .toggleStyle(.checkbox)
                    .fixedSize()
                    .help("Then run \(tool.commandLine) in \(session.name) (Project Settings › After versions change). Uncheck to skip it this time.")
                }
                if flow.kind != .push, flow.kind != .setUp, let plan = flow.runnablePlan { UndoPointNote(plan: plan) }
                Button {
                    if let plan = flow.runnablePlan { Pasteboard.copy(plan.script()) }
                } label: {
                    Label("Copy as script", systemImage: "doc.on.doc")
                }
                .disabled(flow.draft?.isEmpty ?? true)
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                if let draft = flow.draft, !draft.isEmpty {
                    if flow.kind == .push, reviewBeforePush {
                        // The review is the final confirmation; its own button pushes.
                        Button(draft.hasWarnings ? "Review & Push Anyway…" : "Review & Push…") { showsReview = true }
                            .buttonStyle(.borderedProminent)
                            .tint(draft.hasWarnings ? .orange : .accentColor)
                            .keyboardShortcut(.return, modifiers: .command)
                            .disabled(draft.isBlocked)
                    } else if flow.kind == .push, draft.hasWarnings {
                        Button("Review Changes…") { showsReview = true }
                            .disabled(draft.isBlocked)
                        Button("Push anyway") { Task { await flow.run() } }
                            .disabled(draft.isBlocked)
                            .keyboardShortcut(.return, modifiers: .command)
                    } else {
                        if flow.kind == .push {
                            Button("Review Changes…") { showsReview = true }
                                .disabled(draft.isBlocked)
                        }
                        Button(runTitle(draft)) { Task { await flow.run() } }
                            .buttonStyle(.borderedProminent)
                            .keyboardShortcut(.return, modifiers: .command)
                            .disabled(draft.isBlocked)
                    }
                }
            case .running:
                Button("Stop") { flow.stop() }
            case .finished:
                Button("Done", action: close).buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: .command)
            case .stopped:
                Button("Close", action: close).keyboardShortcut(.cancelAction)
                if flow.rejection != nil {
                    Button {
                        if let plan = flow.rejection?.fixPlans[flow.strategy] { Pasteboard.copy(plan.script()) }
                    } label: {
                        Label("Copy as script", systemImage: "doc.on.doc")
                    }
                    Button("Run fix") { Task { await flow.runFix() } }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.return, modifiers: .command)
                } else if let failed = flow.execution?.failedStep {
                    Button("Retry from step \(flow.execution?.number(of: failed) ?? 1)") { Task { await flow.retry() } }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private func runTitle(_ draft: SyncDraft) -> String {
        switch flow.kind {
        case .push: "Push \(draft.plan.stages.count == 1 ? "1 repo" : "\(draft.plan.stages.count) repos")"
        case .pull: "Pull"
        case .sync: "Update"
        case .update: "Update to Latest"
        case .setUp: "Initialize"
        }
    }

    @ViewBuilder
    private var footerNote: some View {
        if flow.phase == .review, let draft = flow.draft {
            if draft.isBlocked {
                let count = draft.checks.filter { $0.level == .blocked }.count
                Label("\(count) blocking issue\(count == 1 ? "" : "s"). Fix \(count == 1 ? "it" : "them") first.", systemImage: "xmark.octagon")
                    .foregroundStyle(.red).font(.callout)
            } else if flow.kind == .push {
                Text("Never force-pushes.").font(.callout).foregroundStyle(.secondary)
            } else {
                Text("Never discards local work.").font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Checks

private struct ChecksSection: View {
    let flow: SyncFlow
    let checks: [SyncCheck]

    var body: some View {
        // A push warning is a decision (push anyway?), so it gets a card. Elsewhere a warning only says what's left
        // as it is, which needs no decision: one line, listed on click.
        let notes = flow.kind == .push ? [] : checks.filter { $0.level == .warning }
        let problems = checks.filter { $0.level == .blocked || ($0.level == .warning && flow.kind == .push) }
        let passed = checks.filter { $0.level == .passed }
        VStack(alignment: .leading, spacing: 8) {
            if !problems.isEmpty { Text("Checks").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary) }
            ForEach(problems) { check in
                card(check)
            }
            PassedChecks(checks: notes.map { ($0.title, $0.detail) }, symbol: "exclamationmark.triangle.fill", tint: .orange) {
                "\($0) left as they are"
            }
            PassedChecks(checks: passed.map { ($0.title, $0.detail) })
        }
    }

    private func card(_ check: SyncCheck) -> some View {
        let tint: Color = check.level == .blocked ? .red : .orange
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: check.level == .blocked ? "xmark.octagon" : "exclamationmark.triangle").foregroundStyle(tint)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(check.title).fontWeight(.semibold)
                        if check.level == .blocked {
                            Text(flow.kind == .push ? "Blocks push" : "Blocks pull")
                                .font(.subheadline.weight(.medium)).foregroundStyle(.red)
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(Capsule().fill(Color.red.opacity(0.13)))
                        }
                    }
                    Text(check.detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let excerpt = check.excerpt {
                Text(excerpt)
                    .font(.callout.monospaced())
                    .foregroundStyle(.red)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Color.red.opacity(0.08)))
                    .padding(.leading, 24)
            }
            fixes(check)
        }
        .font(.callout)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(tint.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(tint.opacity(0.55)))
    }

    @ViewBuilder
    private func fixes(_ check: SyncCheck) -> some View {
        switch check.kind {
        case .secret:
            Button("Not a secret") { flow.markNotSecret(check.kind) }
                .help("Push this line anyway (only for this push)")
                .padding(.leading, 24)
        default:
            EmptyView()
        }
    }
}

private struct OutgoingTable: View {
    let outgoing: [SyncDraft.Outgoing]
    let rootName: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("What leaves this Mac").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                GridRow {
                    Text("Repo"); Text("To"); Text("Commits").gridColumnAlignment(.trailing); Text("Files").gridColumnAlignment(.trailing)
                }
                .font(.subheadline).foregroundStyle(.secondary)
                Divider()
                ForEach(outgoing) { item in
                    GridRow {
                        Text(item.repository.isEmpty ? rootName : item.repository).fontWeight(.semibold)
                        HStack(spacing: 6) {
                            Text(item.destination).foregroundStyle(.secondary)
                            if item.isNewBranch {
                                Text("new branch").font(.subheadline.weight(.medium)).foregroundStyle(.blue)
                                    .padding(.horizontal, 5).padding(.vertical, 1)
                                    .background(Capsule().fill(Color.blue.opacity(0.12)))
                            }
                        }
                        Text("\(item.commits)").monospacedDigit()
                        Text(item.pointers > 0 ? "\(item.files) + \(item.pointers) sub" : "\(item.files)").monospacedDigit()
                    }
                }
                Divider()
                GridRow {
                    Text("Total").fontWeight(.semibold)
                    Text("\(outgoing.count) repo\(outgoing.count == 1 ? "" : "s")").foregroundStyle(.secondary)
                    Text("\(outgoing.map(\.commits).reduce(0, +))").monospacedDigit()
                    Text("\(outgoing.map(\.files).reduce(0, +))").monospacedDigit()
                }
            }
            .font(.callout)
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
        }
    }
}

// MARK: - Rejected push

/// Board 7c: git's message, the commits the remote has, the conflict prediction and the suggested fix.
private struct RejectionPanel: View {
    @Bindable var flow: SyncFlow
    let rejection: PushRejection
    let session: ProjectSession

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let execution = flow.execution, let failed = execution.failedStep {
                FailureOutput(flow: execution, step: failed)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("New on \(rejection.upstream)").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(rejection.incoming) { commit in
                        HStack {
                            Image(systemName: "point.topleft.down.to.point.bottomright.curvepath").foregroundStyle(.secondary)
                            Text(commit.subject)
                            Spacer()
                            Text("\(commit.author) · \(Format.clock(commit.date))").font(.subheadline).foregroundStyle(.secondary)
                        }
                        .padding(8)
                        Divider()
                    }
                    Label(prediction, systemImage: rejection.predictsClean == false ? "exclamationmark.triangle" : "checkmark.circle")
                        .foregroundStyle(rejection.predictsClean == false ? .orange : .green)
                        .padding(8)
                }
                .font(.callout)
                .background(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Suggested fix: put your commits \(flow.strategy == .rebase ? "on top of theirs" : "together with theirs"), then push",
                          systemImage: "wrench.and.screwdriver")
                        .fontWeight(.semibold)
                    Spacer()
                    Picker("", selection: $flow.strategy) {
                        Text("Rebase").tag(PushRejection.Strategy.rebase)
                        Text("Merge").tag(PushRejection.Strategy.merge)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 170)
                    .disabled(flow.fixExecution != nil)
                }
                if let plan = rejection.fixPlans[flow.strategy] {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(plan.steps) { step in
                            PlanCommandLine(flow: flow.fixExecution ?? ReviewOnly.shared, step: step)
                            Text(step.explanation).font(.subheadline).foregroundStyle(.secondary).padding(.leading, 4)
                            if let fix = flow.fixExecution, case .failed? = fix.states[step.id] {
                                FailureOutput(flow: fix, step: step)
                            }
                        }
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
                }
                Text("Never force-pushes. If combining hits a conflict, GitFuse stops there.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor.opacity(0.6)))
        }
    }

    private var prediction: String {
        switch rejection.predictsClean {
        case true?: "No overlapping changes: a clean \(flow.strategy == .rebase ? "rebase" : "merge") is predicted"
        case false?: "Overlapping changes: expect a conflict to resolve"
        case nil: "GitFuse couldn't predict whether combining is clean"
        }
    }
}

/// A progress source for commands shown before anything runs.
@MainActor
final class ReviewOnly: PlanProgressSource {
    static let shared = ReviewOnly()
    var states: [PlanStep.ID: PlanStepState] { [:] }
    var output: [PlanStep.ID: String] { [:] }
    var isReviewing: Bool { true }
}

extension SyncFlow.Kind {
    var symbol: String {
        switch self {
        case .pull: "arrow.down.to.line"
        case .push: "arrow.up.to.line"
        case .sync: "arrow.triangle.2.circlepath"
        case .update: "arrow.up.circle"
        case .setUp: "square.and.arrow.down"
        }
    }
}
