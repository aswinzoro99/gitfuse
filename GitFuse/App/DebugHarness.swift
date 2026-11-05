#if DEBUG
import AppKit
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
#endif
