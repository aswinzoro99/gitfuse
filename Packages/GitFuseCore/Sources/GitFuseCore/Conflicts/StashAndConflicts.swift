import Foundation

// MARK: - Operations in progress

/// A multi-step git operation that stopped (usually on conflicts) and waits to be continued or aborted.
public enum RepoOperation: String, Hashable, Sendable {
    case merge
    case rebase
    case cherryPick = "cherry-pick"
    case revert

    /// From the marker files git leaves in the repository's git directory (file checks, no git command).
    public static func detect(gitDirectory: String) -> RepoOperation? {
        let manager = FileManager.default
        if manager.fileExists(atPath: gitDirectory + "/rebase-merge") || manager.fileExists(atPath: gitDirectory + "/rebase-apply") {
            return .rebase
        }
        if manager.fileExists(atPath: gitDirectory + "/MERGE_HEAD") { return .merge }
        if manager.fileExists(atPath: gitDirectory + "/CHERRY_PICK_HEAD") { return .cherryPick }
        if manager.fileExists(atPath: gitDirectory + "/REVERT_HEAD") { return .revert }
        return nil
    }

    public var noun: String { rawValue }

    /// Finishes the operation once every conflict is resolved and staged. git would open an editor for the message,
    /// so these keep git's prepared message (`--no-edit`, or `GIT_EDITOR=true` where there's no such option).
    public func continuePlan(repository: String, root: URL, name: String) -> Plan {
        let step: PlanStep = switch self {
        case .merge:
            PlanStep(repository: repository, arguments: ["commit", "--no-edit"],
                     explanation: "Conclude the merge with git's prepared message.", risk: .caution)
        case .rebase:
            PlanStep(repository: repository, arguments: ["rebase", "--continue"],
                     explanation: "Commit the resolved step and replay the rest. It may stop again on the next conflict.",
                     risk: .caution, environment: ["GIT_EDITOR": "true"])
        case .cherryPick:
            PlanStep(repository: repository, arguments: ["cherry-pick", "--continue"],
                     explanation: "Commit the resolved cherry-pick with its original message.", risk: .caution,
                     environment: ["GIT_EDITOR": "true"])
        case .revert:
            PlanStep(repository: repository, arguments: ["revert", "--continue"],
                     explanation: "Commit the resolved revert.", risk: .caution, environment: ["GIT_EDITOR": "true"])
        }
        return Plan(title: "Continue the \(noun) in \(name)", projectRoot: root, steps: [step])
    }

    /// Goes back to where things were before the operation started. Conflict resolutions made so far are lost.
    public func abortPlan(repository: String, root: URL, name: String) -> Plan {
        Plan(title: "Abort the \(noun) in \(name)", projectRoot: root, steps: [
            PlanStep(repository: repository, arguments: [rawValue, "--abort"],
                     explanation: "Return \(name) to how it was before the \(noun). Resolutions made so far are thrown away.",
                     risk: .destructive),
        ])
    }
}

// MARK: - Stash

public struct StashEntry: Identifiable, Hashable, Sendable {
    /// `stash@{0}`.
    public var reference: String
    public var commit: String
    /// git's description: "On main: message" or "WIP on main: abc123 subject".
    public var title: String
    public var date: Date
    public var id: String { commit }
}

