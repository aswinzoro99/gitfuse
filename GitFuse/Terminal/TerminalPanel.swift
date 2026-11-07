import AppKit
import GitFuseCore
import SwiftUI

/// What the bottom panel shows.
enum DrawerTab: String, CaseIterable, Identifiable {
    case commandLog
    case terminal

    var id: Self { self }

    var title: String {
        switch self {
        case .commandLog: "Command log"
        case .terminal: "Terminal"
        }
    }

    var symbol: String {
        switch self {
        case .commandLog: "list.bullet.rectangle"
        case .terminal: "terminal"
        }
    }
}

/// "Command log | Terminal" at the left of the bottom panel's header.
struct DrawerTabPicker: View {
    @Binding var selection: DrawerTab

    var body: some View {
        Picker("Panel", selection: $selection) {
            ForEach(DrawerTab.allCases) { tab in
                Label(tab.title, systemImage: tab.symbol).tag(tab)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .help("Command log: every command GitFuse ran (⇧⌘Y) · Terminal: your own shell (⌃`)")
    }
}

/// The bottom panel's Terminal tab: shells in tabs, each started in a repository's folder.
struct TerminalPanel: View {
    @Bindable var session: ProjectSession
    @Binding var drawerTab: DrawerTab
    var collapse: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let tab = session.terminals.selected {
                ZStack(alignment: .bottom) {
                    TerminalViewHost(tab: tab)
                        .id(tab.id)
                    if tab.hasExited { exitedBar(tab) }
                }
            } else {
                emptyState
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .onAppear { session.ensureTerminal() }
    }

    private var header: some View {
        HStack(spacing: 8) {
            DrawerTabPicker(selection: $drawerTab)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(session.terminals.tabs) { tab in
                        tabButton(tab)
                    }
                }
            }
            Button {
                session.newTerminal()
            } label: {
                Image(systemName: "plus")
            }
            .buttonStyle(.borderless)
            .help("New terminal in \(session.actionScopeFolderName) (⌃⇧`)")
            .accessibilityLabel("New terminal")
            Spacer(minLength: 4)
            Button {
                session.openInExternalTerminal()
            } label: {
                Label("Open in \(ExternalTerminal.preferred.name)", systemImage: "arrow.up.forward.app")
            }
            .help("Open \(session.actionScopeFolderName) in \(ExternalTerminal.preferred.name) (⌥⌘T)")
            Button(action: collapse) {
                Image(systemName: "chevron.down")
            }
            .buttonStyle(.borderless)
            .help("Hide the panel (⌃`)")
            .accessibilityLabel("Hide terminal")
        }
        .controlSize(.small)
        .padding(.horizontal, 14)
        .frame(height: 40)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private func tabButton(_ tab: TerminalTab) -> some View {
        let isSelected = tab.id == session.terminals.selected?.id
        return HStack(spacing: 4) {
            Image(systemName: tab.hasExited ? "stop.circle" : "terminal")
                .foregroundStyle(.secondary)
            Text(tab.name)
                .lineLimit(1)
            Button {
                session.terminals.close(tab)
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
            }
            .buttonStyle(.borderless)
            .help("Close this terminal (ends its shell)")
            .accessibilityLabel("Close \(tab.name) terminal")
        }
        .font(.callout)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 6).fill(isSelected ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.05)))
        .contentShape(Rectangle())
        .onTapGesture {
            session.terminals.selectedID = tab.id
            tab.wantsFocus = true
        }
        .help(tab.title.map { "\($0) · \(tab.directory.path)" } ?? tab.directory.path)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private func exitedBar(_ tab: TerminalTab) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "stop.circle").foregroundStyle(.secondary)
            Text(tab.exitCode.map { "The shell exited (code \($0))." } ?? "The shell exited.")
                .font(.callout)
            Spacer()
            Button("Close") { session.terminals.close(tab) }
            Button("Restart") { tab.restart(environment: session.terminalEnvironment) }
                .buttonStyle(.borderedProminent)
        }
        .controlSize(.small)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "terminal").font(.largeTitle).foregroundStyle(.secondary)
            Text("No terminal open").font(.headline)
            Button("New Terminal in \(session.actionScopeFolderName)") { session.newTerminal() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Hosts a tab's terminal view. The view lives in the tab (its shell keeps running while the panel shows the Command
/// log, another tab, or is collapsed); this only attaches it to whichever container SwiftUI currently shows.
private struct TerminalViewHost: NSViewRepresentable {
    let tab: TerminalTab

    func makeNSView(context: Context) -> TerminalContainerView {
        #if DEBUG
        TerminalDebug.containersMade += 1
        #endif
        let container = TerminalContainerView()
        container.show(tab.view)
        return container
    }

    func updateNSView(_ container: TerminalContainerView, context: Context) {
        if tab.view.superview !== container { container.show(tab.view) }
        if tab.wantsFocus {
            DispatchQueue.main.async {
                guard let window = container.window else { return }
                window.makeFirstResponder(tab.view)
                tab.wantsFocus = false
            }
        }
    }
}

/// Places the terminal inside itself with a small margin (like VS Code's) whenever its size changes. Done here
/// rather than with an autoresizing mask: the container starts out 0×0, and insetting an empty frame gives a null
/// rectangle that put the terminal far off screen.
final class TerminalContainerView: NSView {
    private static let margin = NSSize(width: 8, height: 4)

    func show(_ terminal: NSView) {
        terminal.removeFromSuperview()
        terminal.autoresizingMask = []
        addSubview(terminal)
        place()
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        place()
    }

    override func layout() {
        super.layout()
        place()
    }

    private func place() {
        guard let terminal = subviews.first else { return }
        let margin = Self.margin
        let fits = bounds.width > margin.width * 2 + 1 && bounds.height > margin.height * 2 + 1
        let frame = fits ? bounds.insetBy(dx: margin.width, dy: margin.height) : bounds
        if terminal.frame != frame { terminal.frame = frame }
    }
}

/// The app "Open in Terminal" uses: the one picked in Settings, else Terminal.
struct ExternalTerminal: Identifiable, Hashable {
    let bundleIdentifier: String
    let name: String
    var id: String { bundleIdentifier }

    static let known: [ExternalTerminal] = [
        ExternalTerminal(bundleIdentifier: "com.apple.Terminal", name: "Terminal"),
        ExternalTerminal(bundleIdentifier: "com.googlecode.iterm2", name: "iTerm"),
        ExternalTerminal(bundleIdentifier: "com.mitchellh.ghostty", name: "Ghostty"),
        ExternalTerminal(bundleIdentifier: "dev.warp.Warp-Stable", name: "Warp"),
        ExternalTerminal(bundleIdentifier: "com.github.wez.wezterm", name: "WezTerm"),
        ExternalTerminal(bundleIdentifier: "net.kovidgoyal.kitty", name: "kitty"),
        ExternalTerminal(bundleIdentifier: "org.alacritty", name: "Alacritty"),
    ]

    /// The known terminals installed on this Mac.
    static var installed: [ExternalTerminal] {
        known.filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.bundleIdentifier) != nil }
    }

    static var preferred: ExternalTerminal {
        let chosen = UserDefaults.standard.string(forKey: PreferenceKey.externalTerminal)
        return installed.first { $0.bundleIdentifier == chosen } ?? known[0]
    }

    /// Opens a new window of this terminal in `folder`.
    func open(_ folder: URL) {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else { return }
        NSWorkspace.shared.open([folder], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }
}

