import Foundation
import Testing
@testable import GitFuseCore

@Suite struct CommandClassifierTests {
    private func classify(_ line: String) -> CommandClassification {
        CommandClassifier.classify(line.split(separator: " ").map(String.init))
    }

    @Test(arguments: [
        "status --porcelain=v2 --branch -z",
        "-C libs/core status --porcelain=v2 -z",
        "-c core.quotepath=off log --format=%H%x00%s -n 20",
        "--no-optional-locks diff --cached",
        "rev-parse --show-toplevel --show-superproject-working-tree",
        "ls-files --stage -z",
        "for-each-ref --format=%(refname)",
        "merge-tree --write-tree main feature",
        "config --file .gitmodules -z --get-regexp ^submodule\\..*\\.path$",
        "config --global --get user.name",
        "config user.email",
        "config get user.name",
        "config -l",
        "branch",
        "branch --show-current",
        "branch -vv",
        "branch --list feature/*",
        "branch -a --format=%(refname:short)",
        "tag",
        "tag -l v1.*",
        "remote -v",
        "remote get-url origin",
        "remote show -n origin",
        "stash list",
        "submodule status --recursive",
        "symbolic-ref --quiet --short HEAD",
        "reflog",
        "reflog show main",
        "lfs version",
        "clean -n -d",
        "add --dry-run .",
        "apply --check fix.patch",
        "--version",
        "--exec-path",
        "",
    ])
    func readOnly(line: String) {
        let result = classify(line)
        #expect(result.commandClass == .readOnly, "\(line)")
        #expect(!result.isDestructive, "\(line)")
    }

    @Test(arguments: [
        "add -- src/a.kt",
        "stage README.md",
        "-C libs/core add -A",
        "rm --cached secrets.txt",
        "restore --staged -- src/a.kt",
        "reset -q -- src/a.kt",
        "reset",
        "update-index --refresh",
        "apply --cached fix.patch",
    ])
    func indexOnly(line: String) {
        let result = classify(line)
        #expect(result.commandClass == .indexOnly, "\(line)")
        #expect(!result.isDestructive, "\(line)")
    }

    @Test(arguments: [
        "fetch",
        "fetch --all --prune",
        "-C libs/core fetch origin",
        "fetch origin main",
        "fetch origin +refs/heads/*:refs/remotes/origin/*",
        "ls-remote origin",
        "remote show origin",
        "remote update",
    ])
    func network(line: String) {
        #expect(classify(line).commandClass == .network, "\(line)")
    }

    @Test(arguments: [
        "commit -m Fix",
        "-C libs/core commit -m Fix",
        "merge --no-edit feature",
        "rebase main",
        "cherry-pick abc123",
        "pull --ff-only",
        "push origin main",
        "push -u origin feature/login",
        "clone --recurse-submodules git@host:repo.git",
        "submodule update --init --recursive",
        "switch feature/login",
        "checkout main",
        "branch feature/new",
        "branch -d old",
        "tag v1.0",
        "tag -a v1.0 -m Release",
        "config user.name Someone",
        "config set user.name Someone",
        "config --unset user.name",
        "remote add upstream git@host:repo.git",
        "stash",
        "stash push -m wip",
        "reset HEAD~1",
        "reset --soft HEAD~1",
        "fetch origin main:main",
        "fetch -u origin",
        "log --output=/tmp/x",
        "init",
        "frobnicate",
        "--unknown-global status",
        "-C",
    ])
    func historyOrRemote(line: String) {
        #expect(classify(line).commandClass == .historyOrRemote, "\(line)")
    }

    @Test(arguments: [
        "reset --hard",
        "reset --hard origin/main",
        "reset --ha",
        "clean -fd",
        "clean -f -x",
        "push --force origin main",
        "push -f origin main",
        "push -uf origin main",
        "push --forc origin main",
        "push --force-with-lease origin main",
        "push --force-with-lease=main:abc123 origin main",
        "push origin +main",
        "push origin :old-branch",
        "push --delete origin old-branch",
        "push --mirror backup",
        "branch -D old",
        "branch -M new-name",
        "branch -f main abc123",
        "checkout -f main",
        "checkout -- src/a.kt",
        "checkout -B main origin/main",
        "switch --discard-changes main",
        "switch -C main",
        "restore src/a.kt",
        "restore --staged --worktree src/a.kt",
        "stash drop",
        "stash clear",
        "update-ref -d refs/heads/x",
        "reflog expire --expire=now --all",
        "gc --prune=now",
        "submodule update --force",
        "worktree remove --force ../wt",
        "rm -f src/a.kt",
    ])
    func destructive(line: String) {
        let result = classify(line)
        #expect(result.commandClass == .historyOrRemote, "\(line)")
        #expect(result.isDestructive, "\(line)")
    }

    @Test(arguments: [
        "push origin main",
        "push --force-if-includes origin main",
        "branch -d merged",
        "checkout -b feature/x",
        "commit --amend -m Fix",
        "switch -c feature/x",
    ])
    func notDestructive(line: String) {
        #expect(!classify(line).isDestructive, "\(line)")
    }

    @Test func reportsSubcommandAfterGlobalOptions() {
        #expect(classify("-C libs/core -c a=b --no-pager status").subcommand == "status")
        #expect(classify("--git-dir=.git --work-tree=. log").subcommand == "log")
        #expect(classify("--version").subcommand == nil)
    }
}

@Suite struct PlanTests {
    private let root = URL(filePath: "/tmp/project")

    @Test func stepArgumentsAddRepositoryFlag() {
        #expect(PlanStep(repository: "libs/core", arguments: ["commit", "-m", "x"], explanation: "")
            .gitArguments == ["-C", "libs/core", "commit", "-m", "x"])
        #expect(PlanStep(repository: "", arguments: ["push"], explanation: "").gitArguments == ["push"])
    }

    @Test func approvalRequiresStepsAndConfirmationForDestructiveOnes() throws {
        #expect(throws: PlanApprovalError.empty) { try Plan(title: "Empty", projectRoot: root, steps: []).approve() }

        let reset = PlanStep(repository: "", arguments: ["reset", "--hard", "origin/main"], explanation: "Discard", risk: .safe)
        let plan = Plan(title: "Reset", projectRoot: root, steps: [reset])
        #expect(reset.effectiveRisk == .destructive)
        #expect(throws: PlanApprovalError.destructiveStepsNeedConfirmation([reset.id])) { try plan.approve() }

        let approved = try plan.approve(confirmingDestructiveSteps: true)
        #expect(approved.contains(reset))
        var edited = reset
        edited.arguments = ["reset", "--hard", "HEAD~5"]
        #expect(!approved.contains(edited))
    }
}
