#if DEBUG
import AppKit
import SwiftUI

/// Development aid (Debug builds only), driven by environment variables:
///
/// - `GITFUSE_SNAPSHOT_DIR=<dir>`: every 1.5 s, writes a PNG of each visible window, rendered by the app itself
///   (no screen-recording permission needed).
/// - `GITFUSE_DEBUG_OPEN=<path>[:<path>…]`: opens these folders after launch, as tabs. Prefix a path with `+` to open
///   it in a new window instead.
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
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let name = window.title.isEmpty ? "window-\(index)" : window.title
            let safeName = name.replacing(/[^A-Za-z0-9 _-]/, with: "_")
            let tabbed = (window.tabbedWindows?.count ?? 0) > 1 ? "-tab" : ""
            try? bitmap.representation(using: .png, properties: [:])?
                .write(to: directory.appending(path: "\(safeName)\(tabbed).png"))
        }
    }
}
#endif
