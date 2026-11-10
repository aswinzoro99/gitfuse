import AppKit
import GitFuseCore
import SwiftUI

// MARK: - Editor (board 8)

/// Sequences tab: the list, the editor (saved as you edit) and "What will run".
struct SequencesWorkspace: View {
    @Bindable var session: ProjectSession
    @State private var selection: GitSequence.ID?
    @State private var sampleValues: [String: String] = [:]

    var body: some View {
        HStack(spacing: 0) {
            list.frame(width: 210).layoutPriority(1)
            Divider()
            if let index = session.sequences.firstIndex(where: { $0.id == selection }) {
                SequenceEditor(sequence: binding(session.sequences[index]), session: session) {
                    session.sequences.remove(at: index)
                    session.saveSequences()
                    selection = session.sequences.first?.id
                } duplicate: {
                    var copy = session.sequences[index]
                    copy.id = UUID()
                    copy.name += " copy"
                    copy.shortcut = nil
                    session.sequences.insert(copy, at: index + 1)
                    session.saveSequences()
                    selection = copy.id
                }
                Divider()
                WhatWillRun(sequence: session.sequences[index], session: session, values: $sampleValues)
                    .frame(width: 280)
                    .layoutPriority(1)
            } else {
                ContentUnavailableView("No sequence selected", systemImage: "list.number",
                                       description: Text("Sequences are saved recipes: git commands across repos, GitFuse actions and pauses."))
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .onAppear { if selection == nil { selection = session.sequences.first?.id } }
        .onChange(of: session.sequences) { session.saveSequences() }
    }

    /// By id, so a deleted sequence can't leave a stale index behind.
    private func binding(_ sequence: GitSequence) -> Binding<GitSequence> {
        Binding {
            session.sequences.first { $0.id == sequence.id } ?? sequence
        } set: { value in
            if let index = session.sequences.firstIndex(where: { $0.id == sequence.id }) { session.sequences[index] = value }
        }
    }

    private var list: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Sequences").font(.headline)
                Spacer()
                Button {
                    let sequence = GitSequence(name: "New sequence", steps: [
                        SequenceStep(title: "Fetch everything", kind: .action(.fetchAll)),
                    ])
                    session.sequences.append(sequence)
                    selection = sequence.id
                } label: {
                    Label("New", systemImage: "plus")
                }
                .controlSize(.small)
            }
            .padding(12)
            List(selection: $selection) {
                section("This project", session.sequences.filter { $0.scope == .project })
                section("All projects", session.sequences.filter { $0.scope == .allProjects })
            }
            .listStyle(.sidebar)
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }

    @ViewBuilder
    private func section(_ title: String, _ items: [GitSequence]) -> some View {
        Section(title) {
            ForEach(items) { sequence in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(sequence.name).fontWeight(.semibold)
                        Spacer()
                        if let shortcut = sequence.shortcut { Text("⌃⌥\(shortcut)").font(.subheadline).foregroundStyle(.secondary) }
                    }
                    HStack(spacing: 4) {
                        if let succeeded = sequence.lastRunSucceeded {
                            Image(systemName: succeeded ? "checkmark" : "xmark").foregroundStyle(succeeded ? .green : .red)
                        }
                        Text("\(sequence.steps.count) step\(sequence.steps.count == 1 ? "" : "s") · "
                             + (sequence.lastRun.map { "last run \(Format.lastOpened($0))" } ?? "never run"))
                    }
                    .font(.subheadline).foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
                .tag(sequence.id)
                .contextMenu {
                    Button("Run…") { session.startSequence(sequence) }
                }
            }
        }
    }
}

