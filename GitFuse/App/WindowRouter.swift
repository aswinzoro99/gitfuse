import AppKit
import GitFuseCore
import SwiftUI

/// Keeps project windows as native tabs. SwiftUI has no tab API, so this works on the NSWindows directly:
/// a new project window joins the current project window's tab group unless it was opened "in a new window".
@MainActor
final class WindowRouter {
    static let tabbingIdentifier = "com.aswinranjith.GitFuse.project"

    private var windows: [ProjectID: WeakWindow] = [:]
    private var requestedModes: [ProjectID: OpenMode] = [:]
    private var closeObservers: [ProjectID: NSObjectProtocol] = [:]

    private struct WeakWindow {
        weak var window: NSWindow?
    }

    func requestMode(_ mode: OpenMode, for project: ProjectID) {
        requestedModes[project] = mode
    }

    /// Called once a project window exists. Places it as a tab (or alone) and watches for it closing.
    func attach(_ window: NSWindow, project: ProjectID, onClose: @escaping @MainActor () -> Void) {
        if windows[project]?.window === window { return }
        window.tabbingIdentifier = Self.tabbingIdentifier
        window.tabbingMode = .automatic
        let host = hostWindow(excluding: window)
        windows[project] = WeakWindow(window: window)

        let mode = requestedModes.removeValue(forKey: project) ?? .tab
        switch mode {
        case .tab:
            if let host, host.tabGroup !== window.tabGroup || window.tabGroup == nil {
                host.addTabbedWindow(window, ordered: .above)
            }
            window.makeKeyAndOrderFront(nil)
        case .newWindow:
            if (window.tabbedWindows?.count ?? 0) > 1 { window.moveTabToNewWindow(nil) }
            window.makeKeyAndOrderFront(nil)
        }

        closeObservers[project] = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { _ in
            MainActor.assumeIsolated { onClose() }
        }
    }

    func forget(_ project: ProjectID) {
        windows[project] = nil
        if let observer = closeObservers.removeValue(forKey: project) {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    @discardableResult
    func focus(_ project: ProjectID) -> Bool {
        guard let window = windows[project]?.window else { return false }
        window.tabGroup?.selectedWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        return true
    }

    func moveToOwnWindow(_ project: ProjectID) {
        guard let window = windows[project]?.window, (window.tabbedWindows?.count ?? 0) > 1 else { return }
        window.moveTabToNewWindow(nil)
    }

    func window(for project: ProjectID) -> NSWindow? {
        windows[project]?.window
    }

    /// Projects in tab order: the key window's tab group first, then other project windows front to back.
    func orderedProjects() -> [ProjectID] {
        let byWindow = Dictionary(windows.compactMap { id, weak in weak.window.map { (ObjectIdentifier($0), id) } },
                                  uniquingKeysWith: { first, _ in first })
        var result: [ProjectID] = []
        func add(_ window: NSWindow) {
            for tab in window.tabbedWindows ?? [window] {
                if let id = byWindow[ObjectIdentifier(tab)], !result.contains(id) { result.append(id) }
            }
        }
        if let key = NSApp.keyWindow, byWindow[ObjectIdentifier(key)] != nil { add(key) }
        for window in NSApp.orderedWindows where byWindow[ObjectIdentifier(window)] != nil {
            add(window)
        }
        for id in windows.keys where !result.contains(id) { result.append(id) }
        return result
    }

    /// The project window a new tab should join: the key window if it is a project window, else the frontmost one.
    private func hostWindow(excluding new: NSWindow) -> NSWindow? {
        let projectWindows = Set(windows.values.compactMap { $0.window.map(ObjectIdentifier.init) })
        if let key = NSApp.keyWindow, key !== new, projectWindows.contains(ObjectIdentifier(key)) { return key }
        return NSApp.orderedWindows.first { $0 !== new && projectWindows.contains(ObjectIdentifier($0)) && $0.isVisible }
    }
}

/// Reports the NSWindow hosting a SwiftUI view.
struct WindowAccessor: NSViewRepresentable {
    var onWindow: @MainActor (NSWindow) -> Void

    func makeNSView(context: Context) -> WindowReportingView {
        let view = WindowReportingView()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ view: WindowReportingView, context: Context) {
        view.onWindow = onWindow
    }

    final class WindowReportingView: NSView {
        var onWindow: (@MainActor (NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            // Let SwiftUI finish setting the window up before changing its tab group.
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.onWindow?(window) }
            }
        }
    }
}
