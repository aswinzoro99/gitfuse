import AppKit
import GitFuseCore
import SwiftUI

/// The commit box under the changes list: one message, one button (opens the plan; nothing runs yet).
/// A commit message split into its summary line and description, as other git clients show it.
struct CommitMessageParts {
    var subject: String
    var body: String

    init(_ message: String) {
        let parts = message.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        subject = parts.first.map(String.init) ?? ""
        body = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .newlines) : ""
    }

    static func join(_ subject: String, _ body: String) -> String {
        let summary = subject.replacingOccurrences(of: "\n", with: " ")
        return body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? summary : summary + "\n\n" + body
    }
}

struct CommitBox: View {
    @Bindable var session: ProjectSession
    @FocusState private var isFocused: Bool
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let repositories = session.commitCandidates
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("What did you change?")
                    .font(.callout.weight(.semibold))
                Spacer()
                Button {
                    session.prefillCommitMessage()
                } label: {
                    if session.isPrefilling {
                        HStack(spacing: 4) {
                            ProgressView().controlSize(.mini)
                            Text("Stop")
                        }
                    } else {
                        Label("Prefill", systemImage: "wand.and.stars")
                    }
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .disabled(!session.canPrefillCommitMessage)
                .help(session.isPrefilling ? "Stop asking Gemini"
                      : "Ask Gemini to write a message from what will be committed (you can edit it, undo it, and see exactly what was sent)")
            }
            // Subject and description, like other git clients; the commit message is "subject\n\nbody".
            HStack(spacing: 6) {
                TextField("Summary (required)", text: subject)
                    .textFieldStyle(.roundedBorder)
                    .focused($isFocused)
                Text("\(subject.wrappedValue.count)/72")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(subject.wrappedValue.count > 72 ? Color.orange : .secondary)
                    .help("Keep the first line under 72 characters: it's what git log and GitHub show")
            }
            TextField("Description (optional)", text: details, axis: .vertical)
                .lineLimit(2...6)
                .textFieldStyle(.roundedBorder)
                .font(.callout)
            Toggle("Amend last commit", isOn: Binding(get: { session.amendLastCommit }, set: { session.setAmend($0) }))
                .toggleStyle(.checkbox)
                .controlSize(.small)
                .help("Change the last commit instead of making a new one (only for a commit that isn't pushed)")
            HStack(spacing: 8) {
                Button {
                    if session.amendLastCommit { session.beginAmend() } else { session.beginCommit() }
                } label: {
                    Text(session.amendLastCommit ? "Amend \(session.amendRepositoryName)…" : buttonTitle(repositories))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!canCommit(repositories))
                if !session.amendLastCommit {
                    Button {
                        session.beginCommit(thenPush: true)
                    } label: {
                        Image(systemName: "arrow.up.to.line")
                    }
                    .controlSize(.large)
                    .disabled(!canCommit(repositories))
                    .help("Commit, then open Push (the checks and the review come first) ⇧⌘↩")
                    .keyboardShortcut(.return, modifiers: [.command, .shift])
                    .accessibilityLabel("Commit and Push")
                }
            }
            footnote(repositories)
        }
        .padding(12)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    /// Under the button: Prefill's result (with What was sent / Undo), a missing key, a note, or the usual hint.
    @ViewBuilder
    private func footnote(_ repositories: [String]) -> some View {
        Group {
            if session.isPrefilling {
                Text("Gemini is writing a message…")
            } else if session.prefillNeedsKey {
                HStack(spacing: 4) {
                    Text("Prefill needs your Gemini API key.")
                    Button("Open Settings…") {
                        session.prefillNeedsKey = false
                        UserDefaults.standard.set("prefill", forKey: PreferenceKey.settingsTab)
                        openSettings()
                    }
                    .buttonStyle(.link)
                }
            } else if let note = session.commitBoxNote {
                Text(note)
            } else if let result = session.prefillResult, result.message == session.commitMessage {
                HStack(spacing: 6) {
                    Text("Written by Gemini from \(result.summary)")
                    Button("What was sent") { session.prefillSent = result }
                        .buttonStyle(.link)
                    Button("Undo") { session.undoPrefill() }
                        .buttonStyle(.link)
                }
            } else {
                Text(hint(repositories))
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity)
    }

    /// The message as subject (first line) and description (after the blank line).
    private var subject: Binding<String> {
        Binding(get: { CommitMessageParts(session.commitMessage).subject },
                set: { session.commitMessage = CommitMessageParts.join($0, CommitMessageParts(session.commitMessage).body) })
    }

    private var details: Binding<String> {
        Binding(get: { CommitMessageParts(session.commitMessage).body },
                set: { session.commitMessage = CommitMessageParts.join(CommitMessageParts(session.commitMessage).subject, $0) })
    }

    private func canCommit(_ repositories: [String]) -> Bool {
        let hasMessage = !CommitMessageParts(session.commitMessage).subject.trimmingCharacters(in: .whitespaces).isEmpty
        return hasMessage && (session.amendLastCommit || !repositories.isEmpty)
    }

    private func buttonTitle(_ repositories: [String]) -> String {
        switch repositories.count {
        case 0: "Commit"
        case 1: "Commit \(repositories[0].isEmpty ? session.name : repositories[0])…"
        default: "Commit across \(repositories.count) repos…"
        }
    }

    private func hint(_ repositories: [String]) -> String {
        if session.amendLastCommit { return "Replaces the last commit in \(session.amendRepositoryName). ⌘↩" }
        if repositories.isEmpty { return "Check the changes you want to commit." }
        if CommitMessageParts(session.commitMessage).subject.trimmingCharacters(in: .whitespaces).isEmpty { return "Write a summary first." }
        return "Shows the plan first. ⌘↩ commit · ⇧⌘↩ commit and push"
    }
}

