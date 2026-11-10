import GitFuseCore
import SwiftUI

/// The welcome window: first-launch setup (board 9d) until the owner opens a project or skips, then the projects
/// home (board 9).
struct WelcomeWindow: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismissWindow) private var dismissWindow
    @AppStorage(PreferenceKey.didCompleteFirstLaunch) private var didCompleteFirstLaunch = false
    @AppStorage(PreferenceKey.showWelcomeOnLaunch) private var showWelcomeOnLaunch = true
    @State private var isDropTargeted = false
    @MainActor private static var handledLaunch = false

    var body: some View {
        Group {
            if didCompleteFirstLaunch {
                ProjectsHomeView(isDropTargeted: isDropTargeted)
            } else {
                FirstLaunchView(isDropTargeted: isDropTargeted)
            }
        }
        .capturesWindowActions()
        .dropDestination(for: URL.self) { urls, _ in
            let folders = urls.filter(\.isFileURL)
            guard !folders.isEmpty else { return false }
            Task { await appModel.open(folders) }
            return true
        } isTargeted: { isDropTargeted = $0 }
        .task { await handleLaunch() }
    }

    /// The welcome window always appears at launch (so the app never starts without a window). When the owner turned
    /// it off and project windows were restored, it closes itself again.
    private func handleLaunch() async {
        guard !Self.handledLaunch else { return }
        Self.handledLaunch = true
        guard didCompleteFirstLaunch, !showWelcomeOnLaunch else { return }
        try? await Task.sleep(for: .milliseconds(700))
        if !appModel.sessions.isEmpty { dismissWindow(id: WindowID.welcome) }
    }
}

// MARK: - Board 9: projects home

private struct ProjectsHomeView: View {
    var isDropTargeted: Bool
    @Environment(AppModel.self) private var appModel
    @State private var showsSetupChecks = false
    private static let sidebarWidth: CGFloat = 380

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                sidebar
                    .frame(width: Self.sidebarWidth)
                Color.clear.frame(width: 1)
                RecentProjectsPanel(isDropTargeted: isDropTargeted)
            }
            // One band across the bottom, so git's card and the window's options share a centre line and a margin.
            HStack(spacing: 0) {
                GitStatusCard { showsSetupChecks = true }
                    .padding(.horizontal, WelcomeMetrics.sidebarInset)
                    .padding(.bottom, WelcomeMetrics.sidebarInset)
                    .frame(width: Self.sidebarWidth)
                Color.clear.frame(width: 1)
                WelcomeFooter()
                    .padding(.horizontal, WelcomeMetrics.panelInset)
                    .padding(.bottom, WelcomeMetrics.sidebarInset)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .background {
            HStack(spacing: 0) {
                Color(nsColor: .windowBackgroundColor).frame(width: Self.sidebarWidth)
                Divider()
                Color(nsColor: .controlBackgroundColor)
            }
            .ignoresSafeArea()
        }
        .frame(width: 1040, height: 640)
        .sheet(isPresented: $showsSetupChecks) { SetupChecksSheet() }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            Spacer().frame(height: 64)
            AppGlyph(size: 84)
            Wordmark(size: 28)
                .padding(.top, 18)
            Text("Version \(GitFuseCore.version) · personal build")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.top, 4)
            VStack(spacing: 4) {
                WelcomeActionRow(icon: "folder", title: "Open a repository…", subtitle: "Submodules are found automatically",
                                 shortcut: "⌘O") { appModel.presentOpenPanel() }
            }
            .padding(.top, 32)
            .padding(.horizontal, WelcomeMetrics.sidebarInset)
            Spacer()
        }
    }
}

/// The shared grid of the welcome window (board 9): the sidebar's rows and git's card have the same edges, the same
/// icon column and the same text column; the projects panel's header, drop zone and options share one inset.
private enum WelcomeMetrics {
    static let sidebarInset: CGFloat = 20
    static let panelInset: CGFloat = 22
    static let cardPadding: CGFloat = 12
    static let cardCorner: CGFloat = 10
    static let iconColumn: CGFloat = 30
    static let iconSpacing: CGFloat = 12
}

