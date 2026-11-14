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
    case changes, history, branches, sequences, stashes, pullRequests

    var id: String { rawValue }

    var title: String {
        switch self {
        case .changes: "Changes"
        case .history: "History"
        case .branches: "Branch Board"
        case .sequences: "Sequences"
        case .stashes: "Stashes"
        case .pullRequests: "Pull Requests"
        }
    }

    /// The toolbar's tabs. Branches live in History's list and the toolbar's branch popup; the drag-and-drop board is
    /// in Branch › Branch Board.
    static let toolbarModes: [MainMode] = [.changes, .history, .stashes, .sequences, .pullRequests]
}

struct ProjectWindow: View {
    @Bindable var session: ProjectSession
    @Environment(AppModel.self) private var appModel
    // Collapsed to start with: its bar still shows the last command, and one click (or ⇧⌘Y) opens it.
    @SceneStorage("showsCommandLog") private var showsCommandLog = false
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
                        case .stashes: StashWorkspace(session: session)
                        case .pullRequests: PullRequestWorkspace(session: session)
                        }
                    }
                    // Bottom right, clear of the commit box under the changes list.
                    .overlay(alignment: .bottomTrailing) {
                        Group {
                            if let run = session.quickAction {
                                QuickActionToast(run: run, session: session)
                            } else if let offer = session.undoOffer {
                                UndoToast(offer: offer, session: session)
                            }
                        }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .padding(.trailing, 16)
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
                .help("Changes ⌃⌘1 · History ⌃⌘2 · Stashes and shelves ⌃⌘5 · Sequences ⌃⌘4 · Pull requests ⌃⌘6")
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
        .modifier(ProjectDebugHooks(session: session, showsCommandLog: $showsCommandLog, mainMode: $mainMode))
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
        .sheet(item: $session.shelveRequest) { request in
            ShelveSheet(session: session, request: request) { session.shelveRequest = nil }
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
            Label(pullTitle(short), systemImage: "arrow.down.to.line")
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

    private func pullTitle(_ short: String?) -> String {
        let behind = short == nil ? session.health?.commitsToPull ?? 0 : session.status?.statuses[session.actionScope ?? ""]?.behind ?? 0
        let title = short.map { "Pull \($0)" } ?? "Pull all"
        return behind > 0 ? "\(title) ↓\(behind)" : title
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