/// The plan card (boards 2 and 2b): pre-flight checks with fixes, every command in order, then live progress.
struct CommitPlanSheet: View {
    @Bindable var flow: CommitFlow
    let session: ProjectSession
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if flow.phase == .preparing {
                ProgressView("Checking the repositories…")
                    .frame(maxWidth: .infinity, minHeight: 240)
            } else if let plan = flow.displayPlan, let draft = flow.draft {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if flow.isOutOfDate { outOfDateBanner }
                        if flow.phase == .review { PreflightSection(flow: flow, items: draft.items) }
                        StepsSection(flow: flow, draft: draft, plan: plan, session: session)
                    }
                    .padding(18)
                }
            }
            Divider()
            footer
        }
        .frame(width: 800)
        .frame(minHeight: 420, idealHeight: 720, maxHeight: 900)
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                headerIcon
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.title3.weight(.semibold))
                    Text(subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                Text(badge)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.primary.opacity(0.07)))
            }
            if flow.phase != .review, flow.phase != .preparing, let plan = flow.displayPlan {
                ProgressSegments(flow: flow, plan: plan)
            }
        }
        .padding(18)
    }

    @ViewBuilder
    private var headerIcon: some View {
        switch flow.phase {
        case .finished:
            Image(systemName: "checkmark.circle.fill").font(.system(size: 30)).foregroundStyle(.green)
        case .stopped:
            Image(systemName: "xmark.circle.fill").font(.system(size: 30)).foregroundStyle(.red)
        default:
            AppGlyph(size: 34)
        }
    }

    private var title: String {
        let count = flow.displayPlan?.stages.count ?? 0
        let repos = count == 1 ? "1 repo" : "\(count) repos"
        switch flow.phase {
        case .preparing, .review: return flow.displayPlan?.title ?? "Commit"
        case .running: return "Committing across \(repos)…"
        case .finished: return "Committed \(repos)"
        case .stopped:
            guard let failed = flow.failedStep else { return "Stopped" }
            return "Stopped at step \(flow.number(of: failed)) of \(flow.displayPlan?.steps.count ?? 0)"
        }
    }

    private var subtitle: String {
        switch flow.phase {
        case .stopped:
            return stoppedExplanation
        case .finished:
            return "Every repository committed, deepest first; each parent records its submodules' new commits."
        default:
            let message = flow.request.message.split(separator: "\n").first.map(String.init) ?? ""
            let count = flow.displayPlan?.steps.count ?? 0
            return "“\(message)” · deepest submodule first, parent last · \(count == 1 ? "1 command" : "\(count) commands")"
        }
    }

    private var stoppedExplanation: String {
        guard let plan = flow.displayPlan, let failed = flow.failedStep,
              let stageIndex = plan.stages.firstIndex(where: { $0.steps.contains(failed) })
        else { return flow.summary?.wasStopped == true ? "You stopped the plan. Steps that finished are kept." : "" }
        let stage = plan.stages[stageIndex]
        let name = stage.repository.isEmpty ? session.name : stage.repository
        let finished = stageIndex
        let later = plan.stages[(stageIndex + 1)...].map { $0.repository.isEmpty ? session.name : $0.repository }
        var text = "\(name)'s \(failed.arguments.first { !$0.hasPrefix("-") } ?? "command") failed."
        if finished > 0 { text += " Repos before it are committed." }
        if !later.isEmpty { text += " \(later.joined(separator: ", ")) didn't run, so \(later.count == 1 ? "it still points" : "they still point") at the old commits." }
        return text
    }

    private var badge: String {
        switch flow.phase {
        case .preparing: "Checking…"
        case .review: "Nothing has run yet"
        case .running: "Step \(min(flow.completedSteps + 1, flow.displayPlan?.steps.count ?? 0)) of \(flow.displayPlan?.steps.count ?? 0)"
        case .finished: "Done"
        case .stopped: "\(flow.completedSteps) of \(flow.displayPlan?.steps.count ?? 0) done"
        }
    }

    private var outOfDateBanner: some View {
        Label("Something changed since you opened this plan (files were staged, committed or edited). Review it again, then Run.",
              systemImage: "arrow.triangle.2.circlepath")
            .font(.callout)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.14)))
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
                if let plan = flow.displayPlan { UndoPointNote(plan: plan, rootName: session.name) }
                Button {
                    if let plan = flow.displayPlan { Pasteboard.copy(plan.script()) }
                } label: {
                    Label("Copy as script", systemImage: "doc.on.doc")
                }
                .help("Copy these commands as a zsh script that stops at the first failure")
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                Button(runTitle) { Task { await flow.run() } }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(flow.draft?.isBlocked ?? true)
            case .running:
                Button("Stop") { flow.stop() }
                    .help("Stop the running command; nothing after it runs")
            case .finished:
                Button("Done", action: close)
                    .keyboardShortcut(.cancelAction)
                Button("Push…") {
                    close()
                    Task {
                        try? await Task.sleep(for: .milliseconds(300))  // let the commit sheet close first
                        session.beginSync(.push, scope: .some(nil))
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .help("Check readiness and push, submodules first")
            case .stopped:
                Button("Close", action: close).keyboardShortcut(.cancelAction)
                if let failed = flow.failedStep {
                    Button("Retry from step \(flow.number(of: failed))") { Task { await flow.retry() } }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.return, modifiers: .command)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private var runTitle: String {
        let count = flow.displayPlan?.steps.count ?? 0
        return count == 1 ? "Run 1 step" : "Run \(count) steps"
    }

    @ViewBuilder
    private var footerNote: some View {
        switch flow.phase {
        case .review:
            if flow.draft?.isBlocked == true {
                Label("Resolve the red checks above to run.", systemImage: "exclamationmark.octagon")
                    .foregroundStyle(.red).font(.callout)
            } else {
                Text("Hooks run normally. Undo arrives in a later phase.").font(.callout).foregroundStyle(.secondary)
            }
        case .stopped:
            if let failed = flow.failedStep {
                Text("\(failed.repository.isEmpty ? session.name : failed.repository)'s changes are still staged. Commits that finished are kept.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        default:
            EmptyView()
        }
    }
}

// MARK: - Progress

struct ProgressSegments: View {
    let flow: any PlanProgressSource
    let plan: Plan

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                ForEach(plan.stages) { stage in
                    Capsule().fill(color(flow.state(of: stage))).frame(height: 5)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Progress")
            .accessibilityValue("\(plan.stages.filter { if case .succeeded = flow.state(of: $0) { true } else { false } }.count) of \(plan.stages.count) repositories done")
            HStack(spacing: 14) {
                legend("Pending", "circle", .secondary)
                legend("Running", "arrow.triangle.2.circlepath", .blue)
                legend("Done", "checkmark", .green)
                legend("Failed", "xmark", .red)
                legend("Not run", "minus", .secondary)
            }
            .font(.subheadline)
        }
    }

    private func legend(_ text: String, _ symbol: String, _ tint: Color) -> some View {
        Label(text, systemImage: symbol).labelStyle(TightLabelStyle()).foregroundStyle(tint)
    }

    private func color(_ state: PlanStepState) -> Color {
        switch state {
        case .succeeded: .green
        case .running: .blue
        case .failed: .red
        case .pending, .notRun: Color.primary.opacity(0.12)
        }
    }
}

// MARK: - Pre-flight

private struct PreflightSection: View {
    @Bindable var flow: CommitFlow
    let items: [PreflightItem]
    @State private var branchNames: [String: String] = [:]

    var body: some View {
        let problems = items.filter { $0.level == .blocked || $0.level == .attention || $0.level == .fixed }
        let passed = items.filter { $0.level == .passed }
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("Pre-flight checks").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                count(items.filter { $0.level == .blocked }.count, "to fix", .red)
                count(items.filter { $0.level == .fixed }.count, "fixed in plan", .green)
                count(items.filter { $0.level == .attention }.count, "to review", .orange)
                count(passed.count, "passed", .green)
            }
            ForEach(problems) { item in
                card(item)
            }
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], spacing: 6) {
                ForEach(passed) { item in
                    Label(item.title, systemImage: "checkmark.circle")
                        .foregroundStyle(.secondary)
                        .font(.callout)
                        .help(item.detail)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
                }
            }
        }
    }

    @ViewBuilder
    private func count(_ value: Int, _ text: String, _ tint: Color) -> some View {
        if value > 0 {
            Text("\(value) \(text)")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(tint)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(tint.opacity(0.14)))
        }
    }

    private func card(_ item: PreflightItem) -> some View {
        let tint: Color = switch item.level {
        case .blocked: .red
        case .attention: .orange
        default: .green
        }
        let symbol = switch item.level {
        case .blocked: "nosign"
        case .attention: "exclamationmark.triangle"
        default: "checkmark.circle"
        }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: symbol).foregroundStyle(tint)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title).fontWeight(.semibold)
                    Text(item.detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            fixes(item)
        }
        .font(.callout)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(tint.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(tint.opacity(0.55)))
    }

    @ViewBuilder
    private func fixes(_ item: PreflightItem) -> some View {
        switch item.kind {
        case .detachedHead(let repository, let branches):
            if item.level == .blocked {
                HStack(spacing: 8) {
                    TextField("new branch name", text: Binding(
                        get: { branchNames[repository] ?? "" },
                        set: { branchNames[repository] = $0 }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
                    Button("Create Branch") {
                        let name = (branchNames[repository] ?? "").trimmingCharacters(in: .whitespaces)
                        flow.request.detachedFixes[repository] = .createBranch(name)
                    }
                    .disabled((branchNames[repository] ?? "").trimmingCharacters(in: .whitespaces).isEmpty)
                    ForEach(branches, id: \.self) { branch in
                        Button("Checkout \(branch)") { flow.request.detachedFixes[repository] = .switchTo(branch) }
                            .help("\(branch) already points at this commit, so nothing on disk changes")
                    }
                }
                .padding(.leading, 24)
            } else {
                Button("Change") { flow.request.detachedFixes[repository] = nil }
                    .padding(.leading, 24)
            }
        case .unrecordedCommits(let submodule):
            Button("Record them too") { flow.request.extraPointers.insert(submodule) }
                .padding(.leading, 24)
        case .changesLeftOut(let repository) where flow.request.excluded.contains(repository):
            Button("Include \(repository)") { flow.request.excluded.remove(repository) }
                .padding(.leading, 24)
        case .parentLeftOut(_, let parent):
            Button("Include \(parent.isEmpty ? "the parent" : parent)") { flow.request.excluded.remove(parent) }
                .padding(.leading, 24)
        case .pointerWouldGoBack(let submodule):
            Button("Leave \(submodule) out") {
                flow.request.excluded.insert(submodule)
                flow.request.extraPointers.remove(submodule)
            }
            .padding(.leading, 24)
        default:
            EmptyView()
        }
    }
}

// MARK: - Steps

private struct StepsSection: View {
    @Bindable var flow: CommitFlow
    let draft: CommitDraft
    let plan: Plan
    let session: ProjectSession

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Steps · run top to bottom, stop on first failure")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                if flow.phase == .review {
                    Text("Hover a dotted word for what it does").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            ForEach(Array(plan.stages.enumerated()), id: \.element.id) { index, stage in
                if let info = draft.stages.first(where: { $0.repository == stage.repository }) {
                    StageCard(flow: flow, number: index + 1, stage: stage, info: info, session: session)
                }
            }
            excludedRows
        }
    }

    /// Repositories with staged work that the owner left out (toggle them back on).
    @ViewBuilder
    private var excludedRows: some View {
        let left = draft.candidates.filter { flow.request.excluded.contains($0) }
        if flow.phase == .review, !left.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Left out").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(left, id: \.self) { path in
                    HStack {
                        Text(path.isEmpty ? session.name : path).foregroundStyle(.secondary)
                        Spacer()
                        Button("Include") { flow.request.excluded.remove(path) }
                    }
                    .font(.callout)
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
        }
    }
}