private struct WelcomeActionRow: View {
    var icon: String
    var title: String
    var subtitle: String
    var shortcut: String
    var action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: WelcomeMetrics.iconSpacing) {
                Image(systemName: icon)
                    .frame(width: WelcomeMetrics.iconColumn, height: WelcomeMetrics.iconColumn)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.07)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).fontWeight(.semibold)
                    Text(subtitle).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Text(shortcut).font(.callout).foregroundStyle(.secondary)
            }
            .padding(WelcomeMetrics.cardPadding)
            // Always drawn (as on board 9), so the row's edges line up with git's card below.
            .background(RoundedRectangle(cornerRadius: WelcomeMetrics.cardCorner, style: .continuous)
                .fill(Color.primary.opacity(isHovering ? 0.09 : 0.05)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}

/// git's state at the bottom of the welcome sidebar (replaces the board's GitHub card).
private struct GitStatusCard: View {
    var showSetupChecks: () -> Void
    @Environment(AppModel.self) private var appModel

    var body: some View {
        HStack(spacing: WelcomeMetrics.iconSpacing) {
            switch appModel.gitState {
            case .locating:
                ProgressView().controlSize(.small)
                    .frame(width: WelcomeMetrics.iconColumn)
                Text("Looking for git…").foregroundStyle(.secondary)
                Spacer()
            case .ready(let runner):
                Image(systemName: "checkmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.green)
                    .frame(width: WelcomeMetrics.iconColumn)
                    .accessibilityLabel("git found")
                VStack(alignment: .leading, spacing: 2) {
                    Text("git \(runner.installation.version.description)").fontWeight(.semibold)
                    Text(FilePaths.abbreviatingHome(runner.installation.executable.path))
                        .font(.subheadline.monospaced())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Setup checks…", action: showSetupChecks)
                    .buttonStyle(.link)
                    .font(.callout)
            case .failed(let error):
                GitProblemView(error: error)
            }
        }
        .padding(WelcomeMetrics.cardPadding)
        .background(RoundedRectangle(cornerRadius: WelcomeMetrics.cardCorner, style: .continuous)
            .fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: WelcomeMetrics.cardCorner, style: .continuous).strokeBorder(.separator))
    }
}

/// The window's options, in the bottom band (no divider, as on board 9).
private struct WelcomeFooter: View {
    @AppStorage(PreferenceKey.showWelcomeOnLaunch) private var showWelcomeOnLaunch = true

    var body: some View {
        HStack {
            Toggle("Show this window when GitFuse opens", isOn: $showWelcomeOnLaunch)
                .toggleStyle(.checkbox)
            Spacer()
            Text("↩ open · ⌥↩ open in new window")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}

/// git not found / too old, with the ways to fix it.
struct GitProblemView: View {
    var error: GitLocatorError
    @Environment(AppModel.self) private var appModel

    var body: some View {
        let text = GitProblemText(error)
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "xmark.octagon.fill").foregroundStyle(.red).accessibilityLabel("Problem")
            VStack(alignment: .leading, spacing: 6) {
                Text(text.title).fontWeight(.semibold)
                Text(text.detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    if error == .commandLineToolsMissing {
                        Button("Install Command Line Tools…") { appModel.installCommandLineTools() }
                    }
                    Button("Choose git…") { appModel.chooseGitBinary() }
                    if UserDefaults.standard.string(forKey: PreferenceKey.gitPathOverride) != nil {
                        Button("Use git from PATH") { appModel.useDefaultGit() }
                    }
                    Button("Check Again") { appModel.locateGit() }
                }
                .controlSize(.small)
            }
            Spacer(minLength: 0)
        }
    }
}

private struct RecentProjectsPanel: View {
    var isDropTargeted: Bool
    @Environment(AppModel.self) private var appModel
    @State private var filter = ""
    @State private var selection: ProjectID?
    @FocusState private var listFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Projects").font(.title3.weight(.bold))
                Spacer()
                SearchField(text: $filter, prompt: "Filter projects")
                    .frame(width: 220)
            }
            .padding(.horizontal, WelcomeMetrics.panelInset)
            .padding(.top, 20)
            .padding(.bottom, 10)

            if appModel.recents.isEmpty {
                // Centred in the panel (the VStack is leading-aligned, so it needs the full width too).
                ContentUnavailableView {
                    Label("No projects yet", systemImage: "tray")
                } description: {
                    Text("Open a repository, or drop its folder here.")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                list
            }

            FolderDropZone(isTargeted: isDropTargeted)
                .padding(.horizontal, WelcomeMetrics.panelInset)
                .padding(.vertical, 12)
            if !appModel.opening.isEmpty {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Checking \(appModel.opening.joined(separator: ", "))…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, WelcomeMetrics.panelInset)
                .padding(.bottom, 8)
            }
        }
        .onAppear {
            selection = selection ?? appModel.recents.first?.id
            listFocused = true
            appModel.refreshRecents()
        }
    }

    private var filtered: [RecentProject] {
        let query = filter.trimmed
        guard !query.isEmpty else { return appModel.recents }
        return appModel.recents.filter {
            $0.name.localizedCaseInsensitiveContains(query) || $0.path.localizedCaseInsensitiveContains(query)
                || ($0.head?.label.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    private var list: some View {
        List(selection: $selection) {
            ForEach(filtered) { project in
                RecentProjectRow(project: project, isOpen: appModel.sessions[project.id] != nil)
                    .tag(project.id)
                    .listRowSeparator(.hidden)
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        // The inset style draws the selection 10 pt in; 12 more puts its edges on the panel's 22 pt inset (the filter
        // field and the drop zone).
        .padding(.horizontal, WelcomeMetrics.panelInset - 10)
        .focused($listFocused)
        .contextMenu(forSelectionType: ProjectID.self) { ids in
            if let project = appModel.recents.first(where: { ids.contains($0.id) }) {
                contextMenu(for: project)
            }
        } primaryAction: { ids in
            open(ids, mode: .tab)
        }
        .onKeyPress(keys: [.return]) { press in
            guard let selection else { return .ignored }
            open([selection], mode: press.modifiers.contains(.option) ? .newWindow : .tab)
            return .handled
        }
    }

    @ViewBuilder
    private func contextMenu(for project: RecentProject) -> some View {
        Button("Open") { appModel.open(project) }
        Button("Open in New Window") { appModel.open(project, mode: .newWindow) }
        Divider()
        Button("Show in Finder") {
            NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: project.path)])
        }
        .disabled(project.isMissing)
        Button("Copy Path") { Pasteboard.copy(project.path) }
        Divider()
        if project.isMissing {
            Button("Locate…") { appModel.locate(project) }
        }
        Button("Remove from Recents") { appModel.removeRecent(project.id) }
    }

    private func open(_ ids: Set<ProjectID>, mode: OpenMode) {
        for project in appModel.recents where ids.contains(project.id) {
            if project.isMissing {
                appModel.locate(project)
            } else {
                appModel.open(project, mode: mode)
            }
        }
    }
}

private struct RecentProjectRow: View {
    let project: RecentProject
    let isOpen: Bool

    var body: some View {
        let missing = project.isMissing
        HStack(spacing: 12) {
            Text(project.initials)
                .font(.callout.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 36, height: 36)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.07)))
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(project.name).font(.headline)
                    if let head = project.head {
                        if head.isDetached {
                            Label(head.label, systemImage: "exclamationmark.triangle.fill")
                                .font(.subheadline.monospaced())
                                .foregroundStyle(.orange)
                        } else {
                            Text(head.label)
                                .font(.subheadline.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Text([FilePaths.abbreviatingHome(project.path), project.submodules?.label].compactMap { $0 }.joined(separator: " · "))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            if missing {
                Label("Folder not found", systemImage: "questionmark.folder")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                if let health = project.health {
                    HeadlineBadge(headline: health.headline, dimmed: !isOpen)
                        .help(isOpen ? "Live status" : "Last known status, as of \(health.asOf.formatted(date: .abbreviated, time: .shortened)). "
                            + "GitFuse doesn't read closed projects.")
                }
                Text(isOpen ? "Open now" : Format.lastOpened(project.lastOpened))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 64, alignment: .trailing)
            }
        }
        .padding(.vertical, 5)
        // The row's own inset is 6 pt; this puts the content 12 pt inside the selection, like the sidebar's cards.
        .padding(.horizontal, WelcomeMetrics.cardPadding - 6)
        .opacity(missing ? 0.6 : 1)
        .help(missing ? "\(project.path) no longer exists. Double-click to locate it." : project.path)
    }
}

