import Foundation
import Testing
@testable import GitFuseCore

@Suite struct RepoGraphTests {
    private func graph(_ root: URL) async throws -> RepoGraph {
        try await RepoOpener(runner: GitRunner(installation: testInstallation()))
            .assess(root, action: RecordingSink().context()).get().graph
    }

    @Test func buildsTheNestedTree() async throws {
        let root = try await Fixtures.androidApp
        let graph = try await graph(root)

        #expect(graph.rootNode.children == ["libs/core", "libs/network", "libs/design-system"])
        #expect(graph.rootNode.gitDirectory == root.appending(path: ".git").path)

        let icons = try #require(graph["libs/design-system/icons"])
        #expect(icons.depth == 2)
        #expect(icons.parentPath == "libs/design-system")
        #expect(icons.pathInParent == "icons")
        #expect(icons.isInitialized)
        #expect(icons.gitDirectory == root.appending(path: ".git/modules/libs/design-system/modules/icons").path)
        #expect(graph["libs/core"]?.pathInParent == "libs/core")
        #expect(graph.ancestry(of: "libs/design-system/icons") == ["libs/design-system/icons", "libs/design-system", ""])
        #expect(graph.url(for: "libs/core").path == root.appending(path: "libs/core").path)
        #expect(graph.summary == SubmoduleSummary(total: 4, nested: 1, uninitialized: []))
    }

    @Test func keepsUninitializedSubmodulesWithoutAGitDirectory() async throws {
        let graph = try await graph(try await Fixtures.androidAppUninit)

        #expect(graph.submodules.map(\.path) == ["libs/core", "libs/network", "libs/design-system"])
        #expect(graph.submodules.allSatisfy { !$0.isInitialized && $0.gitDirectory == nil })
        #expect(graph.initialized.map(\.path) == [""])
    }

    @Test func toleratesAnUnreadableGitmodulesFile() async throws {
        let folder = try TemporaryDirectory()
        _ = try rawGit(["init", "-q", "-b", "main"], in: folder.url)
        try "[submodule \"broken\"\n\tpath = = =\n[[[".write(to: folder.url.appending(path: ".gitmodules"), atomically: true, encoding: .utf8)

        let graph = try await graph(folder.url)

        #expect(graph.submodules.isEmpty)
    }
}
