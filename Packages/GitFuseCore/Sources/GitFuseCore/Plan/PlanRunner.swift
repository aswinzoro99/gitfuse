import Foundation

/// The state of one step while a plan runs.
public enum PlanStepState: Hashable, Sendable {
    case pending
    case running
    case succeeded(duration: TimeInterval)
    case failed(GitCommandError, exitCode: Int32?)
    /// A later step that didn't run because an earlier one failed or the owner stopped the plan.
    case notRun
}

/// What a plan run reports as it goes.
public enum PlanRunEvent: Sendable {
    case stepStarted(PlanStep.ID)
    /// Output as it arrives (stdout and stderr together, in order), for the running step.
    case output(PlanStep.ID, String)
    case stepFinished(PlanStep.ID, PlanStepState)
    case finished(PlanRunSummary)
}

public struct PlanRunSummary: Sendable {
    public var states: [PlanStep.ID: PlanStepState]
    /// The step that failed (nothing after it ran), or nil when the plan finished.
    public var failedStep: PlanStep.ID?
    public var wasStopped: Bool

    public var succeeded: Bool { failedStep == nil && !wasStopped }
}

/// Runs an approved plan's steps in order through `GitRunner`: one step at a time, stops at the first failure,
/// records every command under one Command log action, and can retry from the step that failed.
///
/// This is the only path that runs `historyOrRemote` commands (GitRunner refuses them without an approved plan).
public actor PlanRunner {
    public nonisolated let plan: ApprovedPlan
    private let runner: GitRunner
    private let action: ActionContext
    private var states: [PlanStep.ID: PlanStepState]
    private var output: [PlanStep.ID: String] = [:]
    private var subscribers: [UUID: AsyncStream<PlanRunEvent>.Continuation] = [:]
    private var current: Task<PlanRunSummary, Never>?
    private var stopRequested = false

    public init(plan: ApprovedPlan, runner: GitRunner, action: ActionContext) {
        self.plan = plan
        self.runner = runner
        self.action = action
        states = Dictionary(uniqueKeysWithValues: plan.plan.steps.map { ($0.id, PlanStepState.pending) })
    }

    public var stepStates: [PlanStep.ID: PlanStepState] { states }
    public var stepOutput: [PlanStep.ID: String] { output }

    public func events() -> AsyncStream<PlanRunEvent> {
        let (stream, continuation) = AsyncStream<PlanRunEvent>.makeStream(bufferingPolicy: .unbounded)
        let id = UUID()
        subscribers[id] = continuation
        continuation.onTermination = { _ in Task { await self.removeSubscriber(id) } }
        return stream
    }

    /// Runs from `startIndex` (0, or the failed step's index to retry). Earlier steps keep their state.
    @discardableResult
    public func run(from startIndex: Int = 0) async -> PlanRunSummary {
        if let current { return await current.value }
        stopRequested = false
        let task = Task { await self.execute(from: startIndex) }
        current = task
        let summary = await task.value
        current = nil
        return summary
    }

    /// Stops the running command (git gets SIGTERM, then SIGKILL) and skips the rest.
    public func stop() {
        stopRequested = true
        current?.cancel()
    }

    /// The index of the step a retry should start from: the failed one, or the first one that didn't run.
    public var retryIndex: Int? {
        let steps = plan.plan.steps
        return steps.firstIndex { step in
            switch states[step.id] {
            case .failed?, .notRun?, .pending?: true
            default: false
            }
        }
    }

    private func execute(from startIndex: Int) async -> PlanRunSummary {
        let steps = plan.plan.steps
        for step in steps[startIndex...] {
            states[step.id] = .pending
            output[step.id] = nil
        }
        var failed: PlanStep.ID?
        for (index, step) in steps.enumerated() where index >= startIndex {
            if stopRequested || Task.isCancelled {
                markNotRun(after: index - 1)
                return finish(failed: nil, stopped: true)
            }
            states[step.id] = .running
            broadcast(.stepStarted(step.id))
            let id = step.id
            let result: CommandResult
            do {
                result = try await runner.run(step, of: plan, action: action, timeout: .none) { [weak self] chunk in
                    let text = String(decoding: chunk.data, as: UTF8.self)
                    Task { await self?.appendOutput(text, to: id) }
                }
            } catch {
                let state = PlanStepState.failed(GitCommandError(commandLine: step.gitArguments.joined(separator: " "),
                                                                 message: "\(error)"), exitCode: nil)
                states[step.id] = state
                broadcast(.stepFinished(step.id, state))
                failed = step.id
                markNotRun(after: index)
                break
            }
            let state: PlanStepState
            if result.succeeded {
                state = .succeeded(duration: result.record.duration ?? 0)
            } else {
                state = .failed(GitCommandError(result, fallback: "git failed"), exitCode: result.exitCode)
            }
            output[step.id] = combinedOutput(result)
            states[step.id] = state
            broadcast(.stepFinished(step.id, state))
            if case .failed = state {
                if result.status == .cancelled || stopRequested {
                    markNotRun(after: index)
                    return finish(failed: step.id, stopped: true)
                }
                failed = step.id
                markNotRun(after: index)
                break
            }
        }
        return finish(failed: failed, stopped: false)
    }

    private func combinedOutput(_ result: CommandResult) -> String {
        [result.stdoutText, result.stderrText].filter { !$0.isEmpty }.joined(separator: result.stdoutText.hasSuffix("\n") ? "" : "\n")
    }

    private func appendOutput(_ text: String, to id: PlanStep.ID) {
        guard case .running? = states[id] else { return }
        output[id, default: ""] += text
        broadcast(.output(id, text))
    }

    private func markNotRun(after index: Int) {
        let steps = plan.plan.steps
        guard index + 1 < steps.count else { return }
        for step in steps[(index + 1)...] {
            states[step.id] = .notRun
            broadcast(.stepFinished(step.id, .notRun))
        }
    }

    private func finish(failed: PlanStep.ID?, stopped: Bool) -> PlanRunSummary {
        let summary = PlanRunSummary(states: states, failedStep: failed, wasStopped: stopped)
        broadcast(.finished(summary))
        return summary
    }

    private func broadcast(_ event: PlanRunEvent) {
        for continuation in subscribers.values { continuation.yield(event) }
    }

    private func removeSubscriber(_ id: UUID) {
        subscribers[id] = nil
    }
}

