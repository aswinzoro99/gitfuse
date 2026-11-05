import Foundation

/// A saved, named recipe the owner can re-run: git commands across chosen repos, GitFuse actions and pauses.
public struct GitSequence: Codable, Identifiable, Hashable, Sendable {
    public enum Scope: String, Codable, Hashable, Sendable {
        case project
        /// Available in every project (repos are resolved per project).
        case allProjects
    }

    public var id: UUID
    public var name: String
    public var steps: [SequenceStep]
    /// Last value used for each variable (pre-filled next time).
    public var lastValues: [String: String]
    public var showInToolbar: Bool
    /// ⌃⌥1…9.
    public var shortcut: Int?
    public var scope: Scope
    public var lastRun: Date?
    public var lastRunSucceeded: Bool?

    public init(id: UUID = UUID(), name: String, steps: [SequenceStep] = [], lastValues: [String: String] = [:],
                showInToolbar: Bool = true, shortcut: Int? = nil, scope: Scope = .project) {
        self.id = id
        self.name = name
        self.steps = steps
        self.lastValues = lastValues
        self.showInToolbar = showInToolbar
        self.shortcut = shortcut
        self.scope = scope
    }

    /// The owner's variables (`{name}`), in order of first use. Built-ins (`{repo}`, `{branch}`, `{date}`) aren't
    /// included.
    public var variables: [String] {
        var seen: [String] = []
        for step in steps {
            for text in step.texts {
                for match in text.matches(of: /\{([A-Za-z][A-Za-z0-9_]*)\}/) {
                    let name = String(match.1)
                    if !SequenceExpander.builtIns.contains(name), !seen.contains(name) { seen.append(name) }
                }
            }
        }
        return seen
    }
}

public struct SequenceStep: Codable, Identifiable, Hashable, Sendable {
    public enum Kind: Codable, Hashable, Sendable {
        /// git arguments (without `git` and without `-C`); may contain `{variables}`.
        case git([String])
        case action(SequenceAction)
        case pause(String)
    }

    public enum Targets: Codable, Hashable, Sendable {
        case root
        case all
        /// Paths relative to the project root ("" = root).
        case repos([String])
    }

    public enum Order: String, Codable, Hashable, Sendable {
        /// Parents before submodules (e.g. switching branches).
        case parentFirst
        /// Deepest submodules first, parent last (e.g. pushing).
        case childrenFirst
    }

    public enum OnFailure: String, Codable, Hashable, Sendable {
        case stop
        /// Go on with the next repo/step.
        case `continue`
    }

    public var id: UUID
    public var title: String
    public var kind: Kind
    public var targets: Targets
    public var order: Order
    public var onFailure: OnFailure

    public init(id: UUID = UUID(), title: String, kind: Kind, targets: Targets = .root, order: Order = .parentFirst,
                onFailure: OnFailure = .stop) {
        self.id = id
        self.title = title
        self.kind = kind
        self.targets = targets
        self.order = order
        self.onFailure = onFailure
    }

    /// Steps that always stop for a confirmation, even inside an approved run: pushes and destructive commands.
    public var alwaysAsks: Bool {
        switch kind {
        case .action(.push), .action(.pullAll): true
        case .git(let arguments):
            CommandClassifier.classify(arguments).subcommand == "push" || CommandClassifier.classify(arguments).isDestructive
        default: false
        }
    }

    var texts: [String] {
        switch kind {
        case .git(let arguments): arguments + [title]
        case .action: [title]
        case .pause(let message): [title, message]
        }
    }
}

public enum SequenceAction: String, Codable, Hashable, Sendable, CaseIterable {
    case fetchAll
    case pullAll
    case push

    public var title: String {
        switch self {
        case .fetchAll: "Fetch all"
        case .pullAll: "Pull all"
        case .push: "Push (readiness check first)"
        }
    }
}

/// A sequence step with its variables filled in and its repos resolved, ready to show ("What will run") or run.
public struct ExpandedStep: Identifiable, Sendable {
    public enum Body: Sendable {
        /// One plan step per repo, in run order.
        case git([PlanStep])
        case action(SequenceAction)
        case pause(String)
    }

    public var id: UUID { step.id }
    public var step: SequenceStep
    public var body: Body
    public var repositories: [String]
    /// Repos the step names that aren't in this project (or aren't initialized); they're skipped.
    public var missing: [String]
}

public enum SequenceExpander {
    public static let builtIns: Set<String> = ["repo", "branch", "date"]

    /// Splits a typed command line into arguments like a shell would (quotes, backslashes), without running a shell.
    /// A leading `git` is dropped.
    public static func tokenize(_ line: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var quote: Character?
        var escaping = false
        var hasToken = false
        for character in line {
            if escaping {
                current.append(character)
                escaping = false
                continue
            }
            if character == "\\", quote != "'" {
                escaping = true
                hasToken = true
                continue
            }
            if let open = quote {
                if character == open { quote = nil } else { current.append(character) }
                continue
            }
            if character == "'" || character == "\"" {
                quote = character
                hasToken = true
            } else if character.isWhitespace {
                if hasToken { tokens.append(current) }
                current = ""
                hasToken = false
            } else {
                current.append(character)
                hasToken = true
            }
        }
        if hasToken { tokens.append(current) }
        if tokens.first == "git" { tokens.removeFirst() }
        return tokens
    }

