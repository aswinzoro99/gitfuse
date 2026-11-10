import AppKit
import GitFuseCore
import SwiftUI

/// Root of a project window.
///
/// When macOS restores a window, its project arrives a moment after the view first appears, so this reacts to `ref`
/// changing rather than reading it once. A window that never gets a project (e.g. created by the system) closes and
/// shows the welcome window instead.
struct ProjectWindowRoot: View {
    let ref: ProjectRef?
    @Environment(AppModel.self) private var appModel
    @State private var session: ProjectSession?
    @State private var hostWindow: NSWindow?

    var body: some View {
        Group {
            if let session {
                ProjectWindow(session: session)
            } else {
                Color.clear
                    .frame(minWidth: 760, minHeight: 480)
                    .background(WindowAccessor { hostWindow = $0 })
            }
        }
        .capturesWindowActions()
        .task(id: ref) {
            if let ref {
                if session?.id != ref.id { session = appModel.session(for: ref) }
                return
            }
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled, session == nil else { return }
            hostWindow?.close()
            appModel.showWelcome()
        }
    }
}

/// What the main area shows.
enum MainMode: String, CaseIterable, Identifiable {
    case changes, history, branches, sequences

    var id: String { rawValue }

    var title: String {
        switch self {
        case .changes: "Changes"
        case .history: "History"
        case .branches: "Branch Board"
        case .sequences: "Sequences"
        }
    }

    /// The toolbar's tabs. Branches live in History's list and the toolbar's branch popup; the drag-and-drop board is
    /// in Project › Branch Board.
    static let toolbarModes: [MainMode] = [.changes, .history, .sequences]
}