/// Plain-English explanations of the parts of a git command line, for the plan card's dotted-underline tooltips.
public enum CommandExplanation {
    /// One explanation per argument index (only arguments worth explaining).
    public static func explanations(for arguments: [String]) -> [Int: String] {
        var result: [Int: String] = [:]
        var index = 0
        var subcommandIndex: Int?
        while index < arguments.count {
            let argument = arguments[index]
            if argument == "-C", index + 1 < arguments.count {
                result[index] = "Run in \(arguments[index + 1]) (that repository), not the project folder."
                index += 2
                continue
            }
            if argument == "--literal-pathspecs" {
                result[index] = "Treat file names literally, so characters like * or : in a name are never patterns."
                index += 1
                continue
            }
            if subcommandIndex == nil, !argument.hasPrefix("-") {
                subcommandIndex = index
                result[index] = subcommand(argument, rest: Array(arguments[(index + 1)...]))
                index += 1
                continue
            }
            if let explanation = option(argument, subcommand: subcommandIndex.map { arguments[$0] }) {
                result[index] = explanation
            }
            index += 1
        }
        return result
    }

    private static func subcommand(_ name: String, rest: [String]) -> String? {
        switch name {
        case "commit": rest.contains("--amend")
            ? "Replace the last commit with a new one (a new hash). Only safe for commits nobody else has yet."
            : "Record what's staged in this repository as a new commit."
        case "add": "Stage these paths for the next commit. A submodule path stages the commit the submodule has checked out (its new pointer)."
        case "switch":
            if rest.contains("--detach") {
                "Check out this exact commit without being on a branch (\"detached HEAD\"). Uncommitted changes come along unless they'd be overwritten."
            } else if rest.contains("-c") {
                "Create a branch and move onto it. Files and staged changes stay as they are."
            } else {
                "Move onto this branch: the files change to its last commit. Uncommitted changes come along unless they'd be overwritten."
            }
        case "merge": rest.contains("--ff-only")
            ? "Bring this branch up to the given commit. --ff-only means it only moves forward; git refuses instead of creating a merge commit."
            : "Combine another branch's commits into this one."
        case "branch":
            if rest.contains(where: { $0.hasPrefix("--set-upstream-to") }) {
                "Set which remote branch this branch tracks, so `git pull` and `git push` know where to go."
            } else if rest.contains("--unset-upstream") {
                "Stop tracking a remote branch. Nothing is deleted."
            } else if rest.contains("-m") {
                "Rename a branch."
            } else {
                "List, create or delete branches."
            }
        case "submodule": "Work with submodules: repositories inside this one, each pinned to a commit the parent records."
        case "fetch": "Download new commits and branches from the remote. Your branches and files don't change."
        case "pull": "Fetch, then bring the new commits into your branch."
        case "push":
            if rest.contains("--delete") {
                "Delete a branch or tag on the remote, for everyone."
            } else if rest.contains(where: { $0.hasPrefix("refs/tags/") }) {
                "Upload a tag to the remote."
            } else {
                "Upload your branch's new commits to the remote."
            }
        case "revert": "Make a new commit that undoes an earlier one. Nothing is rewritten, so it's safe after pushing."
        case "cherry-pick": "Copy a commit from elsewhere onto the current branch, as a new commit."
        case "rebase": "Replay this branch's own commits on top of another branch. The replayed commits get new hashes."
        case "reset": "Move the current branch to another commit. The flag says what happens to the changes in between."
        case "tag": rest.contains("-d") ? "Delete a tag (a name for a commit). The commit stays." : "Give a commit a permanent name, e.g. a release number."
        case "format-patch": "Write commits as .patch files (message and changes) that can be emailed or applied with `git am`."
        case "restore": "Put files back from a commit (or unstage them)."
        case "clean": "Delete untracked files."
        case "rm": "Remove paths from the index."
        default: nil
        }
    }

