import AppKit
import GitFuseCore
@preconcurrency import SwiftTerm

/// The owner's own shell in the terminal panel (like VS Code's): a real terminal (SwiftTerm), started as a login shell
/// in a repository's folder. What runs here is the owner's, so it doesn't go through plans or the Command log;
/// GitFuse notices the results through its file watcher, as with any other terminal.
@MainActor @Observable
final class TerminalTab: Identifiable {
    let id = UUID()
    /// Where the shell started.
    let directory: URL
    /// The repository's short name ("fia", "app").
    let name: String
    /// Set by the shell or a program in it (escape sequence), e.g. "vim".
    var title: String?
    private(set) var hasExited = false
    private(set) var exitCode: Int32?
    /// Ask the panel to focus this tab's terminal the next time it shows it.
    var wantsFocus = true

    @ObservationIgnored let view: GitFuseTerminalView
    @ObservationIgnored private var events: TerminalEvents?

    init(directory: URL, name: String, environment: [String: String]) {
        self.directory = directory
        self.name = name
        view = GitFuseTerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 240))
        let events = TerminalEvents(tab: self)
        self.events = events
        view.processDelegate = events
        start(environment: environment)
    }

    private func start(environment: [String: String]) {
        let launch = TerminalLaunch.make(loginEnvironment: environment, directory: directory)
        hasExited = false
        exitCode = nil
        view.startProcess(executable: launch.shell, args: [], environment: launch.environment, execName: launch.execName,
                          currentDirectory: launch.directory)
    }

    /// Starts a fresh shell in the same folder after the previous one exited.
    func restart(environment: [String: String]) {
        guard hasExited else { return }
        view.getTerminal().resetToInitialState()
        wantsFocus = true
        start(environment: environment)
    }

    /// Types text at the prompt without pressing Return, so the owner reads it first.
    func type(_ text: String) {
        view.send(txt: text)
        wantsFocus = true
    }

    func terminate() {
        if !hasExited { view.terminate() }
    }

    fileprivate func exited(code: Int32?) {
        hasExited = true
        exitCode = code
    }
}

/// SwiftTerm's delegate calls arrive on the main queue (LocalProcess's default); `@preconcurrency` checks that at run
/// time instead of requiring SwiftTerm (Swift 5 mode) to declare it.
@MainActor
private final class TerminalEvents: NSObject, @preconcurrency LocalProcessTerminalViewDelegate {
    weak var tab: TerminalTab?

    init(tab: TerminalTab) {
        self.tab = tab
    }

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        tab?.title = title.isEmpty ? nil : title
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        tab?.exited(code: exitCode)
    }
}

/// The terminal view with GitFuse's look: SF Mono, the system text colours, and following light/dark mode.
final class GitFuseTerminalView: LocalProcessTerminalView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        applyTheme()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        applyTheme()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyTheme()
    }

    private func applyTheme() {
        font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        // Dynamic colours have to be resolved for this view's appearance; SwiftTerm stores plain RGB.
        effectiveAppearance.performAsCurrentDrawingAppearance {
            nativeForegroundColor = NSColor.textColor.usingColorSpace(.deviceRGB) ?? .textColor
            nativeBackgroundColor = NSColor.textBackgroundColor.usingColorSpace(.deviceRGB) ?? .textBackgroundColor
            caretColor = NSColor.controlAccentColor.usingColorSpace(.deviceRGB) ?? .controlAccentColor
        }
    }
}

/// A project's terminals: tabs, the selected one, and starting / closing shells.
@MainActor @Observable
final class TerminalStore {
    private(set) var tabs: [TerminalTab] = []
    var selectedID: TerminalTab.ID?

    var selected: TerminalTab? {
        tabs.first { $0.id == selectedID } ?? tabs.last
    }

    @discardableResult
    func newTab(in directory: URL, name: String, environment: [String: String]) -> TerminalTab {
        let tab = TerminalTab(directory: directory, name: name, environment: environment)
        tabs.append(tab)
        selectedID = tab.id
        return tab
    }

    func close(_ tab: TerminalTab) {
        tab.terminate()
        tabs.removeAll { $0.id == tab.id }
        if selectedID == tab.id { selectedID = tabs.last?.id }
    }

    func closeAll() {
        tabs.forEach { $0.terminate() }
        tabs = []
        selectedID = nil
    }

    /// Runs `command` in a new terminal in `directory` (types it and presses Return). Always a new tab, so it can't
    /// land in a program or a half-typed line in an existing one.
    func run(_ command: String, in directory: URL, name: String, environment: [String: String]) {
        let tab = newTab(in: directory, name: name, environment: environment)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(600))
            tab.type(command + "\n")
        }
    }

    /// Types `text` into a terminal that started in `directory` (a new one if none did), without pressing Return.
    func type(_ text: String, in directory: URL, name: String, environment: [String: String]) {
        let target = FilePaths.canonical(directory).path
        let tab: TerminalTab
        if let selected, !selected.hasExited, FilePaths.canonical(selected.directory).path == target {
            tab = selected
            tab.type(text)
        } else if let existing = tabs.last(where: { !$0.hasExited && FilePaths.canonical($0.directory).path == target }) {
            tab = existing
            tab.type(text)
        } else {
            tab = newTab(in: directory, name: name, environment: environment)
            // Give a new shell a moment to show its prompt (some prompts redraw over early typing).
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(600))
                tab.type(text)
            }
        }
        selectedID = tab.id
    }
}