private struct StageCard: View {
    @Bindable var flow: CommitFlow
    let number: Int
    let stage: PlanStage
    let info: CommitStage
    let session: ProjectSession

    var body: some View {
        let state = flow.state(of: stage)
        HStack(alignment: .top, spacing: 12) {
            StepMarker(number: number, state: flow.phase == .review ? nil : state)
            VStack(alignment: .leading, spacing: 8) {
                header(state)
                pointerRows
                if flow.phase == .review {
                    TextField("Commit message", text: messageBinding, axis: .vertical)
                        .lineLimit(1...3)
                        .textFieldStyle(.roundedBorder)
                        .font(.callout)
                }
                commands
            }
        }
        .padding(.vertical, 2)
    }

    private func header(_ state: PlanStepState) -> some View {
        HStack(spacing: 8) {
            Text(info.name).fontWeight(.semibold)
            if let branch = info.branch {
                Text(branch).font(.subheadline.monospaced()).foregroundStyle(.secondary)
            } else if let fix = info.detachedFix {
                let target = switch fix { case .createBranch(let name), .switchTo(let name): name }
                Text("detached → \(target)").font(.subheadline.monospaced()).foregroundStyle(.orange)
            } else {
                Text("detached").font(.subheadline.monospaced()).foregroundStyle(.red)
            }
            Text(stage.summary)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(Capsule().fill(Color.primary.opacity(0.07)))
            if !info.hooks.isEmpty {
                Label(info.hooks.joined(separator: ", "), systemImage: "bolt")
                    .labelStyle(TightLabelStyle())
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .help("These hooks run when this repository commits")
            }
            Spacer()
            stateLabel(state)
            if flow.phase == .review {
                Toggle("Include", isOn: Binding(
                    get: { !flow.request.excluded.contains(info.repository) },
                    set: { include in
                        if include { flow.request.excluded.remove(info.repository) } else { flow.request.excluded.insert(info.repository) }
                    }
                ))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
                .help("Include \(info.name) in this commit")
            }
        }
    }