struct ProjectWindow: View {
    @Bindable var session: ProjectSession
    @Environment(AppModel.self) private var appModel
    @SceneStorage("showsCommandLog") private var showsCommandLog = true
    @SceneStorage("mainMode") private var mainMode = MainMode.changes
    @State private var columnVisibility = NavigationSplitViewVisibility.all

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            RepoSidebar(session: session)
        } detail: {
            DrawerSplit(isOpen: showsCommandLog) {
                if case .ready = session.state {
                    Group {
                        switch mainMode {
                        case .changes: ChangesWorkspace(session: session)
                        case .history: HistoryWorkspace(session: session)
                        case .branches: BranchesWorkspace(session: session)
                        case .sequences: SequencesWorkspace(session: session)
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if let run = session.quickAction {
                            QuickActionToast(run: run, session: session)
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                        } else if let offer = session.undoOffer {
                            UndoToast(offer: offer, session: session)
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                        }
                    }
                    .animation(.snappy, value: session.undoOffer?.id)
                    .animation(.snappy, value: session.quickAction?.id)
                } else {
                    ProjectDetail(session: session)
                }
            } drawer: {
                switch session.drawerTab {
                case .commandLog:
                    CommandLogPanel(model: session.logModel, drawerTab: $session.drawerTab) { showsCommandLog = false }
                case .terminal:
                    TerminalPanel(session: session, drawerTab: $session.drawerTab) { showsCommandLog = false }
                }
            } collapsedBar: {
                CommandLogCollapsedBar(model: session.logModel, openTerminal: {
                    session.drawerTab = .terminal
                    showsCommandLog = true
                }) {
                    session.drawerTab = .commandLog
                    showsCommandLog = true
                }
            }
        }
        .frame(minWidth: 820, minHeight: 500)
        .navigationTitle(session.name)
        .toolbar(removing: .title)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                // One line: a toolbar item is a single-height capsule on macOS 26+, so a second line gets clipped.
                // Just the branch here (kept short so the buttons fit on a 13" screen); the submodule summary is
                // in the tooltip and the sidebar.
                HStack(spacing: 8) {
                    ProjectSwitcherButton(current: session)
                        .fixedSize()
                        .layoutPriority(1)
                    if let head = session.head {
                        // Fixed size, shortened by hand: a flexible-width text got squeezed and clipped by the
                        // capsule's trailing edge. Clicking it opens the branch popup.
                        ToolbarBranchButton(session: session, label: Self.toolbarBranch(head.label), help: subtitle)
                    }
                }
                .padding(.trailing, 6)
            }
            ToolbarItem(placement: .automatic) {
                Picker("View", selection: $mainMode) {
                    ForEach(MainMode.toolbarModes) { mode in Text(mode.title).tag(mode) }
                    if mainMode == .branches { Text(MainMode.branches.title).tag(MainMode.branches) }
                }
                .pickerStyle(.segmented)
                .help("Changes ⌃⌘1 · History ⌃⌘2 · Sequences ⌃⌘4 · Branch Board ⌃⌘3")
            }
            ToolbarItemGroup(placement: .automatic) {
                SyncToolbarButtons(session: session)
                SequencesToolbarMenu(session: session) { mainMode = $0 }
            }
            if #available(macOS 26.0, *) {
                // macOS 26 packs items to the leading edge; this pushes the log toggle to the trailing edge.
                ToolbarSpacer(.flexible)
            }
            ToolbarItem(placement: .automatic) {
                Toggle(isOn: $showsCommandLog) {
                    Label("Command Log", systemImage: "terminal")
                }
                .help("Show or hide the Command log (⇧⌘Y)")
            }
        }
        .background(WindowAccessor { window in
            appModel.router.attach(window, project: session.id) { [appModel, id = session.id] in
                appModel.sessionClosed(id)
            }
        })
        #if DEBUG
        .onAppear {
            if ProcessInfo.processInfo.environment["GITFUSE_DEBUG_HIDE_LOG"] != nil { showsCommandLog = false }
            // GITFUSE_DEBUG_TERMINAL=<command>: shows the Terminal tab and runs the command in its shell (Return included).
            if let command = ProcessInfo.processInfo.environment["GITFUSE_DEBUG_TERMINAL"] {
                session.drawerTab = .terminal
                showsCommandLog = true
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    session.terminals.selected?.type(command + "\r")
                    // With GITFUSE_SNAPSHOT_DIR: write the terminal's geometry next to the snapshots.
                    try? await Task.sleep(for: .seconds(1))
                    if let folder = ProcessInfo.processInfo.environment["GITFUSE_SNAPSHOT_DIR"], let view = session.terminals.selected?.view {
                        let terminal = view.getTerminal()
                        var chain: [String] = []
                        var current: NSView? = view
                        while let node = current {
                            chain.append("\(type(of: node)) frame=\(node.frame) hidden=\(node.isHidden) alpha=\(node.alphaValue) layer=\(node.layer.map { "op=\($0.opacity) hidden=\($0.isHidden)" } ?? "-")")
                            current = node.superview
                        }
                        let text = "visibleRect=\(view.visibleRect) hiddenAncestor=\(view.isHiddenOrHasHiddenAncestor) containers=\(TerminalDebug.containersMade)\n"
                            + chain.joined(separator: "\n") + "\n"
                            + "frame=\(view.frame) superview=\(view.superview.map { "\($0.frame)" } ?? "nil") "
                            + "window=\(view.window != nil) cols=\(terminal.cols) rows=\(terminal.rows)\n"
                            + (0..<terminal.rows).compactMap { terminal.getLine(row: $0)?.translateToString(trimRight: true) }
                                .joined(separator: "\n")
                        try? text.write(toFile: folder + "/terminal-debug.txt", atomically: true, encoding: .utf8)
                        // Rendered from two levels up (the panel's host), as the window draws it: catches a terminal
                        // that's attached but placed outside its container.
                        if let host = view.superview?.superview, let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                            host.cacheDisplay(in: host.bounds, to: bitmap)
                            try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(filePath: folder + "/terminal.png"))
                        }
                    }
                }
            }
            // GITFUSE_DEBUG_PREFILL=<project>: presses Prefill once something is checked (sends to Gemini if a key is saved).
            if ProcessInfo.processInfo.environment["GITFUSE_DEBUG_PREFILL"] == session.name {
                Task {
                    for _ in 0..<150 where !session.canPrefillCommitMessage { try? await Task.sleep(for: .milliseconds(100)) }
                    try? await Task.sleep(for: .seconds(1))
                    session.prefillCommitMessage()
                }
            }
            // GITFUSE_DEBUG_WHATS_NEW=<project>: opens What's New once status is read.
            if ProcessInfo.processInfo.environment["GITFUSE_DEBUG_WHATS_NEW"] == session.name {
                Task {
                    for _ in 0..<150 where session.status?.refreshedAt == nil { try? await Task.sleep(for: .milliseconds(100)) }
                    try? await Task.sleep(for: .seconds(1))
                    session.showsWhatsNew = true
                }
            }
            // GITFUSE_DEBUG_BRANCH_POPOVER=<project>: opens the toolbar's branch popup.
            if ProcessInfo.processInfo.environment["GITFUSE_DEBUG_BRANCH_POPOVER"] == session.name {
                Task {
                    for _ in 0..<50 where session.status?.refreshedAt == nil { try? await Task.sleep(for: .milliseconds(100)) }
                    try? await Task.sleep(for: .seconds(1))
                    session.showsBranchPopover = true
                }
            }
            // GITFUSE_DEBUG_REF_SHEET=<project>:<repo>:reset|checkout|tag|edit|rename|compare|worktree|newbranch|revert|undo|rebase|squash|drop[:<revision>][:continue|:run]
            // opens that sheet or plan card; :continue presses the rebase editor's Continue, :run also presses Run.
            let refSheet = (ProcessInfo.processInfo.environment["GITFUSE_DEBUG_REF_SHEET"] ?? "").split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            if refSheet.count >= 3, refSheet[0] == session.name {
                let repository = refSheet[1], revision = refSheet.count > 3 ? refSheet[3] : "HEAD~1"
                Task {
                    for _ in 0..<50 where session.status?.refreshedAt == nil { try? await Task.sleep(for: .milliseconds(100)) }
                    try? await Task.sleep(for: .seconds(1))
                    switch refSheet[2] {
                    case "reset": session.beginReset(to: revision, label: revision, in: repository)
                    case "checkout": session.show(.checkoutRevision(repository: repository, revision: revision))
                    case "tag": session.show(.newTag(repository: repository, commit: revision, label: revision))
                    case "edit": session.beginEditMessage(in: repository, parent: "HEAD~1")
                    case "rename": session.show(.rename(repository: repository, branch: revision))
                    case "newbranch": session.show(.newBranch(repository: repository, startPoint: revision))
                    case "compare": session.show(.compare(repository: repository, target: .revisions(base: "HEAD", other: revision),
                                                          title: "\(revision) compared with HEAD"))
                    case "worktree": session.show(.compare(repository: repository, target: .workingTree(revision: revision),
                                                           title: "Your files compared with \(revision)"))
                    case "revert": session.present(.revert(commit: revision, subject: revision, isMerge: false), in: repository)
                    case "switch": session.present(.switchTo(branch: revision), in: repository)
                    case "rebase", "squash", "drop":
                        // From <revision>; squash/drop set up the newest commit (squash: into the one before it).
                        let runner = session.appModelRunner!
                        let context = ActionContext(.background("Debug"), recorder: session.log)
                        if let from = await RevisionResolver.resolve(revision, repository: repository, root: session.root, runner: runner, action: context),
                           let head = await RevisionResolver.resolve("HEAD", repository: repository, root: session.root, runner: runner, action: context) {
                            let preset: RebasePreset? = switch refSheet[2] {
                            case "squash": .action(hash: head.hash, .squash)
                            case "drop": .action(hash: head.hash, .drop)
                            default: nil
                            }
                            session.beginInteractiveRebase(from: from.hash, in: repository, preset: preset)
                        }
                    case "undo":
                        if let commit = try? await HistoryLoader.load(repository: repository, root: session.root, runner: session.appModelRunner!,
                                                                      allBranches: false, limit: 1,
                                                                      action: ActionContext(.background("Debug"), recorder: session.log)).get().first {
                            session.beginUndoCommit(commit, in: repository)
                        }
                    default: break
                    }
                    // A last ":run" presses Run on the plan card (never confirms destructive steps).
                    if refSheet.last == "run" {
                        for _ in 0..<150 where session.actionPlan == nil { try? await Task.sleep(for: .milliseconds(100)) }
                        try? await Task.sleep(for: .seconds(2))
                        await session.actionPlan?.run()
                    }
                }
            }
            // GITFUSE_DEBUG_MODE=changes|history|branches picks the main view.
            if let mode = ProcessInfo.processInfo.environment["GITFUSE_DEBUG_MODE"].flatMap(MainMode.init(rawValue:)) { mainMode = mode }
        }
        .task {
            // GITFUSE_DEBUG_SEQUENCE=<project>:<sequence name>[:<variable>=<value>][:run] opens a sequence's run sheet
            // (⌘K-style), and with :run presses Run.
            if ProcessInfo.processInfo.environment["GITFUSE_DEBUG_UNDO"] == session.name {
                // GITFUSE_DEBUG_UNDO=<project>: once the Undo toast appears, press Undo and run its plan.
                Task {
                    for _ in 0..<600 where session.undoOffer == nil { try? await Task.sleep(for: .milliseconds(100)) }
                    try? await Task.sleep(for: .seconds(3))
                    session.commitFlow = nil
                    try? await Task.sleep(for: .seconds(1))
                    session.beginUndo()
                    for _ in 0..<50 where session.actionPlan == nil { try? await Task.sleep(for: .milliseconds(100)) }
                    try? await Task.sleep(for: .seconds(2))
                    if let plan = session.actionPlan {
                        plan.confirmedDestructive = plan.plan.hasDestructiveSteps
                        await plan.run()
                    }
                }
            }
            if ProcessInfo.processInfo.environment["GITFUSE_DEBUG_PROJECT_SETTINGS"] == session.name {
                // GITFUSE_DEBUG_PROJECT_SETTINGS=<project> opens Project Settings (view only).
                for _ in 0..<50 where session.status?.refreshedAt == nil { try? await Task.sleep(for: .milliseconds(100)) }
                session.showsProjectSettings = true
            }
            if ProcessInfo.processInfo.environment["GITFUSE_DEBUG_QUICK_RUN"] == session.name {
                // GITFUSE_DEBUG_QUICK_RUN=<project> opens the ⌘K palette.
                for _ in 0..<50 where session.status?.refreshedAt == nil { try? await Task.sleep(for: .milliseconds(100)) }
                session.showsQuickRun = true
            }
            let parts = (ProcessInfo.processInfo.environment["GITFUSE_DEBUG_SEQUENCE"] ?? "").split(separator: ":").map(String.init)
            guard parts.count >= 2, parts[0] == session.name else { return }
            for _ in 0..<50 where session.status?.refreshedAt == nil { try? await Task.sleep(for: .milliseconds(100)) }
            guard let sequence = session.sequences.first(where: { $0.name == parts[1] }) else { return }
            var values: [String: String] = [:]
            for part in parts.dropFirst(2) where part.contains("=") {
                let pair = part.split(separator: "=", maxSplits: 1).map(String.init)
                values[pair[0]] = pair.count > 1 ? pair[1] : ""
            }
            session.startSequence(sequence, values: values)
            if parts.last == "run", let run = session.sequenceRun {
                try? await Task.sleep(for: .seconds(2))
                Task {
                    // Presses Continue / Push at each stop, after a moment for a snapshot.
                    while run.phase != .finished, run.phase != .stopped {
                        try? await Task.sleep(for: .seconds(3))
                        if run.phase == .waiting { run.proceed() }
                    }
                }
                await run.start()
            }
        }
        #endif
        .sheet(item: $session.discardRequest) { request in
            DiscardSheet(session: session, request: request) { session.discardRequest = nil }
        }
        .sheet(item: $session.commitFlow) { flow in
            CommitPlanSheet(flow: flow, session: session) { session.commitFlow = nil }
                .interactiveDismissDisabled(flow.phase == .running)
        }
        .sheet(item: $session.syncFlow) { flow in
            SyncSheet(flow: flow, session: session) { session.syncFlow = nil }
                .interactiveDismissDisabled(flow.phase == .running)
        }
        .sheet(isPresented: $session.showsProjectSettings) {
            ProjectSettingsSheet(session: session) { session.showsProjectSettings = false }
        }
        .sheet(isPresented: $session.showsStash) {
            StashSheet(session: session) { session.showsStash = false }
        }
        .sheet(item: $session.sequenceRun) { run in
            SequenceRunSheet(run: run) { session.sequenceRun = nil }
                .interactiveDismissDisabled(run.phase == .running || run.phase == .waiting)
        }
        .sheet(isPresented: $session.showsQuickRun) {
            QuickRunPalette(session: session, setMode: { mainMode = $0 }) { session.showsQuickRun = false }
        }
        .sheet(item: $session.actionPlan) { model in
            ActionPlanSheet(model: model) { session.actionPlan = nil }
                .interactiveDismissDisabled(model.phase == .running)
        }
        .sheet(item: $session.refSheet) { sheet in
            RefSheetView(sheet: sheet, session: session) { session.refSheet = nil }
        }
        .sheet(item: $session.prefillSent) { result in
            PrefillSentSheet(result: result) { session.prefillSent = nil }
        }
        .sheet(isPresented: $session.showsWhatsNew) {
            WhatsNewSheet(session: session) { session.showsWhatsNew = false }
        }
        .onChange(of: session.requestedMode) { _, mode in
            guard let mode else { return }
            mainMode = mode
            session.requestedMode = nil
        }
        .focusedSceneValue(\.mainMode, $mainMode)
        .focusedSceneValue(\.projectSession, session)
        // Plan cards and the Command log can type a command into the Terminal (not run) so the owner tries it.
        .environment(\.typeIntoTerminal) { command, folder in
            session.typeIntoTerminal(command, folder: folder)
            showsCommandLog = true
        }
        .focusedSceneValue(\.commandLogVisible, $showsCommandLog)
        .dropDestination(for: URL.self) { urls, _ in
            let folders = urls.filter(\.isFileURL)
            guard !folders.isEmpty else { return false }
            Task { await appModel.open(folders) }
            return true
        }
    }

    private var subtitle: String {
        guard let graph = session.graph, let head = session.head else { return "" }
        return "\(head.label) · \(graph.summary.label)"
    }

    /// The branch for the toolbar, shortened in the middle past 28 characters (the tooltip has it in full).
    static func toolbarBranch(_ label: String, limit: Int = 28) -> String {
        guard label.count > limit else { return label }
        let keep = limit - 1
        return label.prefix(keep - keep / 2) + "…" + label.suffix(keep / 2)
    }
}

