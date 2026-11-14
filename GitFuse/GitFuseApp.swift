import AppKit
import GitFuseCore
import SwiftUI

@main
struct GitFuseApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private let model = AppModel.shared
    @AppStorage(PreferenceKey.showInMenuBar) private var showsMenuBarExtra = true

    var body: some Scene {
        Window("Welcome to GitFuse", id: WindowID.welcome) {
            WelcomeWindow()
                .environment(model)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .windowBackgroundDragBehavior(.enabled)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.presented)
        .commandsRemoved()

        WindowGroup("Project", for: ProjectRef.self) { $ref in
            ProjectWindowRoot(ref: ref)
                .environment(model)
        }
        .defaultSize(width: 1320, height: 820)
        .commands { AppCommands(model: model) }

        Settings {
            SettingsView()
                .environment(model)
        }

        MenuBarExtra(isInserted: $showsMenuBarExtra) {
            MenuBarPopover()
                .environment(model)
        } label: {
            MenuBarLabel(model: model)
        }
        .menuBarExtraStyle(.window)

        Window("App Command Log", id: WindowID.appLog) {
            AppLogWindow()
                .environment(model)
        }
        .defaultSize(width: 920, height: 540)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.suppressed)
        .commandsRemoved()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // NSApp exists from here on (not yet when the App struct is initialized).
        AppearancePreference.current.apply()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        DebugHarness.startIfRequested()
        if ProcessInfo.processInfo.environment["GITFUSE_DEBUG_SETTINGS"] != nil {
            // Opens Settings (view only; nothing is changed).
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                // The App menu's "Settings…" item, as the owner would choose it.
                if let menu = NSApp.mainMenu?.items.first?.submenu,
                   let index = menu.items.firstIndex(where: { $0.title.hasPrefix("Settings") }) {
                    menu.performActionForItem(at: index)
                }
            }
        }
        if ProcessInfo.processInfo.environment["GITFUSE_DEBUG_MENU_BAR"] != nil {
            // The menu bar popover can't be clicked open in a test copy: host it in a plain window for snapshots.
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(4))
                let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 384, height: 520), styleMask: [.titled],
                                      backing: .buffered, defer: false)
                window.title = "Menu bar popover"
                window.contentView = NSHostingView(rootView: VStack(spacing: 8) {
                    HStack(spacing: 16) {
                        ForEach([MenuBarState.synced, .pending, .attention], id: \.self) { state in Image(nsImage: state.image) }
                    }
                    MenuBarPopover().environment(AppModel.shared)
                })
                window.makeKeyAndOrderFront(nil)
            }
        }
        #endif
    }

    /// Folders handed to GitFuse from outside (`open -a GitFuse <folder>`, e.g. from its own Terminal) open as
    /// projects, the same way as the Open panel.
    func application(_ application: NSApplication, open urls: [URL]) {
        let folders = urls.filter { url in
            var isDirectory: ObjCBool = false
            return url.isFileURL && FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
        }
        guard !folders.isEmpty else { return }
        Task { @MainActor in await AppModel.shared.open(folders) }
    }

    /// Clicking the Dock icon with no windows open shows the welcome window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { AppModel.shared.showWelcome() }
        return false
    }
}

/// The app's own command log: commands that belong to no project (finding git, setup checks, folders that
/// couldn't be opened, refreshing recent projects).
private struct AppLogWindow: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        CommandLogPanel(model: appModel.appLogModel)
            .frame(minWidth: 700, minHeight: 360)
            .capturesWindowActions()
            .onAppear { appModel.appLogModel.filter.showBackground = true }
    }
}