    @ViewBuilder
    private func stateLabel(_ state: PlanStepState) -> some View {
        switch state {
        case .succeeded(let duration) where flow.phase != .review:
            Text(flow.newHeads[info.repository].map { "Committed \($0) · \(Format.duration(duration))" } ?? Format.duration(duration))
                .font(.subheadline.monospaced()).foregroundStyle(.green)
        case .failed(_, let exitCode) where flow.phase != .review:
            Text(exitCode.map { "Failed · exit \($0)" } ?? "Failed")
                .font(.subheadline.weight(.medium)).foregroundStyle(.red)
        case .notRun where flow.phase != .review:
            Text("Not run").font(.subheadline).foregroundStyle(.secondary)
        default:
            EmptyView()
        }
    }

    /// The submodules this repository records, with the commits that brings in.
    @ViewBuilder
    private var pointerRows: some View {
        if !info.recordedSubmodules.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(info.recordedSubmodules, id: \.self) { submodule in
                    let report = flow.pointerReport(submodule, live: session.status)
                    let committing = flow.draft?.stages.contains { $0.repository == submodule } ?? false
                    HStack(spacing: 6) {
                        Image(systemName: "point.topleft.down.to.point.bottomright.curvepath").foregroundStyle(.blue)
                        Text(session.graph?[submodule]?.pathInParent ?? submodule).fontWeight(.semibold)
                        Text(movement(report, committing: committing)).foregroundStyle(.green)
                        if let subject = report?.aheadCommits.first?.subject {
                            Text("— \(subject)").foregroundStyle(.secondary).lineLimit(1)
                        } else if committing {
                            Text("— its commit from this plan").foregroundStyle(.secondary)
                        }
                    }
                    .font(.callout)
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.blue.opacity(0.08)))
        }
    }

    private func movement(_ report: PointerReport?, committing: Bool) -> String {
        let count = (report?.commitsAhead ?? 0) + (committing ? 1 : 0)
        return count == 1 ? "+1 commit" : "+\(count) commits"
    }

    @ViewBuilder
    private var commands: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(stage.steps) { step in
                PlanCommandLine(flow: flow, step: step)
            }
            if let failed = stage.steps.first(where: { if case .failed? = flow.states[$0.id] { true } else { false } }) {
                FailureOutput(flow: flow, step: failed)
            } else if let running = stage.steps.first(where: { flow.states[$0.id] == .running }),
                      let text = flow.output[running.id], !text.isEmpty {
                Text(text.split(separator: "\n").suffix(4).joined(separator: "\n"))
                    .font(.subheadline.monospaced())
                    .foregroundStyle(.secondary)
                    .padding(.leading, 4)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
    }

    private var messageBinding: Binding<String> {
        Binding(
            get: { flow.request.messages[info.repository] ?? info.message },
            set: { flow.request.messages[info.repository] = $0 }
        )
    }
}

