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

struct ProjectWindow: View {
    let session: ProjectSession
    @Environment(AppModel.self) private var appModel
    @SceneStorage("showsCommandLog") private var showsCommandLog = true

    var body: some View {
        DrawerSplit(isOpen: showsCommandLog) {
            ProjectOverview(session: session)
        } drawer: {
            CommandLogPanel(model: session.logModel) { showsCommandLog = false }
        } collapsedBar: {
            CommandLogCollapsedBar(model: session.logModel) { showsCommandLog = true }
        }
        .frame(minWidth: 760, minHeight: 480)
        .navigationTitle(session.name)
        .toolbar(removing: .title)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                HStack(spacing: 10) {
                    ProjectSwitcherButton(current: session)
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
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
        guard let assessment = session.assessment else { return "" }
        return "\(assessment.head.label) · \(assessment.submodules.label)"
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

/// The main area until the repo tree and changes list arrive: what GitFuse found, plus warnings.
private struct ProjectOverview: View {
    let session: ProjectSession
    @Environment(AppModel.self) private var appModel

    var body: some View {
        switch session.state {
        case .opening:
            ProgressView("Opening \(session.name)…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let error):
            ContentUnavailableView {
                Label("Can't open \(session.name)", systemImage: "exclamationmark.triangle")
            } description: {
                Text(failureText(error))
            } actions: {
                Button("Try Again") { Task { await session.reassess(appModel: appModel) } }
                Button("Remove from Recents") { appModel.removeRecent(session.id) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .ready(let assessment):
            VStack(spacing: 0) {
                if !assessment.submodules.uninitialized.isEmpty {
                    UninitializedSubmodulesBanner(paths: assessment.submodules.uninitialized)
                }
                Spacer(minLength: 12)
                summary(assessment)
                Spacer(minLength: 12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))
        }
    }

    private func summary(_ assessment: RepoAssessment) -> some View {
        VStack(spacing: 10) {
            Text(assessment.name)
                .font(.title.weight(.semibold))
            HStack(spacing: 6) {
                Text(FilePaths.abbreviatingHome(assessment.root.path))
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([assessment.root]) }
                    .buttonStyle(.link)
                    .font(.callout)
            }
            HStack(spacing: 18) {
                if assessment.head.isDetached {
                    Label(assessment.head.label, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                } else {
                    Label(assessment.head.label, systemImage: "arrow.triangle.branch")
                }
                Label(assessment.submodules.label, systemImage: "shippingbox")
            }
            .font(.callout)
            .padding(.top, 4)
            Text("Every git command GitFuse runs for this project appears in the Command log, exactly as it ran.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 8)
        }
        .padding(24)
    }

    private func failureText(_ error: RepoOpenError) -> String {
        switch error {
        case .notFound: "The folder \(FilePaths.abbreviatingHome(error.path)) doesn't exist anymore."
        case .permissionDenied: "GitFuse isn't allowed to read \(FilePaths.abbreviatingHome(error.path))."
        case .notARepository(_, let message), .gitFailed(_, let message), .ownedByAnotherUser(_, let message):
            "git said: \(message.trimmed)"
        case .notAFolder: "\(FilePaths.abbreviatingHome(error.path)) isn't a folder."
        case .bareRepository: "It's a bare repository, with no working files."
        }
    }
}

/// Amber warning for submodules that were never initialized, with the exact command to fix it.
private struct UninitializedSubmodulesBanner: View {
    let paths: [String]
    private let command = "git submodule update --init --recursive"

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.title3)
            VStack(alignment: .leading, spacing: 6) {
                Text(paths.count == 1 ? "1 submodule isn't initialized" : "\(paths.count) submodules aren't initialized")
                    .fontWeight(.semibold)
                Text(paths.joined(separator: ", "))
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.tail)
                Text("GitFuse can't look inside them until they are. To initialize them, run this in the project folder:")
                    .font(.callout)
                HStack(spacing: 8) {
                    Text("$ \(command)")
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.06)))
                    Button("Copy") { Pasteboard.copy(command) }
                        .controlSize(.small)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(Color.orange.opacity(0.12))
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Focused values for menu commands

struct ProjectSessionKey: FocusedValueKey {
    typealias Value = ProjectSession
}

struct CommandLogVisibleKey: FocusedValueKey {
    typealias Value = Binding<Bool>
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
}