private struct AppCommands: Commands {
    let model: AppModel
    @FocusedValue(\.projectSession) private var session
    @FocusedBinding(\.commandLogVisible) private var commandLogVisible
    @FocusedBinding(\.mainMode) private var mainMode

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Open…") { model.presentOpenPanel() }
                .keyboardShortcut("o")
            Menu("Open Recent") {
                ForEach(model.recents) { project in
                    Button(project.name) { model.open(project) }
                        .disabled(project.isMissing)
                }
                Divider()
                Button("Clear Menu") { model.clearRecents() }
                    .disabled(model.recents.isEmpty)
            }
        }

        CommandMenu("Sequences") {
            Button("Run Sequence or Action…") { session?.showsQuickRun = true }
                .keyboardShortcut("k")
                .disabled(session?.assessment == nil)
            Button("Edit Sequences") { mainMode = .sequences }
                .disabled(mainMode == nil)
            Divider()
            ForEach(session?.sequences ?? []) { sequence in
                if let number = sequence.shortcut {
                    Button(sequence.name) { session?.startSequence(sequence) }
                        .keyboardShortcut(KeyEquivalent(Character(String(number))), modifiers: [.control, .option])
                } else {
                    Button(sequence.name) { session?.startSequence(sequence) }
                }
            }
        }

        // View: what the window shows.
        CommandGroup(before: .toolbar) {
            Button("Changes") { mainMode = .changes }
                .keyboardShortcut("1", modifiers: [.command, .control])
                .disabled(mainMode == nil)
            Button("History") { mainMode = .history }
                .keyboardShortcut("2", modifiers: [.command, .control])
                .disabled(mainMode == nil)
            Button("Stashes and Shelves") { mainMode = .stashes }
                .keyboardShortcut("5", modifiers: [.command, .control])
                .disabled(mainMode == nil)
            Button("Sequences") { mainMode = .sequences }
                .keyboardShortcut("4", modifiers: [.command, .control])
                .disabled(mainMode == nil)
            Button("Pull Requests") { mainMode = .pullRequests }
                .keyboardShortcut("6", modifiers: [.command, .control])
                .disabled(mainMode == nil)
            Divider()
            let logShown = commandLogVisible == true && session?.drawerTab == .commandLog
            Button(logShown ? "Hide Command Log" : "Show Command Log") {
                if logShown {
                    commandLogVisible = false
                } else {
                    session?.drawerTab = .commandLog
                    commandLogVisible = true
                }
            }
            .keyboardShortcut("y", modifiers: [.command, .shift])
            .disabled(commandLogVisible == nil)
            let terminalShown = commandLogVisible == true && session?.drawerTab == .terminal
            Button(terminalShown ? "Hide Terminal" : "Show Terminal") {
                if terminalShown {
                    commandLogVisible = false
                } else {
                    session?.drawerTab = .terminal
                    session?.ensureTerminal()
                    commandLogVisible = true
                }
            }
            .keyboardShortcut("`", modifiers: .control)
            .disabled(commandLogVisible == nil || session?.assessment == nil)
            Button("New Terminal") {
                session?.newTerminal()
                commandLogVisible = true
            }
            .keyboardShortcut("`", modifiers: [.control, .shift])
            .disabled(commandLogVisible == nil || session?.assessment == nil)
            Divider()
        }

        // Repository: everyday git, in the order of a working day (get, commit, share), then submodules.
        CommandMenu("Repository") {
            Button("Fetch All") { if let session { Task { await session.fetchAll() } } }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(session?.assessment == nil)
            Button(session?.actionScope == nil ? "Pull All…" : "Pull \(session?.actionScopeName ?? "")…") { session?.beginSync(.pull) }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(session?.assessment == nil)
            Button(session?.actionScope == nil ? "Push…" : "Push \(session?.actionScopeName ?? "")…") { session?.beginSync(.push) }
                .keyboardShortcut("u", modifiers: [.command, .shift])
                .disabled(session?.assessment == nil)
            Button("What's New on the Remote…") { session?.showsWhatsNew = true }
                .disabled(session?.assessment == nil)
            Divider()
            Button(session?.isPrefilling == true ? "Stop Prefill" : "Prefill Commit Message") { session?.prefillCommitMessage() }
                .disabled(mainMode != .changes || !(session?.canPrefillCommitMessage ?? false))
            Button("Stash…") { session?.showsStash = true }
                .keyboardShortcut("s", modifiers: [.command, .option])
                .disabled(session?.assessment == nil)
            Button("Shelve Changes…") { if let session { session.requestShelve(session.visibleChangeRows) } }
                .keyboardShortcut("s", modifiers: [.command, .option, .shift])
                .disabled(!(session?.hasFileChanges ?? false))
            // Whatever the Changes list shows (filter and sidebar selection applied); always confirmed on a sheet.
            Button("Discard All Changes…") { session?.requestDiscardAll() }
                .keyboardShortcut(.delete, modifiers: [.command, .option])
                .disabled(mainMode != .changes || !(session?.hasFileChanges ?? false))
            Button(session?.undoOffer.map { "Undo “\($0.point.title)”…" } ?? "Undo Last Action…") { session?.beginUndo() }
                .keyboardShortcut("z", modifiers: [.command, .option])
                .disabled(session?.undoOffer == nil)
            Divider()
            // Submodules: what the selected submodule (or every submodule) should be at.
            Button(session?.submoduleScopeName.map { "Update \($0)…" } ?? "Update Submodules…") { session?.beginSync(.sync) }
                .keyboardShortcut("j", modifiers: [.command, .control])
                .disabled(session?.assessment == nil || !(session?.hasSubmodules ?? false))
            Button(session?.submoduleScopeName.map { "Update \($0) to Latest…" } ?? "Update Submodules to Latest Remote…") { session?.beginSync(.update) }
                .keyboardShortcut("u", modifiers: [.command, .control])
                .disabled(session?.assessment == nil || !(session?.hasSubmodules ?? false))
            Button("Initialize Submodules…") { session?.beginSync(.setUp, scope: .some(nil)) }
                .disabled(session?.assessment == nil || (session?.graph?.summary.uninitialized.isEmpty ?? true))
            Divider()
            Button("Refresh Status") { session?.refreshAll() }
                .keyboardShortcut("r")
                .disabled(session?.assessment == nil)
            Button("Open in \(ExternalTerminal.preferred.name)") { session?.openInExternalTerminal() }
                .keyboardShortcut("t", modifiers: [.command, .option])
                .disabled(session?.assessment == nil)
            Button("Show in Finder") {
                if let session { NSWorkspace.shared.activateFileViewerSelecting([session.root]) }
            }
            .disabled(session == nil)
            Button("Copy Path") {
                if let session { Pasteboard.copy(session.root.path) }
            }
            .disabled(session == nil)
            Divider()
            Button("Project Settings…") { session?.showsProjectSettings = true }
                .keyboardShortcut(";")
                .disabled(session?.assessment == nil)
        }

        CommandMenu("Branch") {
            Button("Branches and Tags…") { session?.showsBranchPopover = true }
                .keyboardShortcut("b", modifiers: [.command, .option])
                .disabled(session?.assessment == nil || session?.head == nil)
            Button("New Branch…") { if let session { session.show(.newBranch(repository: session.actionScope ?? "", startPoint: nil)) } }
                .keyboardShortcut("b", modifiers: [.command, .shift])
                .disabled(session?.assessment == nil)
            Button("Checkout Tag or Revision…") {
                if let session { session.show(.checkoutRevision(repository: session.actionScope ?? "", revision: "")) }
            }
            .disabled(session?.assessment == nil)
            Divider()
            Button("Branch Board (Drag & Drop)") { mainMode = .branches }
                .keyboardShortcut("3", modifiers: [.command, .control])
                .disabled(mainMode == nil)
        }

        CommandGroup(before: .windowList) {
            Button("Welcome to GitFuse") { model.showWelcome() }
                .keyboardShortcut("1", modifiers: [.command, .shift])
            Button("App Command Log") { model.showAppLog() }
            Divider()
            // Open projects, ⌘1–⌘9 (the same order as the toolbar's project switcher).
            ForEach(Array(model.orderedSessions.prefix(9).enumerated()), id: \.element.id) { index, project in
                Button(project.name) { model.router.focus(project.id) }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
            }
            Divider()
        }
    }
}