/// "$ git -C libs/core commit -m …" with dotted-underlined parts that explain themselves on hover, and the step's
/// status while running.
struct PlanCommandLine: View {
    let flow: any PlanProgressSource
    let step: PlanStep
    @Environment(\.typeIntoTerminal) private var typeIntoTerminal

    var body: some View {
        let arguments = step.commandArguments
        let explanations = step.tool == nil ? CommandExplanation.explanations(for: arguments) : [:]
        let environment = step.environment.sorted { $0.key < $1.key }
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            statusIcon
            VStack(alignment: .leading, spacing: 2) {
                // Variables set for this command only, as the shell line has them (`GIT_EDITOR=true git …`), on their own
                // line: a long one (a file path) has to wrap.
                if !environment.isEmpty {
                    Text("$ " + environment.map { "\($0.key)=\(ShellQuoting.quote($0.value))" }.joined(separator: " ") + " \\")
                        .font(.callout.monospaced())
                        .foregroundStyle(.teal)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .help(environment.map { "\($0.key): \(Self.environmentHelp[$0.key] ?? "set for this command only.")" }.joined(separator: "\n"))
                }
                FlowLayout(spacing: 5, lineSpacing: 2) {
                    if environment.isEmpty { Text("$").foregroundStyle(.secondary) }
                    Text(step.executableName).foregroundStyle(.secondary)
                    ForEach(Array(arguments.enumerated()), id: \.offset) { index, argument in
                        let text = Text(ShellQuoting.quote(argument))
                            .foregroundStyle(index > 0 && arguments[index - 1] == "-m" ? AnyShapeStyle(.purple) : AnyShapeStyle(.primary))
                        if let explanation = explanations[index] {
                            text.underline(pattern: .dot).help(explanation)
                        } else {
                            text
                        }
                    }
                }
                .font(.callout.monospaced())
                .textSelection(.enabled)
                .help(step.explanation)
                .contextMenu {
                    Button("Copy Command") { Pasteboard.copy(step.commandLine) }
                    if let typeIntoTerminal {
                        // git steps use `-C <repository>` from the project folder; a tool runs in its repository's folder.
                        Button("Type into Terminal") { typeIntoTerminal(step.commandLine, step.tool == nil ? "" : step.repository) }
                    }
                }
            }
            Spacer(minLength: 0)
            if case .succeeded(let duration)? = flow.states[step.id], !flow.isReviewing {
                Text(Format.duration(duration)).font(.subheadline.monospaced()).foregroundStyle(.secondary)
            }
        }
    }

    static let environmentHelp = [
        "GIT_EDITOR": "The editor git opens for a message. `true` is a program that does nothing, so git keeps the message it prepared.",
        "GIT_SEQUENCE_EDITOR": "The editor git opens for the rebase todo list. Here it copies GitFuse's list (shown below) over git's, so no editor opens.",
    ]

    @ViewBuilder
    private var statusIcon: some View {
        if flow.isReviewing {
            EmptyView()
        } else {
            switch flow.states[step.id] ?? .pending {
            case .pending: Image(systemName: "circle").foregroundStyle(.secondary)
            case .running: ProgressView().controlSize(.mini)
            case .succeeded: Image(systemName: "checkmark").foregroundStyle(.green)
            case .failed: Image(systemName: "xmark").foregroundStyle(.red)
            case .notRun: Image(systemName: "minus").foregroundStyle(.secondary)
            }
        }
    }
}