    private static func option(_ argument: String, subcommand: String?) -> String? {
        switch (subcommand, argument) {
        case ("commit", "-m"): "The commit message follows."
        case ("switch", "-c"): "Create the branch first."
        case (_, "--"): "Everything after this is a path, never an option."
        case ("restore", "--source=HEAD"): "Take the files from the last commit."
        case ("restore", "--staged"): "Reset the staged version."
        case ("restore", "--worktree"): "Reset the file on disk."
        case ("clean", "-f"): "Really delete (git refuses without it)."
        case ("submodule", "update"): "Put submodules at the commits the parent records."
        case ("submodule", "--init"): "Set up submodules that were never downloaded (clone them first)."
        case ("submodule", "--recursive"): "Also do it for submodules inside submodules."
        case ("switch", "--track"), ("branch", "--track"): "Make the new branch track the branch it starts from (pull and push go there)."
        case ("switch", "--no-track"), ("branch", "--no-track"): "Don't make the new branch track where it starts; it gets its own remote branch when first pushed."
        case ("fetch", "--prune"): "Also forget remote branches that were deleted on the remote."
        case ("reset", "--soft"): "Keep the changes of the commits taken off, staged."
        case ("reset", "--mixed"): "Keep the changes of the commits taken off in your files, unstaged."
        case ("reset", "--keep"): "Throw away the changes of the commits taken off, but keep your uncommitted edits (refuses if they clash)."
        case ("reset", "--hard"): "Throw away the commits' changes and every uncommitted change. Can't be undone for uncommitted work."
        case ("reset", "HEAD~1"): "The commit before the current one."
        case ("revert", "--no-edit"), ("merge", "--no-edit"): "Use git's prepared message instead of opening an editor."
        case ("revert", "-m"), ("cherry-pick", "-m"): "For a merge commit: compare with parent number 1 (the branch it was merged into)."
        case ("commit", "--amend"): "Replace the last commit instead of adding a new one."
        case ("commit", "--only"): "Leave out what's staged: only the message changes."
        case ("tag", "-a"): "An annotated tag: stores a message, your name and the date."
        case ("tag", "-d"): "Delete the tag."
        case ("push", "--delete"): "Delete it on the remote."
        case ("format-patch", "-1"): "Just this one commit."
        case ("format-patch", "-o"): "The folder to write the patch into."
        case ("branch", "-m"): "Rename: old name, then new name."
        case ("rebase", "--interactive"): "Follow a todo list (pick, squash, fixup, drop, exec…) instead of replaying every commit as it is."
        case ("rebase", "--root"): "Start from the repository's very first commit."
        default: nil
        }
    }
}
