#if DEBUG
import AppKit
import GitFuseCore
import SwiftUI

/// Development aid (Debug builds only), driven by environment variables:
///
/// - `GITFUSE_SNAPSHOT_DIR=<dir>`: every 1.5 s, writes a PNG of each visible window, rendered by the app itself
///   (no screen-recording permission needed).
/// - `GITFUSE_DEBUG_OPEN=<path>[:<path>…]`: opens these folders after launch, as tabs. Prefix a path with `+` to open
///   it in a new window instead.
/// - `GITFUSE_DEBUG_SELECT=<project>:<repo path>`: selects that repository in the project's sidebar once.
/// - `GITFUSE_DEBUG_HIDE_LOG=1`: project windows start with the Command log collapsed.
/// - `GITFUSE_DEBUG_COMMIT=<project>:<message>`: types the message and opens the commit plan; with
///   `GITFUSE_DEBUG_COMMIT_RUN=<branch>` it also fixes detached HEADs with that branch name and runs the plan.
/// - `GITFUSE_DEBUG_SYNC=<project>:pull|push[:run]`: opens Pull all / Push…, and with `:run` runs it.
/// - `GITFUSE_DEBUG_SELECT_CHANGE=<project>:<repo path>:<file path>` (or `pointer/<path in parent>`): selects that row
///   in the changes list. With `GITFUSE_DEBUG_STAGE_SELECTED=1` it is then staged through the same code as its checkbox.
/// - `GITFUSE_DEBUG_DUMP_VIEWS=1`: logs each window's view hierarchy once.
///
/// Snapshots: `<window>.png` (cacheDisplay), `<window>-layers.png` (layer tree) and `<window>-sidebar.png` (the sidebar's
/// hosting views composited; glass panels themselves don't render).
///
/// Launch with `CFFIXED_USER_HOME=<dir>` as well to keep preferences and Application Support away from the real ones.
@MainActor
enum DebugHarness {
    static func startIfRequested() {
        let environment = ProcessInfo.processInfo.environment
        if let directory = environment["GITFUSE_SNAPSHOT_DIR"] {
            log("writing window snapshots to \(directory)")
            Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { _ in
                MainActor.assumeIsolated { snapshotWindows(to: URL(filePath: directory)) }
            }
        }
        if let paths = environment["GITFUSE_DEBUG_OPEN"] {
            Task {
                try? await Task.sleep(for: .seconds(2))
                for path in paths.split(separator: ":").map(String.init) {
                    let newWindow = path.hasPrefix("+")
                    let url = URL(filePath: newWindow ? String(path.dropFirst()) : path, directoryHint: .isDirectory)
                    await AppModel.shared.open(url, mode: newWindow ? .newWindow : .tab)
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        }
    }

    /// Draws every hosting view inside `root` (the root itself first) at its position, on the window background
    /// color of `root`'s appearance.
    private static func composite(_ root: NSView, classes: [String] = ["HostingView"]) -> Data? {
        let scale = root.window?.backingScaleFactor ?? 2
        let size = root.bounds.size
        guard size.width > 0, size.height > 0,
              let canvas = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: canvas)
        else { return nil }
        canvas.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let isDark = root.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        (isDark ? NSColor(white: 0.17, alpha: 1) : NSColor(white: 0.95, alpha: 1)).setFill()
        NSRect(origin: .zero, size: size).fill()
        var views: [NSView] = [root]
        func collect(_ view: NSView) {
            for subview in view.subviews where !subview.isHidden {
                let name = String(describing: type(of: subview))
                if classes.contains(where: name.contains) { views.append(subview) }
                collect(subview)
            }
        }
        collect(root)
        for view in views {
            guard !view.bounds.isEmpty, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            root.effectiveAppearance.performAsCurrentDrawingAppearance {
                view.cacheDisplay(in: view.bounds, to: bitmap)
            }
            var rect = view.convert(view.bounds, to: root)
            if root.isFlipped { rect.origin.y = size.height - rect.maxY }
            bitmap.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
        }
        NSGraphicsContext.restoreGraphicsState()
        return canvas.representation(using: .png, properties: [:])
    }

    private static func firstSubview(of view: NSView, where matches: (NSView) -> Bool) -> NSView? {
        for subview in view.subviews {
            if matches(subview) { return subview }
            if let found = firstSubview(of: subview, where: matches) { return found }
        }
        return nil
    }

    private static var dumped = Set<String>()

    /// GITFUSE_DEBUG_DUMP_VIEWS=1: logs each window's view hierarchy once (class, frame, layer kind).
    private static func dumpHierarchy(_ view: NSView, window: String) {
        guard ProcessInfo.processInfo.environment["GITFUSE_DEBUG_DUMP_VIEWS"] != nil, dumped.insert(window).inserted else { return }
        func visit(_ view: NSView, depth: Int) {
            guard depth < 40 else { return }
            let layerKind = view.layer.map { String(describing: type(of: $0)) } ?? "-"
            log(String(repeating: "  ", count: depth) + "\(type(of: view)) \(view.frame) layer=\(layerKind) hidden=\(view.isHidden)")
            view.subviews.forEach { visit($0, depth: depth + 1) }
        }
        visit(view, depth: 0)
    }

    private static func renderLayers(of view: NSView) -> Data? {
        guard let layer = view.layer else { return nil }
        let scale = view.window?.backingScaleFactor ?? 2
        let width = Int(view.bounds.width * scale)
        let height = Int(view.bounds.height * scale)
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)
        else { return nil }
        context.setFillColor(NSColor.windowBackgroundColor.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        layer.render(in: context)
        guard let image = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    static func log(_ message: String) {
        FileHandle.standardError.write(Data("DebugHarness: \(message)\n".utf8))
    }

    private static func snapshotWindows(to directory: URL) {
        log("windows: " + NSApp.windows.map { "'\($0.title)' visible=\($0.isVisible)" }.joined(separator: ", "))
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (index, window) in NSApp.windows.enumerated() {
            guard window.isVisible else { continue }
            guard let view = window.contentView?.superview ?? window.contentView,
                  !view.bounds.isEmpty,
                  let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
            else { continue }
            // Draw with the window's appearance, so dynamic system colors (textBackgroundColor…) resolve like on screen.
            window.effectiveAppearance.performAsCurrentDrawingAppearance {
                view.cacheDisplay(in: view.bounds, to: bitmap)
            }
            let name = window.title.isEmpty ? "window-\(index)" : window.title
            let safeName = name.replacing(/[^A-Za-z0-9 _-]/, with: "_")
            let tabbed = (window.tabbedWindows?.count ?? 0) > 1 ? "-tab" : ""
            try? bitmap.representation(using: .png, properties: [:])?
                .write(to: directory.appending(path: "\(safeName)\(tabbed).png"))
            // Split views (NavigationSplitView) are layer-backed and don't draw through cacheDisplay; render their
            // layer tree as well.
            // Glass panels (the sidebar) and table cells don't draw through cacheDisplay of the window; capture the
            // sidebar's hosting views one by one and composite them.
            if let sidebar = firstSubview(of: view, where: { String(describing: type(of: $0)).contains("SidebarStyleContext") }),
               let data = composite(sidebar) {
                try? data.write(to: directory.appending(path: "\(safeName)\(tabbed)-sidebar.png"))
            }
            // macOS 27 doesn't draw SwiftUI scroll-view contents through the window's cacheDisplay; composite the
            // hosting and document views one by one instead.
            if let data = composite(view, classes: ["HostingView", "DocumentView"]) {
                try? data.write(to: directory.appending(path: "\(safeName)\(tabbed)-composite.png"))
            }
            dumpHierarchy(view, window: name)
            if let layerImage = renderLayers(of: view) {
                try? layerImage.write(to: directory.appending(path: "\(safeName)\(tabbed)-layers.png"))
            }
        }
    }
}

/// The project window's scripted hooks (see CLAUDE.md → Build & test commands): each environment variable opens a
/// view, a sheet or a plan card so it can be looked at in a snapshot. Kept here, out of `ProjectWindow`.
struct ProjectDebugHooks: ViewModifier {
    let session: ProjectSession
    @Binding var showsCommandLog: Bool
    @Binding var mainMode: MainMode

    func body(content: Content) -> some View {
        content.onAppear {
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
            // GITFUSE_DEBUG_SHELVE=<project>:<name>[:run|:unshelve] shelves what the Changes list shows under that name
            // (opens the plan card; :run presses Run; :unshelve then also unshelves it again).
            let shelve = (ProcessInfo.processInfo.environment["GITFUSE_DEBUG_SHELVE"] ?? "").split(separator: ":").map(String.init)
            if shelve.count >= 2, shelve[0] == session.name {
                Task {
                    for _ in 0..<80 where session.status?.refreshedAt == nil { try? await Task.sleep(for: .milliseconds(100)) }
                    try? await Task.sleep(for: .seconds(1))
                    session.requestShelve(session.visibleChangeRows)
                    guard let request = session.shelveRequest else { return }
                    session.shelveRequest = nil
                    try? await Task.sleep(for: .milliseconds(600))
                    session.shelve(request, name: shelve[1])
                    guard shelve.count > 2 else { return }
                    try? await Task.sleep(for: .seconds(2))
                    await session.actionPlan?.run()
                    try? await Task.sleep(for: .seconds(1))
                    session.actionPlan = nil
                    mainMode = .stashes
                    guard shelve[2] == "unshelve", let shelf = session.shelfStore.list().first else { return }
                    try? await Task.sleep(for: .seconds(4))
                    session.unshelve(shelf, removeAfterwards: true)
                    try? await Task.sleep(for: .seconds(2))
                    await session.actionPlan?.run()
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
    }
}
#endif