/// The main area above, the Command log drawer below, with a drag handle between them (board 5).
///
/// A SwiftUI split rather than `VSplitView`: the AppKit split view ignores the toolbar's safe area, so content at the
/// top of the main area slid under the toolbar.
private struct DrawerSplit<Main: View, Drawer: View, CollapsedBar: View>: View {
    var isOpen: Bool
    @ViewBuilder var main: Main
    @ViewBuilder var drawer: Drawer
    @ViewBuilder var collapsedBar: CollapsedBar
    @SceneStorage("commandLogHeight") private var drawerHeight = 320.0
    @State private var dragStartHeight: Double?

    private let minimumMain = 160.0
    private let minimumDrawer = 150.0

    var body: some View {
        GeometryReader { geometry in
            let maximum = max(minimumDrawer, geometry.size.height - minimumMain)
            let height = min(max(drawerHeight, minimumDrawer), maximum)
            VStack(spacing: 0) {
                main.frame(maxWidth: .infinity, maxHeight: .infinity)
                if isOpen {
                    handle(maximum: maximum)
                    drawer.frame(height: height)
                } else {
                    Divider()
                    collapsedBar
                }
            }
        }
    }

    private func handle(maximum: Double) -> some View {
        ZStack {
            Rectangle().fill(Color(nsColor: .controlBackgroundColor))
            Capsule()
                .fill(.tertiary)
                .frame(width: 36, height: 4)
        }
        .frame(height: 9)
        .overlay(alignment: .top) { Divider() }
        .contentShape(Rectangle())
        .pointerStyle(.frameResize(position: .top))
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    let start = dragStartHeight ?? drawerHeight
                    dragStartHeight = start
                    drawerHeight = min(max(start - value.translation.height, minimumDrawer), maximum)
                }
                .onEnded { _ in dragStartHeight = nil }
        )
        .accessibilityLabel("Resize Command log")
    }
}