    /// Problems with the owner's values: empty, or not usable in a branch name (values usually end up in one).
    public static func validate(_ values: [String: String], for sequence: GitSequence) -> [String: String] {
        var problems: [String: String] = [:]
        for name in sequence.variables {
            let value = values[name, default: ""].trimmingCharacters(in: .whitespaces)
            if value.isEmpty {
                problems[name] = "Enter a value."
            } else if value.contains(where: { $0.isWhitespace || "~^:?*[\\".contains($0) }) || value.contains("..")
                        || value.hasPrefix("-") || value.hasSuffix(".") || value.hasSuffix("/") || value.hasSuffix(".lock") {
                problems[name] = "Not valid in a branch name (no spaces, ~ ^ : ? * [ \\, no .., can't start with - or end with . or /)."
            }
        }
        return problems
    }

    /// Fills `{variables}` in each argument; built-ins come from the repo the step runs in.
    public static func substitute(_ text: String, values: [String: String], repository: String, branch: String?, date: Date) -> String {
        var result = text
        var all = values
        all["repo"] = repository.isEmpty ? "." : repository
        all["branch"] = branch ?? "HEAD"
        all["date"] = date.formatted(.iso8601.year().month().day())
        for (name, value) in all {
            result = result.replacingOccurrences(of: "{\(name)}", with: value)
        }
        return result
    }

    /// The dry run: every step with its exact commands per repo, in run order.
    /// "All repos" skips submodules left alone in Project settings; repos a step names explicitly still run.
    public static func expand(_ sequence: GitSequence, graph: RepoGraph, branches: [String: String], values: [String: String],
                              date: Date = .now, settings: ProjectSettings = ProjectSettings()) -> [ExpandedStep] {
        sequence.steps.map { step in
            let wanted: [String] = switch step.targets {
            case .root: [""]
            case .all: graph.initialized.map(\.path).filter { !settings.isLeftAlone($0) }
            case .repos(let paths): paths
            }
            let present = wanted.filter { graph[$0]?.isInitialized == true }
            let missing = wanted.filter { graph[$0]?.isInitialized != true }
            let order = Dictionary(uniqueKeysWithValues: graph.depthFirst.enumerated().map { ($1.path, $0) })
            let ordered = present.sorted { lhs, rhs in
                let left = graph[lhs]?.depth ?? 0
                let right = graph[rhs]?.depth ?? 0
                if left != right { return step.order == .childrenFirst ? left > right : left < right }
                return (order[lhs] ?? 0) < (order[rhs] ?? 0)
            }
            switch step.kind {
            case .git(let arguments):
                let steps = ordered.map { repository in
                    let filled = arguments.map { substitute($0, values: values, repository: repository, branch: branches[repository], date: date) }
                    return PlanStep(repository: repository, arguments: filled,
                                    explanation: substitute(step.title, values: values, repository: repository, branch: branches[repository], date: date),
                                    risk: .caution)
                }
                return ExpandedStep(step: step, body: .git(steps), repositories: ordered, missing: missing)
            case .action(let action):
                return ExpandedStep(step: step, body: .action(action), repositories: [], missing: [])
            case .pause(let message):
                return ExpandedStep(step: step, body: .pause(substitute(message, values: values, repository: "", branch: branches[""], date: date)),
                                    repositories: [], missing: [])
            }
        }
    }

    /// Examples like the design's, created the first time a project has no sequences.
    public static func examples() -> [GitSequence] {
        [
            GitSequence(name: "Start feature branch", steps: [
                SequenceStep(title: "Fetch everything", kind: .action(.fetchAll)),
                SequenceStep(title: "Create the feature branch", kind: .git(["switch", "-c", "feature/{name}"]), targets: .root),
                SequenceStep(title: "Check before publishing", kind: .pause("Look over the new branch, then press Continue.")),
                SequenceStep(title: "Publish the branch", kind: .git(["push", "-u", "origin", "feature/{name}"]), targets: .root,
                             order: .childrenFirst),
            ], shortcut: 1),
            GitSequence(name: "Morning update", steps: [
                SequenceStep(title: "Fetch everything", kind: .action(.fetchAll)),
                SequenceStep(title: "Pull everything", kind: .action(.pullAll)),
            ], shortcut: 2, scope: .allProjects),
        ]
    }
}

/// Sequences on disk: one file per project, plus one for "all projects". Never in the owner's repos.
public struct SequenceStore: Sendable {
    public let directory: URL

    public init(paths: AppPaths) {
        directory = paths.root.appending(path: "sequences", directoryHint: .isDirectory)
    }

    public init(directory: URL) {
        self.directory = directory
    }

    private func file(_ name: String) -> URL { directory.appending(path: "\(name).json") }

    /// The project's own sequences, then the all-projects ones. Seeds the examples the first time.
    public func load(project: ProjectID) -> [GitSequence] {
        let own = read(file(project.rawValue))
        let shared = read(file("all-projects"))
        if own == nil, shared == nil {
            let examples = SequenceExpander.examples()
            try? save(examples, project: project)
            return examples
        }
        return (own ?? []) + (shared ?? [])
    }

    public func save(_ sequences: [GitSequence], project: ProjectID) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(sequences.filter { $0.scope == .project }).write(to: file(project.rawValue), options: .atomic)
        try encoder.encode(sequences.filter { $0.scope == .allProjects }).write(to: file("all-projects"), options: .atomic)
    }

    private func read(_ url: URL) -> [GitSequence]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode([GitSequence].self, from: data)
    }
}
