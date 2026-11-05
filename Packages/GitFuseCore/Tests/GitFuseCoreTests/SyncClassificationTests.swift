import Testing
@testable import GitFuseCore

@Suite struct SyncClassificationTests {
    @Test(arguments: [
        (["remote"], CommandClass.readOnly),
        (["fetch", "--prune", "--no-recurse-submodules"], .network),
        (["merge", "--ff-only", "@{upstream}"], .historyOrRemote),
        (["switch", "--detach", "abc"], .historyOrRemote),
        (["push", "-u", "--recurse-submodules=check", "origin", "feature/login"], .historyOrRemote),
        (["rebase", "@{upstream}"], .historyOrRemote),
        (["merge", "--no-edit", "@{upstream}"], .historyOrRemote),
        (["rev-list", "--count", "HEAD", "--not", "--remotes=origin"], .readOnly),
        (["cat-file", "-s", "HEAD:big.bin"], .readOnly),
        (["config", "--get", "branch.main.remote"], .readOnly),
        (["merge-tree", "--write-tree", "HEAD", "@{upstream}"], .readOnly),
        (["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{upstream}"], .readOnly),
    ] as [([String], CommandClass)])
    func syncCommandsAreClassified(arguments: [String], expected: CommandClass) {
        #expect(CommandClassifier.classify(arguments).commandClass == expected)
        #expect(!CommandClassifier.classify(arguments).isDestructive)
    }
}