// MARK: - Board 9d: first launch

private struct FirstLaunchView: View {
    var isDropTargeted: Bool
    @Environment(AppModel.self) private var appModel
    @AppStorage(PreferenceKey.didCompleteFirstLaunch) private var didCompleteFirstLaunch = false
    @AppStorage(PreferenceKey.appearance) private var appearance: AppearancePreference = .auto
    @AppStorage(PreferenceKey.showInMenuBar) private var showInMenuBar = true
    @AppStorage(PreferenceKey.autoFetchEnabled) private var autoFetchEnabled = true

    var body: some View {
        HStack(spacing: 0) {
            introduction
                .frame(width: 620)
                .background(Color(nsColor: .controlBackgroundColor))
            Divider()
            setup
                .frame(maxWidth: .infinity)
                .background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(width: 1120, height: 720)
        .onAppear { appModel.runSetupChecks(background: true) }
        .onChange(of: appearance) { appearance.apply() }
    }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 16) {
                AppGlyph(size: 64)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Welcome to GitFuse")
                        .font(.system(size: 26, weight: .bold))
                    Text("A Git client for one repo with many submodules. You see every git command before it runs.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.bottom, 14)

            FeatureCard(icon: "square.stack.3d.down.right", title: "One change, every repo",
                        text: "Write one “What did you change?” and GitFuse commits each submodule, then the parent that records them — deepest first.") {
                HStack(spacing: 6) {
                    ForEach(["icons", "design-system", "network", "core"], id: \.self) { name in
                        Chip(text: name)
                        Image(systemName: "arrow.right").font(.caption2).foregroundStyle(.secondary)
                    }
                    Chip(text: "android-app", tint: .accentColor)
                }
            }
            FeatureCard(icon: "terminal", title: "A plan before anything runs",
                        text: "Every action opens a plan card with the exact commands. Copy it as a script, or press Run. Everything that ran stays in the Command log.") {
                VStack(alignment: .leading, spacing: 4) {
                    Text("$ git -C libs/core commit -m \"Fix null session\"")
                    Text("$ git commit -m \"Login: token refresh + retry\"")
                }
                .font(.callout.monospaced())
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
            }
            FeatureCard(icon: "checkmark.shield", title: "Guard rails for the usual mistakes",
                        text: "Caught before they happen, with a fix offered right there.") {
                FlowLayout(spacing: 6, lineSpacing: 6) {
                    ForEach(["Detached HEAD", "Parent pushed too early", "Forgotten submodule", "Submodule moved back"], id: \.self) {
                        Chip(text: $0, tint: .orange)
                    }
                    Chip(text: "Undo snapshots", tint: .green)
                }
            }
            Spacer()
        }
        .padding(.horizontal, 40)
        .padding(.top, 64)
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Get set up").font(.title3.weight(.bold))
            Text("Checked on this Mac just now.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.top, 2)
            SetupChecksList()
                .padding(.top, 12)

            Text("Add your first project")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.top, 20)
            Button {
                appModel.presentOpenPanel()
            } label: {
                HStack {
                    Label("Open a repository…", systemImage: "folder")
                    Text("⌘O").opacity(0.7)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .padding(.top, 8)
            FolderDropZone(isTargeted: isDropTargeted, compact: true)
                .padding(.top, 8)
            Text("Submodules — nested ones too — are found from \(Text(".gitmodules").monospaced()). Nothing is changed in your repo.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.top, 8)
                .fixedSize(horizontal: false, vertical: true)

            Text("Preferences")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.top, 18)
            HStack {
                Text("Appearance")
                Spacer()
                Picker("Appearance", selection: $appearance) {
                    ForEach(AppearancePreference.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 180)
            }
            .padding(.top, 8)
            Toggle("Show GitFuse in the menu bar", isOn: $showInMenuBar)
                .toggleStyle(.checkbox)
                .padding(.top, 8)
                .help("A glyph in the menu bar with every open project's health and quick actions")
            Toggle("Fetch open projects every 15 minutes", isOn: $autoFetchEnabled)
                .toggleStyle(.checkbox)
                .padding(.top, 6)
                .help("Fetch only downloads; change the interval in Settings")
            Spacer()
            HStack {
                Text("Settings live on this Mac only.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Skip for now") { didCompleteFirstLaunch = true }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 28)
        .padding(.top, 40)
        .padding(.bottom, 22)
    }
}

private struct FeatureCard<Accessory: View>: View {
    var icon: String
    var title: String
    var text: String
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .foregroundStyle(.tint)
                .frame(width: 34, height: 34)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.accentColor.opacity(0.12)))
            VStack(alignment: .leading, spacing: 6) {
                Text(title).fontWeight(.semibold)
                Text(text)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                accessory.padding(.top, 2)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.045)))
    }
}