private struct SequenceEditor: View {
    @Binding var sequence: GitSequence
    let session: ProjectSession
    let delete: () -> Void
    let duplicate: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text("Name").foregroundStyle(.secondary).frame(width: 80, alignment: .leading)
                        TextField("Name", text: $sequence.name).textFieldStyle(.roundedBorder).font(.title3)
                    }
                    HStack(alignment: .firstTextBaseline) {
                        Text("Variables").foregroundStyle(.secondary).frame(width: 80, alignment: .leading)
                        if sequence.variables.isEmpty {
                            Text("Type {name} in a command to ask for a value at each run.").foregroundStyle(.secondary)
                        } else {
                            ForEach(sequence.variables, id: \.self) { name in
                                Text("{\(name)}").font(.callout.monospaced()).foregroundStyle(.purple)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(Capsule().fill(Color.purple.opacity(0.12)))
                            }
                            Text("asked each run").foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("Built-in: {repo} {branch} {date}").font(.subheadline.monospaced()).foregroundStyle(.secondary)
                    }
                    .font(.callout)
                    Text("Steps · run top to bottom, one at a time").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(sequence.steps) { step in
                        let index = sequence.steps.firstIndex { $0.id == step.id } ?? 0
                        StepEditor(step: stepBinding(step), number: index + 1, session: session,
                                   moveUp: index > 0 ? { move(step.id, by: -1) } : nil,
                                   moveDown: index < sequence.steps.count - 1 ? { move(step.id, by: 1) } : nil,
                                   remove: { sequence.steps.removeAll { $0.id == step.id } })
                    }
                    HStack {
                        Button("+ Git command") {
                            sequence.steps.append(SequenceStep(title: "New git step", kind: .git(["status"])))
                        }
                        Button("+ GitFuse action") {
                            sequence.steps.append(SequenceStep(title: "Fetch everything", kind: .action(.fetchAll)))
                        }
                        Button("+ Pause & confirm") {
                            sequence.steps.append(SequenceStep(title: "Check", kind: .pause("Look things over, then press Continue.")))
                        }
                    }
                }
                .padding(18)
            }
            Divider()
            HStack(spacing: 12) {
                Toggle("Show in menus", isOn: $sequence.showInToolbar).toggleStyle(.checkbox).fixedSize()
                    .help("In the toolbar's Sequences menu and the menu bar popover")
                Picker("Shortcut", selection: $sequence.shortcut) {
                    Text("None").tag(Int?.none)
                    ForEach(1..<10) { number in Text("⌃⌥\(number)").tag(Int?.some(number)) }
                }
                .fixedSize()
                Picker("In", selection: $sequence.scope) {
                    Text("This project").tag(GitSequence.Scope.project)
                    Text("All projects").tag(GitSequence.Scope.allProjects)
                }
                .fixedSize()
                .help("Where this sequence is available")
                Spacer()
            }
            .padding(.horizontal, 18)
            .padding(.top, 10)
            HStack {
                Button("Delete", role: .destructive, action: delete)
                Spacer()
                Text("Saved").font(.subheadline).foregroundStyle(.secondary)
                Button("Duplicate", action: duplicate)
                Button("Dry Run…") { session.startSequence(sequence) }
                    .buttonStyle(.borderedProminent)
            }
            .padding(18)
        }
    }
}

extension SequenceEditor {
    func stepBinding(_ step: SequenceStep) -> Binding<SequenceStep> {
        Binding {
            sequence.steps.first { $0.id == step.id } ?? step
        } set: { value in
            if let index = sequence.steps.firstIndex(where: { $0.id == step.id }) { sequence.steps[index] = value }
        }
    }

    func move(_ id: SequenceStep.ID, by offset: Int) {
        guard let index = sequence.steps.firstIndex(where: { $0.id == id }), sequence.steps.indices.contains(index + offset) else { return }
        sequence.steps.swapAt(index, index + offset)
    }
}

