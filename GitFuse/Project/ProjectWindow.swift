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
        case .branches: "Branches"
        case .sequences: "Sequences"
        }
    }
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
                        if let offer = session.undoOffer {
                            UndoToast(offer: offer, session: session)
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                        }
                    }
                    .animation(.snappy, value: session.undoOffer?.id)
                } else {
                    ProjectDetail(session: session)
                }
            } drawer: {
                CommandLogPanel(model: session.logModel) { showsCommandLog = false }
            } collapsedBar: {
                CommandLogCollapsedBar(model: session.logModel) { showsCommandLog = true }
            }
        }
        .frame(minWidth: 820, minHeight: 500)
        .navigationTitle(session.name)
        .toolbar(removing: .title)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                // Name over branch, as in the design, so the toolbar keeps room for its buttons on a 13" screen.
                VStack(alignment: .leading, spacing: 0) {
                    ProjectSwitcherButton(current: session)
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: 260, alignment: .leading)
                            .padding(.leading, 6)
                    }
                }
            }
            ToolbarItem(placement: .automatic) {
                Picker("View", selection: $mainMode) {
                    ForEach(MainMode.allCases) { mode in Text(mode.title).tag(mode) }
                }
                .pickerStyle(.segmented)
                .help("Changes ⌃⌘1 · History ⌃⌘2 · Branches ⌃⌘3 · Sequences ⌃⌘4")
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
        .focusedSceneValue(\.mainMode, $mainMode)
        .focusedSceneValue(\.projectSession, session)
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
        Button {
            Task { await session.fetchAll() }
        } label: {
            if session.isFetching {
                Label { Text("Fetching…") } icon: { ProgressView().controlSize(.small) }
            } else {
                Label("Fetch all", systemImage: "arrow.clockwise")
            }
        }
        .labelStyle(.titleAndIcon)
        .disabled(!ready || session.isFetching)
        .help(fetchHelp)
        Button {
            session.beginSync(.pull)
        } label: {
            Label("Pull all", systemImage: "arrow.down.to.line")
        }
        .labelStyle(.titleAndIcon)
        .disabled(!ready)
        .help("Fetch, then fast-forward every repository to what it should be. Shows the plan first.")
        Button {
            session.beginSync(.push)
        } label: {
            Label(pushTitle, systemImage: "arrow.up.to.line")
        }
        .labelStyle(.titleAndIcon)
        .disabled(!ready)
        .help("Check readiness, then push submodules first and the parent last. Shows the plan first.")
    }

    private var pushTitle: String {
        let ahead = session.health?.commitsToPush ?? 0
        return ahead > 0 ? "Push… ↑\(ahead)" : "Push…"
    }

    private var fetchHelp: String {
        var text = "Fetch every repository from its remotes (never changes your branches or files)."
        if let date = session.lastFetchAttempt { text += " Last: \(Format.clock(date))." }
        if !session.fetchFailures.isEmpty { text += " Failed: \(session.fetchFailures.keys.sorted().joined(separator: ", "))." }
        return text
    }
}