extension ProjectSession {
    /// The environment GitFuse resolved from the login shell (PATH with Homebrew, FVM…), for new shells.
    var terminalEnvironment: [String: String] {
        appModelRunner?.installation.environment ?? ProcessInfo.processInfo.environment
    }

    /// The selected repository's folder (sidebar), or the project folder for All repos.
    var actionScopeFolder: URL {
        guard let scope = actionScope, let graph else { return root }
        return graph.url(for: scope)
    }

    var actionScopeFolderName: String {
        actionScope.map { $0.isEmpty ? name : ($0 as NSString).lastPathComponent } ?? name
    }

    /// A new shell in the selected repository's folder.
    func newTerminal() {
        terminals.newTab(in: actionScopeFolder, name: actionScopeFolderName, environment: terminalEnvironment)
        drawerTab = .terminal
    }

    /// Opens a first shell when the Terminal tab is shown and none is open.
    func ensureTerminal() {
        if terminals.tabs.isEmpty { newTerminal() }
    }

    /// Types a command into a terminal in `folder` (relative to the project, or absolute), without running it.
    func typeIntoTerminal(_ command: String, folder: String) {
        let url = folder.hasPrefix("/") ? URL(filePath: folder, directoryHint: .isDirectory)
            : folder.isEmpty ? root : root.appending(path: folder, directoryHint: .isDirectory)
        let canonical = FilePaths.canonical(url).path
        let name = canonical == FilePaths.canonical(root).path ? self.name : url.lastPathComponent
        terminals.type(command, in: url, name: name, environment: terminalEnvironment)
        drawerTab = .terminal
    }

    func openInExternalTerminal() {
        ExternalTerminal.preferred.open(actionScopeFolder)
    }
}

/// Lets plan cards and the Command log type a command into the project's terminal (nil where there's none, e.g. the
/// app log window). The second value is the folder it runs from: relative to the project, or absolute.
struct TypeIntoTerminalKey: EnvironmentKey {
    static let defaultValue: (@MainActor (String, String) -> Void)? = nil
}

extension EnvironmentValues {
    var typeIntoTerminal: (@MainActor (String, String) -> Void)? {
        get { self[TypeIntoTerminalKey.self] }
        set { self[TypeIntoTerminalKey.self] = newValue }
    }
}

#if DEBUG
@MainActor
enum TerminalDebug {
    static var containersMade = 0
}
#endif