private struct StepEditor: View {
    @Binding var step: SequenceStep
    let number: Int
    let session: ProjectSession
    let moveUp: (() -> Void)?
    let moveDown: (() -> Void)?
    let remove: () -> Void
    @State private var commandText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("\(number)").font(.subheadline.weight(.semibold)).frame(width: 20, height: 20)
                    .background(Circle().fill(Color.primary.opacity(0.08)))
                Text(kindLabel).font(.subheadline.weight(.semibold)).foregroundStyle(kindTint)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(kindTint.opacity(0.13)))
                TextField("Title", text: $step.title).textFieldStyle(.plain).fontWeight(.semibold)
                Spacer()
                if step.alwaysAsks {
                    Label("Always asks", systemImage: "lock").font(.subheadline).foregroundStyle(.orange)
                        .help("The run stops here and shows the commands (and the push checks) before running them.")
                }
                Menu {
                    if let moveUp { Button("Move Up", action: moveUp) }
                    if let moveDown { Button("Move Down", action: moveDown) }
                    Button("Delete Step", role: .destructive, action: remove)
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel("Step actions")
                .help("Move or delete this step")
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            switch step.kind {
            case .git:
                HStack(spacing: 4) {
                    Text("git").font(.callout.monospaced()).foregroundStyle(.secondary)
                    TextField("switch -c feature/{name}", text: $commandText)
                        .textFieldStyle(.roundedBorder)
                        .font(.callout.monospaced())
                        .onSubmit(commitCommand)
                        .onChange(of: commandText) { commitCommand() }
                }
            case .action(let action):
                Picker("Action", selection: Binding(get: { action }, set: { step.kind = .action($0) })) {
                    ForEach(SequenceAction.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
            case .pause(let message):
                TextField("Message", text: Binding(get: { message }, set: { step.kind = .pause($0) }))
                    .textFieldStyle(.roundedBorder)
            }
            if case .git = step.kind {
                HStack(spacing: 14) {
                    Menu(targetsLabel) {
                        Button("Parent only") { step.targets = .root }
                        Button("All repos") { step.targets = .all }
                        Divider()
                        ForEach(session.graph?.initialized ?? [], id: \.path) { node in
                            Button {
                                toggle(node.path)
                            } label: {
                                if selectedRepos.contains(node.path) { Label(name(node.path), systemImage: "checkmark") } else { Text(name(node.path)) }
                            }
                        }
                    }
                    .fixedSize()
                    Menu(step.order == .parentFirst ? "Parent first" : "Children first") {
                        Button("Parent first (e.g. switching branches)") { step.order = .parentFirst }
                        Button("Children first, parent last (e.g. pushing)") { step.order = .childrenFirst }
                    }
                    .fixedSize()
                    Menu(step.onFailure == .stop ? "If it fails: stop" : "If it fails: go on") {
                        Button("Stop the run") { step.onFailure = .stop }
                        Button("Go on with the other repos and steps") { step.onFailure = .continue }
                    }
                    .fixedSize()
                }
                .font(.subheadline)
                .controlSize(.small)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
        .onAppear {
            if case .git(let arguments) = step.kind {
                // Quote only what tokenize needs back (spaces, quotes, backslashes), so {name} stays readable.
                commandText = arguments.map { argument in
                    argument.isEmpty || argument.contains(where: { $0.isWhitespace || "'\"\\".contains($0) })
                        ? ShellQuoting.quote(argument) : argument
                }.joined(separator: " ")
            }
        }
    }

    private func commitCommand() {
        let tokens = SequenceExpander.tokenize(commandText)
        if !tokens.isEmpty { step.kind = .git(tokens) }
    }

    private var selectedRepos: [String] {
        switch step.targets {
        case .root: [""]
        case .all: session.graph?.initialized.map(\.path) ?? []
        case .repos(let paths): paths
        }
    }

    private func toggle(_ path: String) {
        var repos = selectedRepos
        if let index = repos.firstIndex(of: path) { repos.remove(at: index) } else { repos.append(path) }
        step.targets = .repos(repos)
    }

    private func name(_ path: String) -> String { path.isEmpty ? session.name : path }

    private var targetsLabel: String {
        switch step.targets {
        case .root: "Runs in: \(session.name)"
        case .all: "Runs in: all repos"
        case .repos(let paths): "Runs in: " + (paths.isEmpty ? "nothing" : paths.map(name).joined(separator: ", "))
        }
    }

    private var kindLabel: String {
        switch step.kind {
        case .git: "Git"
        case .action: "GitFuse action"
        case .pause: "Pause"
        }
    }

    private var kindTint: Color {
        switch step.kind {
        case .git: .secondary
        case .action: .blue
        case .pause: .purple
        }
    }
}

/// The dry run as you edit: each step's exact commands per repo, with sample values.
private struct WhatWillRun: View {
    let sequence: GitSequence
    let session: ProjectSession
    @Binding var values: [String: String]

    var body: some View {
        let expanded = session.graph.map {
            SequenceExpander.expand(sequence, graph: $0, branches: (session.status?.statuses ?? [:]).compactMapValues(\.branch),
                                    values: Dictionary(uniqueKeysWithValues: sequence.variables.map { ($0, values[$0].flatMap { $0.isEmpty ? nil : $0 } ?? "{\($0)}") }),
                                    settings: session.settings)
        } ?? []
        VStack(alignment: .leading, spacing: 10) {
            Text("What will run").font(.headline)
            ForEach(sequence.variables, id: \.self) { name in
                HStack {
                    Text("Preview with {\(name)}").font(.subheadline).foregroundStyle(.secondary)
                    TextField(name, text: Binding(get: { values[name] ?? "" }, set: { values[name] = $0 }))
                        .textFieldStyle(.roundedBorder).controlSize(.small)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(expanded.enumerated()), id: \.offset) { index, step in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("\(index + 1)  \(step.step.title)").fontWeight(.semibold)
                                Spacer()
                                Text(detail(step)).font(.subheadline).foregroundStyle(.secondary)
                            }
                            switch step.body {
                            case .git(let steps):
                                ForEach(steps) { planStep in
                                    Text(planStep.commandLine)
                                        .font(.subheadline.monospaced()).textSelection(.enabled)
                                }
                                if !step.missing.isEmpty {
                                    Text("Skipped (not in this project): \(step.missing.joined(separator: ", "))").font(.subheadline).foregroundStyle(.orange)
                                }
                            case .action(let action):
                                Text(action == .push ? "Push readiness check, then asks" : action == .pullAll ? "Plan, then asks" : "git fetch in every repo")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            case .pause(let message):
                                Text(message).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
                    }
                }
            }
            Text("Pushes, pulls and steps that can't be undone always stop and ask first. Every command goes into the Command log under the run.")
                .font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(14)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func detail(_ step: ExpandedStep) -> String {
        switch step.body {
        case .git: step.repositories.count == 1 ? "1 repo" : "\(step.repositories.count) repos"
        case .action(.push): "asks first"
        case .action: "GitFuse"
        case .pause: "waits for you"
        }
    }
}

// MARK: - Run (board 8b)

struct SequenceRunSheet: View {
    @Bindable var run: SequenceRun
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: "play.fill").foregroundStyle(.blue)
                    Text(run.sequence.name).font(.title3.weight(.semibold))
                    Spacer()
                    Text(phaseText).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                }
                if run.phase == .review {
                    ForEach(run.sequence.variables, id: \.self) { name in
                        HStack {
                            Text("{\(name)}").font(.callout.monospaced()).foregroundStyle(.purple)
                            TextField(name, text: Binding(get: { run.values[name] ?? "" }, set: { run.values[name] = $0 }))
                                .textFieldStyle(.roundedBorder)
                            if let problem = run.problems[name] { Text(problem).font(.subheadline).foregroundStyle(.red) }
                        }
                    }
                }
                if run.phase != .review {
                    HStack(spacing: 3) {
                        ForEach(run.expanded) { step in Capsule().fill(color(run.stepStates[step.id])).frame(height: 5) }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Progress")
                    .accessibilityValue("\(run.expanded.filter { run.stepStates[$0.id] == .done }.count) of \(run.expanded.count) steps done")
                }
            }
            .padding(18)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(run.expanded.enumerated()), id: \.element.id) { index, step in
                        stepView(index + 1, step)
                    }
                }
                .padding(18)
            }
            .frame(minHeight: 260, maxHeight: 520)
            Divider()
            footer
        }
        .frame(width: 700)
    }

    private var phaseText: String {
        switch run.phase {
        case .review: "Dry run · nothing has run yet"
        case .running: "Running…"
        case .waiting: "Waiting for you"
        case .finished: "Done"
        case .stopped: "Stopped"
        }
    }

    private func color(_ state: SequenceRun.StepState?) -> Color {
        switch state {
        case .done: .green
        case .running, .waiting: .blue
        case .failed: .red
        default: Color.primary.opacity(0.12)
        }
    }

    @ViewBuilder
    private func stepView(_ number: Int, _ step: ExpandedStep) -> some View {
        let state = run.stepStates[step.id]
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                icon(state, number)
                Text(step.step.title).fontWeight(.semibold)
                Spacer()
                if case .failed? = state { Text("Failed").font(.subheadline).foregroundStyle(.red) }
                if state == .skipped { Text("Skipped").font(.subheadline).foregroundStyle(.secondary) }
            }
            switch step.body {
            case .git(let steps):
                if run.pendingSteps != nil, run.currentStep == step.id {
                    Label("This step pushes or can't be undone. Check the commands, then run them.", systemImage: "lock")
                        .font(.subheadline).foregroundStyle(.orange)
                }
                ForEach(steps) { planStep in
                    if let controller = run.controllers[step.id], let match = controller.plan.steps.first(where: { $0.gitArguments == planStep.gitArguments }) {
                        PlanCommandLine(flow: controller, step: match)
                        if case .failed? = controller.states[match.id] { FailureOutput(flow: controller, step: match) }
                    } else {
                        PlanCommandLine(flow: ReviewOnly.shared, step: planStep)
                    }
                }
            case .action(let action):
                Text(action.title).font(.callout).foregroundStyle(.secondary)
                if let draft = run.pendingSync, run.currentStep == step.id {
                    syncConfirm(draft)
                }
                if let controller = run.controllers[step.id] {
                    ForEach(controller.plan.steps) { planStep in PlanCommandLine(flow: controller, step: planStep) }
                }
            case .pause(let message):
                Text(message).font(.callout)
                if run.phase == .waiting, run.currentStep == step.id {
                    HStack {
                        Button("Continue") { run.proceed() }.buttonStyle(.borderedProminent)
                        Button("Skip") { run.skip() }
                    }
                }
            }
            if run.pendingSteps != nil, run.currentStep == step.id {
                HStack {
                    Button("Run") { run.proceed() }.buttonStyle(.borderedProminent)
                    Button("Skip") { run.skip() }
                }
            }
            if case .failed(let message)? = state {
                Text(message).font(.subheadline.monospaced()).foregroundStyle(.red).textSelection(.enabled)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).strokeBorder(run.currentStep == step.id ? Color.accentColor : Color(nsColor: .separatorColor)))
    }

    private func syncConfirm(_ draft: SyncDraft) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(draft.checks.filter { $0.level == .warning }) { check in
                Label(check.title, systemImage: "exclamationmark.triangle").font(.subheadline).foregroundStyle(.orange)
            }
            ForEach(draft.plan.steps) { step in PlanCommandLine(flow: ReviewOnly.shared, step: step) }
            HStack {
                Button(draft.plan.steps.first?.arguments.first == "push" ? "Push" : "Run") { run.proceed() }.buttonStyle(.borderedProminent)
                Button("Skip") { run.skip() }
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.08)))
    }

    @ViewBuilder
    private func icon(_ state: SequenceRun.StepState?, _ number: Int) -> some View {
        switch state {
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .running: ProgressView().controlSize(.small)
        case .waiting: Image(systemName: "pause.circle.fill").foregroundStyle(.blue)
        case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        case .skipped: Image(systemName: "minus.circle").foregroundStyle(.secondary)
        default: Text("\(number)").font(.subheadline.weight(.semibold)).frame(width: 18, height: 18).background(Circle().fill(Color.primary.opacity(0.08)))
        }
    }

    private var footer: some View {
        HStack {
            switch run.phase {
            case .review:
                if run.hasDestructiveSteps {
                    Toggle("I understand some steps can't be undone", isOn: $run.confirmedDestructive).toggleStyle(.checkbox).foregroundStyle(.red)
                }
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                Button("Run \(run.expanded.count) step\(run.expanded.count == 1 ? "" : "s")") { Task { await run.start() } }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!run.canStart)
            case .running, .waiting:
                Text("Every command goes into the Command log under “\(run.sequence.name)”.").font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                Button("Stop") { run.stop() }
            case .finished, .stopped:
                Label(run.phase == .finished ? "Finished" : "Stopped: steps that finished are kept",
                      systemImage: run.phase == .finished ? "checkmark.circle.fill" : "xmark.octagon")
                    .foregroundStyle(run.phase == .finished ? .green : .red)
                Spacer()
                Button("Close", action: close).keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }
}

