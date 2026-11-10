import Foundation
import Testing
@testable import GitFuseCore

@Suite struct SequenceTests {
    @Test func tokenizesLikeAShellWithoutRunningOne() {
        #expect(SequenceExpander.tokenize("git switch -c feature/{name}") == ["switch", "-c", "feature/{name}"])
        #expect(SequenceExpander.tokenize(#"commit -m "Fix it; rm -rf /" --author='A B'"#) == ["commit", "-m", "Fix it; rm -rf /", "--author=A B"])
        #expect(SequenceExpander.tokenize(#"log a\ b "" x"#) == ["log", "a b", "", "x"])
    }

    @Test func findsAndValidatesVariables() {
        let sequence = SequenceExpander.examples()[0]
        #expect(sequence.variables == ["name"])
        #expect(SequenceExpander.validate(["name": "signup-flow"], for: sequence).isEmpty)
        #expect(SequenceExpander.validate([:], for: sequence)["name"] == "Enter a value.")
        for bad in ["sign up", "a..b", "-x", "x.", "a:b", "x.lock"] {
            #expect(SequenceExpander.validate(["name": bad], for: sequence)["name"] != nil, "\(bad)")
        }
    }

    @Test func expandsInRunOrderWithBuiltIns() async throws {
        let runner = GitRunner(installation: testInstallation())
        let graph = try await RepoOpener(runner: runner).assess(try await Fixtures.androidApp, action: RecordingSink().context()).get().graph
        let sequence = GitSequence(name: "Test", steps: [
            SequenceStep(title: "Tag {repo}", kind: .git(["tag", "wip-{name}-{date}", "{branch}"]), targets: .all, order: .childrenFirst),
            SequenceStep(title: "Switch", kind: .git(["switch", "-c", "feature/{name}"]),
                         targets: .repos(["", "libs/core", "libs/gone"]), order: .parentFirst),
            SequenceStep(title: "Wait for {name}", kind: .pause("Check {name}")),
        ])
        let date = Date(timeIntervalSince1970: 1_798_761_600)  // 2027-01-01
        let steps = SequenceExpander.expand(sequence, graph: graph, branches: ["": "feature/login", "libs/core": "feature/login"],
                                            values: ["name": "signup"], date: date)

        guard case .git(let tags) = steps[0].body else { Issue.record("not git"); return }
        #expect(tags.map(\.repository) == ["libs/design-system/icons", "libs/core", "libs/network", "libs/design-system", ""])
        #expect(tags.last?.arguments == ["tag", "wip-signup-2027-01-01", "feature/login"])
        #expect(tags.first?.arguments.last == "HEAD")  // no branch known for icons here
        #expect(tags.first?.explanation == "Tag libs/design-system/icons")
        guard case .git(let switches) = steps[1].body else { Issue.record("not git"); return }
        #expect(switches.map(\.repository) == ["", "libs/core"])
        #expect(steps[1].missing == ["libs/gone"])
        guard case .pause(let message) = steps[2].body else { Issue.record("not pause"); return }
        #expect(message == "Check signup")
    }

    @Test func storesProjectAndSharedSequencesAndSeedsExamples() throws {
        let folder = try TemporaryDirectory()
        let store = SequenceStore(directory: folder.url)
        let project = ProjectID(rawValue: "android-app-1")
        let seeded = store.load(project: project)
        #expect(seeded.map(\.name) == ["Start feature branch", "Morning update"])
        #expect(seeded[1].scope == .allProjects)

        var edited = seeded
        edited[0].name = "Start feature"
        edited.append(GitSequence(name: "Mine", steps: [SequenceStep(title: "Status", kind: .git(["status"]))]))
        try store.save(edited, project: project)
        #expect(store.load(project: project).map(\.name) == ["Start feature", "Mine", "Morning update"])
        // Another project sees only the shared one (no seeding once something exists).
        #expect(store.load(project: ProjectID(rawValue: "other-2")).map(\.name) == ["Morning update"])
    }

    @Test func runsAnExpandedSequenceThroughThePlanEngine() async throws {
        let fixtures = try await FreshFixtures.make()
        let runner = GitRunner(installation: testInstallation())
        let sink = RecordingSink()
        let graph = try await RepoOpener(runner: runner).assess(fixtures.androidApp, action: sink.context()).get().graph
        let sequence = GitSequence(name: "Start", steps: [
            SequenceStep(title: "Create", kind: .git(["switch", "-c", "feature/{name}"]), targets: .repos(["", "libs/core"])),
        ])
        let steps = SequenceExpander.expand(sequence, graph: graph, branches: [:], values: ["name": "signup-flow"])
        guard case .git(let planSteps) = steps[0].body else { Issue.record("not git"); return }
        let plan = Plan(title: "Start — test", projectRoot: graph.root, steps: planSteps)
        let summary = await PlanRunner(plan: try plan.approve(), runner: runner, action: sink.context("Start")).run()

        #expect(summary.succeeded)
        #expect(try rawGit(["symbolic-ref", "--short", "HEAD"], in: fixtures.androidApp) == "feature/signup-flow")
        #expect(try rawGit(["-C", "libs/core", "symbolic-ref", "--short", "HEAD"], in: fixtures.androidApp) == "feature/signup-flow")
        #expect(await sink.records.filter { $0.action.title == "Start" }.count == 2)
    }
}

@Suite struct SequenceAskTests {
    @Test func pushesPullsAndDestructiveStepsAlwaysAsk() {
        #expect(SequenceStep(title: "", kind: .git(["push", "-u", "origin", "x"])).alwaysAsks)
        #expect(SequenceStep(title: "", kind: .git(["reset", "--hard", "HEAD~1"])).alwaysAsks)
        #expect(SequenceStep(title: "", kind: .action(.push)).alwaysAsks)
        #expect(SequenceStep(title: "", kind: .action(.pullAll)).alwaysAsks)
        #expect(!SequenceStep(title: "", kind: .git(["switch", "-c", "x"])).alwaysAsks)
        #expect(!SequenceStep(title: "", kind: .action(.fetchAll)).alwaysAsks)
    }
}
