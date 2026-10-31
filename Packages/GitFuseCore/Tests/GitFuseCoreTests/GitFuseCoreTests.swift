import Foundation
import Testing
@testable import GitFuseCore

@Test func versionIsSet() {
    #expect(!GitFuseCore.version.isEmpty)
}

/// GitFuseCore must stay UI-free so it can be tested headlessly (CLAUDE.md → Tech stack).
@Test func coreSourcesDoNotImportUIFrameworks() throws {
    let sources = URL(filePath: #filePath)
        .deletingLastPathComponent()  // GitFuseCoreTests
        .deletingLastPathComponent()  // Tests
        .deletingLastPathComponent()  // GitFuseCore package root
        .appending(path: "Sources/GitFuseCore")
    // Matches `import AppKit`, `@preconcurrency import SwiftUI`, `import class AppKit.NSView`, …
    let uiImport = try Regex(
        #"(?m)^\s*(@\w+\s+)*import\s+((typealias|struct|class|enum|protocol|let|var|func)\s+)?(SwiftUI|AppKit|UIKit|Cocoa)\b"#
    )

    let enumerator = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
    var checked = 0
    for case let file as URL in enumerator where file.pathExtension == "swift" {
        checked += 1
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text.firstMatch(of: uiImport) == nil, "\(file.lastPathComponent) imports a UI framework")
    }
    #expect(checked > 0, "found no Swift sources at \(sources.path)")
}