// MARK: - ⌘K quick run (board 8c)

/// Fuzzy search over sequences and actions. ↩ runs (sequences ask for missing values first), ⌘↩ previews the commands.
struct QuickRunPalette: View {
    let session: ProjectSession
    let setMode: (MainMode) -> Void
    let close: () -> Void
    @State private var query = ""
    @State private var highlighted = 0
    @State private var values: [String: String] = [:]
    @FocusState private var focused: Bool

    private struct Entry: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let symbol: String
        let sequence: GitSequence?
        let perform: @MainActor () -> Void
    }

    private var entries: [Entry] {
        var all: [Entry] = session.sequences.map { sequence in
            Entry(id: sequence.id.uuidString, title: sequence.name,
                  subtitle: "Sequence · \(sequence.steps.count) steps" + (sequence.shortcut.map { " · ⌃⌥\($0)" } ?? ""),
                  symbol: "play.fill", sequence: sequence) { [session] in session.startSequence(sequence) }
        }
        let actions: [(String, String, @MainActor () -> Void)] = [
            ("Fetch all", "arrow.clockwise", { [session] in Task { await session.fetchAll() } }),
            ("Pull all…", "arrow.down.to.line", { [session] in session.beginSync(.pull) }),
            ("Push…", "arrow.up.to.line", { [session] in session.beginSync(.push) }),
            ("Sync submodules…", SyncFlow.Kind.sync.symbol, { [session] in session.beginSync(.sync) }),
            ("Update submodules to latest…", SyncFlow.Kind.update.symbol, { [session] in session.beginSync(.update) }),
            ("Set up submodules…", SyncFlow.Kind.setUp.symbol, { [session] in session.beginSync(.setUp, scope: .some(nil)) }),
            ("Commit…", "checkmark.circle", { [session] in session.beginCommit() }),
            ("Stash…", "tray.and.arrow.down", { [session] in session.showsStash = true }),
            ("Refresh status", "arrow.triangle.2.circlepath", { [session] in session.refreshAll() }),
            ("Show Changes", "list.bullet", { setMode(.changes) }),
            ("Show History", "clock", { setMode(.history) }),
            ("Show Branches", "arrow.triangle.branch", { setMode(.branches) }),
            ("Edit Sequences", "list.number", { setMode(.sequences) }),
        ]
        all += actions.map { title, symbol, perform in
            Entry(id: title, title: title, subtitle: "Action", symbol: symbol, sequence: nil, perform: perform)
        }
        let words = query.lowercased().split(separator: " ")
        guard !words.isEmpty else { return all }
        return all.filter { entry in words.allSatisfy { entry.title.lowercased().contains($0) } }
            .sorted { $0.title.lowercased().hasPrefix(query.lowercased()) && !$1.title.lowercased().hasPrefix(query.lowercased()) }
    }

    var body: some View {
        let results = entries
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Run a sequence or action", text: $query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($focused)
                    .onSubmit { activate(results, preview: false) }
                Text("esc").font(.subheadline).foregroundStyle(.secondary)
            }
            .padding(14)
            Divider()
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(Array(results.enumerated()), id: \.element.id) { index, entry in
                        row(entry, isHighlighted: index == highlighted)
                            .onTapGesture { highlighted = index; activate(results, preview: false) }
                        if index == highlighted, let sequence = entry.sequence, !sequence.variables.isEmpty {
                            variableFields(sequence)
                        }
                    }
                }
                .padding(6)
            }
            .frame(height: 300)
            Divider()
            HStack(spacing: 16) {
                Text("↩ Run").font(.subheadline)
                Text("⌘↩ Preview commands first").font(.subheadline)
                Text("↑↓ Choose").font(.subheadline)
                Spacer()
            }
            .foregroundStyle(.secondary)
            .padding(10)
        }
        .frame(width: 560)
        .onAppear { focused = true }
        .onChange(of: query) { highlighted = 0 }
        .onKeyPress(.downArrow) { highlighted = min(highlighted + 1, max(results.count - 1, 0)); return .handled }
        .onKeyPress(.upArrow) { highlighted = max(highlighted - 1, 0); return .handled }
        .onKeyPress(.escape) { close(); return .handled }
        .background {
            Button("") { activate(results, preview: true) }
                .keyboardShortcut(.return, modifiers: .command)
                .hidden()
        }
    }

    private func row(_ entry: Entry, isHighlighted: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: entry.symbol)
                .foregroundStyle(isHighlighted ? .white : .accentColor)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 6).fill(isHighlighted ? Color.accentColor : Color.primary.opacity(0.06)))
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.title).fontWeight(.semibold)
                Text(entry.subtitle).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(isHighlighted ? Color.accentColor.opacity(0.12) : .clear))
        .contentShape(Rectangle())
    }

    private func variableFields(_ sequence: GitSequence) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(sequence.variables, id: \.self) { name in
                HStack {
                    Text("{\(name)}").font(.callout.monospaced()).foregroundStyle(.purple)
                    TextField(sequence.lastValues[name] ?? name, text: Binding(get: { values[name] ?? "" }, set: { values[name] = $0 }))
                        .textFieldStyle(.roundedBorder)
                }
            }
        }
        .padding(.horizontal, 46)
        .padding(.bottom, 6)
    }

    private func activate(_ results: [Entry], preview: Bool) {
        guard highlighted < results.count else { return }
        let entry = results[highlighted]
        close()
        Task {
            try? await Task.sleep(for: .milliseconds(250))
            if let sequence = entry.sequence {
                let filled = values.filter { !$0.value.isEmpty }
                session.startSequence(sequence, values: filled, runImmediately: !preview)
            } else {
                entry.perform()
            }
        }
    }
}

// MARK: - Toolbar menu (board 8c)

struct SequencesToolbarMenu: View {
    let session: ProjectSession
    let setMode: (MainMode) -> Void

    var body: some View {
        Menu {
            let shown = session.sequences.filter(\.showInToolbar)
            let own = shown.filter { $0.scope == .project }
            let shared = shown.filter { $0.scope == .allProjects }
            if !own.isEmpty {
                Section(session.name) { ForEach(own) { item($0) } }
            }
            if !shared.isEmpty {
                Section("All projects") { ForEach(shared) { item($0) } }
            }
            Divider()
            Button("Run Sequence or Action… (⌘K)") { session.showsQuickRun = true }
            Button("Edit Sequences") { setMode(.sequences) }
        } label: {
            Label("Sequences", systemImage: "play.square.stack")
        }
        .labelStyle(.iconOnly)
        .help("Run a saved sequence (⌘K to search everything)")
        .disabled(session.assessment == nil)
    }

    private func item(_ sequence: GitSequence) -> some View {
        Button {
            session.startSequence(sequence)
        } label: {
            Text(sequence.name + (sequence.shortcut.map { "   ⌃⌥\($0)" } ?? ""))
        }
    }
}