/// git's output for the failed step (hook messages included), with Copy.
struct FailureOutput: View {
    let flow: any PlanProgressSource
    let step: PlanStep

    var body: some View {
        let text = (flow.output[step.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback: String = {
            if case .failed(let error, _)? = flow.states[step.id] { return error.message }
            return ""
        }()
        VStack(alignment: .leading, spacing: 6) {
            Text(text.isEmpty ? fallback : text)
                .font(.subheadline.monospaced())
                .foregroundStyle(.red)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack {
                if step.tool == nil {
                    FailureHelpButton(arguments: step.arguments, output: text.isEmpty ? fallback : text)
                }
                Spacer()
                Button("Copy output") { Pasteboard.copy(text.isEmpty ? fallback : text) }
                    .buttonStyle(.link)
                    .font(.subheadline)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.red.opacity(0.08)))
    }
}

/// The numbered circle on the left of a stage; shows the stage's state once the plan runs.
struct StepMarker: View {
    let number: Int
    let state: PlanStepState?

    var body: some View {
        ZStack {
            Circle().fill(fill).frame(width: 24, height: 24)
            switch state {
            case .succeeded?: Image(systemName: "checkmark").font(.subheadline.weight(.bold)).foregroundStyle(.white)
            case .failed?: Image(systemName: "xmark").font(.subheadline.weight(.bold)).foregroundStyle(.white)
            case .running?: ProgressView().controlSize(.mini)
            default: Text("\(number)").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            }
        }
        .accessibilityLabel("Step \(number)")
    }

    private var fill: Color {
        switch state {
        case .succeeded?: .green
        case .failed?: .red
        default: Color.primary.opacity(0.08)
        }
    }
}