public enum Stasher {
    public static func list(repository: String, root: URL, runner: GitRunner, action: ActionContext) async -> [StashEntry] {
        let reader = GitReader(runner: runner, root: root, action: action)
        guard let result = await reader.run(repository, ["stash", "list", "-z", "--format=%gd%x1f%H%x1f%gs%x1f%ct"]),
              result.succeeded
        else { return [] }
        return result.stdout.split(separator: 0).compactMap { record in
            let fields = record.split(separator: 0x1F, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
            guard fields.count == 4, let seconds = TimeInterval(fields[3].trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
            return StashEntry(reference: fields[0].trimmingCharacters(in: .whitespacesAndNewlines), commit: fields[1], title: fields[2],
                              date: Date(timeIntervalSince1970: seconds))
        }
    }

    /// Stashes the given repositories' changes with one message (each repo gets its own stash).
    public static func stashPlan(_ repositories: [String], message: String, includeUntracked: Bool, root: URL, rootName: String) -> Plan {
        let steps = repositories.map { repository in
            PlanStep(repository: repository, arguments: ["stash", "push"] + (includeUntracked ? ["--include-untracked"] : []) + ["-m", message],
                     explanation: "Put \(repository.isEmpty ? rootName : repository)'s changes\(includeUntracked ? " (new files too)" : "") aside and leave it clean.",
                     risk: .caution)
        }
        return Plan(title: repositories.count == 1 ? "Stash \(repositories[0].isEmpty ? rootName : repositories[0])" : "Stash \(repositories.count) repos",
                    projectRoot: root, steps: steps)
    }

    public enum Operation: String, Sendable { case apply, pop, drop }

    public static func plan(_ operation: Operation, _ entry: StashEntry, repository: String, root: URL, name: String) -> Plan {
        let step: PlanStep = switch operation {
        case .apply:
            PlanStep(repository: repository, arguments: ["stash", "apply", entry.reference],
                     explanation: "Bring the stashed changes back and keep the stash. Stops on conflicts.", risk: .caution)
        case .pop:
            PlanStep(repository: repository, arguments: ["stash", "pop", entry.reference],
                     explanation: "Bring the stashed changes back and remove the stash (git keeps it if there are conflicts).", risk: .caution)
        case .drop:
            PlanStep(repository: repository, arguments: ["stash", "drop", entry.reference],
                     explanation: "Delete this stash. Its changes can be lost.", risk: .destructive)
        }
        return Plan(title: "\(operation.rawValue.capitalized) \(entry.reference) in \(name)", projectRoot: root, steps: [step])
    }
}

// MARK: - Conflict markers

/// A file with conflict markers, split into plain text and conflicts, so each conflict can be resolved by choice.
public struct ConflictFile: Hashable, Sendable {
    public enum Segment: Hashable, Sendable {
        case text(String)
        case conflict(Conflict)
    }

    public struct Conflict: Hashable, Sendable {
        /// The label after `<<<<<<<` (usually HEAD) and after `>>>>>>>` (the other side).
        public var oursLabel: String
        public var theirsLabel: String
        public var ours: String
        public var theirs: String
        /// diff3 style's common ancestor, when present.
        public var base: String?
    }

    public enum Choice: Hashable, Sendable {
        case ours
        case theirs
        /// Ours, then theirs.
        case both
        /// Text the owner wrote for this block (a newline is added when it doesn't end with one).
        case custom(String)
    }

    public var segments: [Segment]

    public var conflicts: [Conflict] {
        segments.compactMap { if case .conflict(let conflict) = $0 { conflict } else { nil } }
    }

    /// Splits text with `<<<<<<<` / `|||||||` / `=======` / `>>>>>>>` markers (each at the start of a line). Returns nil
    /// when the markers don't pair up. Line endings are kept, so an untouched file round-trips exactly.
    public static func parse(_ text: String) -> ConflictFile? {
        var segments: [Segment] = []
        var plain = ""
        var current: (oursLabel: String, ours: String, base: String?, theirs: String, part: Int)?
        // Split on the newline byte: Swift treats "\r\n" as one Character, so searching for "\n" would miss CRLF files.
        var lines: [Substring] = []
        let utf8 = text.utf8
        var start = utf8.startIndex
        while start < utf8.endIndex {
            let end = utf8[start...].firstIndex(of: 0x0A).map { utf8.index(after: $0) } ?? utf8.endIndex
            lines.append(text[start..<end])
            start = end
        }
        for line in lines {
            var content = Substring(line)
            if content.utf8.last == 0x0A { content = Substring(content.utf8.dropLast()) }
            if content.utf8.last == 0x0D { content = Substring(content.utf8.dropLast()) }
            if content.hasPrefix("<<<<<<<"), current == nil {
                if !plain.isEmpty { segments.append(.text(plain)); plain = "" }
                current = (String(content.dropFirst(7)).trimmingCharacters(in: .whitespaces), "", nil, "", 0)
            } else if content.hasPrefix("|||||||"), current?.part == 0 {
                current?.base = ""
                current?.part = 1
            } else if content.hasPrefix("======="), let part = current?.part, part <= 1 {
                current?.part = 2
            } else if content.hasPrefix(">>>>>>>"), let state = current, state.part == 2 {
                segments.append(.conflict(Conflict(oursLabel: state.oursLabel,
                                                   theirsLabel: String(content.dropFirst(7)).trimmingCharacters(in: .whitespaces),
                                                   ours: state.ours, theirs: state.theirs, base: state.base)))
                current = nil
            } else if let part = current?.part {
                switch part {
                case 0: current?.ours += line
                case 1:
                    let base = current?.base ?? ""
                    current?.base = base + line
                default: current?.theirs += line
                }
            } else {
                plain += line
            }
        }
        guard current == nil else { return nil }
        if !plain.isEmpty { segments.append(.text(plain)) }
        return ConflictFile(segments: segments)
    }

    /// The file with every conflict replaced by its choice. Nil while any conflict has no choice.
    public func resolved(_ choices: [Int: Choice]) -> String? {
        var output = ""
        var index = 0
        for segment in segments {
            switch segment {
            case .text(let text):
                output += text
            case .conflict(let conflict):
                guard let choice = choices[index] else { return nil }
                switch choice {
                case .ours: output += conflict.ours
                case .theirs: output += conflict.theirs
                case .both: output += conflict.ours + conflict.theirs
                case .custom(let text): output += text.isEmpty || text.hasSuffix("\n") ? text : text + "\n"
                }
                index += 1
            }
        }
        return output
    }
}