// MARK: - Focused values for menu commands

struct ProjectSessionKey: FocusedValueKey {
    typealias Value = ProjectSession
}

struct CommandLogVisibleKey: FocusedValueKey {
    typealias Value = Binding<Bool>
}

struct MainModeKey: FocusedValueKey {
    typealias Value = Binding<MainMode>
}

extension FocusedValues {
    var projectSession: ProjectSession? {
        get { self[ProjectSessionKey.self] }
        set { self[ProjectSessionKey.self] = newValue }
    }

    var commandLogVisible: Binding<Bool>? {
        get { self[CommandLogVisibleKey.self] }
        set { self[CommandLogVisibleKey.self] = newValue }
    }

    var mainMode: Binding<MainMode>? {
        get { self[MainModeKey.self] }
        set { self[MainModeKey.self] = newValue }
    }
}

/// Fetch all / Pull all / Push… (board 1 toolbar).
private struct SyncToolbarButtons: View {
    let session: ProjectSession

    var body: some View {
        let ready = session.assessment != nil && session.syncFlow == nil && session.commitFlow == nil
        // The buttons act on the sidebar selection: "All repos" = everything, one repository = only that one.
        let scope = session.actionScope
        let short = scope.map { $0.isEmpty ? session.name : ($0 as NSString).lastPathComponent }
        Button {
            Task { await session.fetchAll(title: short.map { "Fetch \($0)" } ?? "Fetch all", only: scope.map { [$0] }) }
        } label: {
            if session.isFetching {
                Label { Text("Fetching…") } icon: { ProgressView().controlSize(.small) }
            } else {
                Label(short.map { "Fetch \($0)" } ?? "Fetch all", systemImage: "arrow.clockwise")
            }
        }
        .labelStyle(.titleAndIcon)
        .disabled(!ready || session.isFetching)
        .help(fetchHelp)
        Button {
            session.beginSync(.pull)
        } label: {
            Label(short.map { "Pull \($0)" } ?? "Pull all", systemImage: "arrow.down.to.line")
        }
        .labelStyle(.titleAndIcon)
        .disabled(!ready)
        .help(scope == nil
              ? "Fetch, then fast-forward every repository to what it should be. Shows the plan first."
              : "Fetch \(short ?? ""), then fast-forward only it to its upstream, like `git pull` inside it. Select All repos to pull everything.")
        Button {
            session.beginSync(.push)
        } label: {
            Label(pushTitle(short), systemImage: "arrow.up.to.line")
        }
        .labelStyle(.titleAndIcon)
        .disabled(!ready)
        .help(scope == nil
              ? "Check readiness, then push submodules first and the parent last. Shows the plan first."
              : "Check readiness, then push only \(short ?? ""). Select All repos to push everything in order.")
    }

    private func pushTitle(_ short: String?) -> String {
        let ahead = short == nil ? session.health?.commitsToPush ?? 0 : session.status?.statuses[session.actionScope ?? ""]?.ahead ?? 0
        let title = short.map { "Push \($0)…" } ?? "Push…"
        return ahead > 0 ? "\(title) ↑\(ahead)" : title
    }

    private var fetchHelp: String {
        var text = session.actionScope == nil
            ? "Fetch every repository from its remotes, 8 at a time (never changes your branches or files)."
            : "Fetch only the selected repository (never changes your branches or files). Select All repos to fetch everything."
        if let date = session.lastFetchAttempt { text += " Last: \(Format.clock(date))." }
        if !session.fetchFailures.isEmpty { text += " Failed: \(session.fetchFailures.keys.sorted().joined(separator: ", "))." }
        return text
    }
}
