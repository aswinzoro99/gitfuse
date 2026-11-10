import Foundation

/// What Prefill tells the model about the change: what each repository will commit (its staged diff), the submodule
/// commits a parent will record, the branch, and recent commit subjects (so the message follows the project's style).
/// Everything is read with read-only git commands through `GitRunner`, so it shows in the Command log.
public struct PrefillContext: Hashable, Sendable {
    public struct Repo: Hashable, Sendable {
        /// Root-relative path; "" for the parent.
        public var path: String
        public var name: String
        public var branch: String?
        /// The staged changes (`git diff --cached`), shortened per file and overall.
        public var diff: String
        /// The submodule commits this repository will record (`git diff HEAD --submodule=log -- <submodules>`).
        public var submoduleLog: String
        public var fileCount: Int
    }

    public var repos: [Repo]
    public var recentSubjects: [String]
    /// Some diff text was left out to stay within the size limit.
    public var isShortened: Bool
    /// The staged code was included; false = only file names and line counts (Project Settings).
    public var codeSent = true

    public var fileCount: Int { repos.map(\.fileCount).reduce(0, +) }
    public var isEmpty: Bool { repos.allSatisfy { $0.diff.isEmpty && $0.submoduleLog.isEmpty } }
}

public enum PrefillContextLoader {
    /// About 15k tokens of diff at most: plenty for a message, cheap and quick to send.
    public static let maximumDiffCharacters = 60_000
    public static let maximumFileCharacters = 8_000

    /// Files whose diff says nothing useful for a message (lock files, generated code): only their name is sent.
    static func isGeneratedOrLock(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent.lowercased()
        return name.hasSuffix(".lock") || name.hasSuffix("-lock.json") || name.hasSuffix("-lock.yaml") || name == "package-lock.json"
            || name.hasSuffix(".g.dart") || name.hasSuffix(".freezed.dart") || name.hasSuffix(".pbxproj") || name.hasSuffix(".min.js")
    }

    /// - Parameters:
    ///   - repositories: The repositories the commit includes (deepest first), root-relative.
    ///   - graph: To find each repository's submodules.
    ///   - includeCode: false = send each staged file's name, status and line counts instead of its diff.
    public static func load(repositories: [String], graph: RepoGraph, root: URL, rootName: String, runner: GitRunner,
                            includeCode: Bool = true, action: ActionContext) async -> PrefillContext {
        let reader = GitReader(runner: runner, root: root, action: action)
        var repos: [PrefillContext.Repo] = []
        var budget = maximumDiffCharacters
        var isShortened = false
        for path in repositories {
            let branch = await reader.text(path, ["branch", "--show-current"]).flatMap { $0.isEmpty ? nil : $0 }
            var diff = ""
            var fileCount = 0
            if !includeCode {
                let files = await stagedFileList(path, reader: reader)
                fileCount = files.count
                diff = files.map { "\($0)\n" }.joined()
            } else if let result = await reader.run(path, ["--literal-pathspecs", "diff", "--cached", "--ignore-submodules=all", "--find-renames"]
                                                + DiffLoader.formatOptions + ["--"]),
               result.succeeded {
                let files = splitByFile(result.stdoutText)
                fileCount = files.count
                for file in files {
                    var text = file.text
                    if isGeneratedOrLock(file.path) {
                        text = (file.text.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? "diff --git a/\(file.path)")
                            + "\n(generated or lock file changed; contents left out)\n"
                    } else if text.count > maximumFileCharacters {
                        text = String(text.prefix(maximumFileCharacters)) + "\n… (rest of this file's diff left out)\n"
                        isShortened = true
                    }
                    guard budget > 0 else {
                        isShortened = true
                        diff += "diff --git a/\(file.path) b/\(file.path)\n(left out: size limit)\n"
                        continue
                    }
                    if text.count > budget {
                        text = String(text.prefix(budget)) + "\n… (left out: size limit)\n"
                        isShortened = true
                    }
                    budget -= text.count
                    diff += text
                }
            }
            // The submodule commits this repository will record (already committed ones, with their subjects).
            var children: [String] = []
            for child in graph[path]?.children ?? [] {
                guard let node = graph[child], node.isInitialized else { continue }
                children.append(node.pathInParent)
            }
            var submoduleLog = ""
            if !children.isEmpty,
               let result = await reader.run(path, ["--literal-pathspecs", "diff", "HEAD", "--submodule=log", "--no-color", "--"] + children),
               result.succeeded {
                submoduleLog = result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            repos.append(PrefillContext.Repo(path: path, name: path.isEmpty ? rootName : path, branch: branch, diff: diff,
                                             submoduleLog: submoduleLog, fileCount: fileCount))
        }
        let subjects = (await reader.text("", ["log", "-n", "15", "--no-merges", "--no-show-signature", "--format=%s"]))?
            .split(separator: "\n").map(String.init) ?? []
        var context = PrefillContext(repos: repos, recentSubjects: subjects, isShortened: isShortened)
        context.codeSent = includeCode
        return context
    }

    /// "M  lib/src/payments_service.dart  (+3 −1)" per staged file, from `diff --cached --name-status -z` and
    /// `--numstat -z` (machine formats): what changed, without the code.
    static func stagedFileList(_ path: String, reader: GitReader) async -> [String] {
        let base = ["--literal-pathspecs", "diff", "--cached", "--ignore-submodules=all", "--no-color"]
        guard let names = await reader.run(path, base + ["--find-renames", "--name-status", "-z", "--"]), names.succeeded else { return [] }
        var counts: [String: (added: String, deleted: String)] = [:]
        if let numstat = await reader.run(path, base + ["--no-renames", "--numstat", "-z", "--"]), numstat.succeeded {
            for record in numstat.stdout.split(separator: 0) {
                let fields = record.split(separator: 0x09, maxSplits: 2, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
                if fields.count == 3 { counts[fields[2]] = (fields[0], fields[1]) }
            }
        }
        var lines: [String] = []
        var fields = names.stdout.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }[...]
        while let status = fields.popFirst(), !status.isEmpty {
            let isPair = status.hasPrefix("R") || status.hasPrefix("C")
            guard let first = fields.popFirst() else { break }
            let second = isPair ? fields.popFirst() : nil
            let file = second ?? first
            let label = isPair ? "\(first) → \(file)" : file
            let numbers = counts[file].map { $0.added == "-" ? "  (binary)" : "  (+\($0.added) −\($0.deleted))" } ?? ""
            lines.append("\(status.prefix(1))  \(label)\(numbers)")
        }
        return lines
    }

    /// A diff split at each `diff --git` line, with the file's path (new side).
    static func splitByFile(_ diff: String) -> [(path: String, text: String)] {
        var files: [(path: String, text: String)] = []
        for chunk in diff.components(separatedBy: "\ndiff --git ") {
            let text = chunk.hasPrefix("diff --git ") ? chunk : "diff --git " + chunk
            guard !chunk.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let header = text.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
            let path = header.components(separatedBy: " b/").last ?? header
            files.append((path, text.hasSuffix("\n") ? text : text + "\n"))
        }
        return files
    }
}

/// The instructions and the change, as sent to the model.
public enum CommitMessagePrompt {
    public static let systemInstruction = """
        You write git commit messages. The project is a parent repository with submodules; the same message is used \
        for the commit in every repository listed (submodules first, then the parent that records their new commits).

        Rules:
        - First line: a summary of the whole change in the imperative mood ("Add …", "Fix …"), at most 72 characters, \
        no period at the end.
        - Only if the change needs explaining: a blank line, then at most 3 short lines on what changed and why.
        - Follow the conventions of the recent commit messages (for example a ticket key taken from the branch name, or a \
        prefix like "feat:"). Never invent ticket numbers.
        - Describe the change, not the files: don't list file names or say "update files".
        - Reply with the message only: no quotes, no code fences, no explanation.
        """

    public static func userText(_ context: PrefillContext) -> String {
        var text = ""
        if let branch = context.repos.last?.branch ?? context.repos.first?.branch { text += "Branch: \(branch)\n\n" }
        if !context.recentSubjects.isEmpty {
            text += "Recent commit messages in this project (newest first):\n"
            text += context.recentSubjects.map { "- \($0)" }.joined(separator: "\n") + "\n\n"
        }
        text += "Repositories in this commit:\n"
        for repo in context.repos {
            text += "\n## \(repo.name)\(repo.path.isEmpty ? " (the parent)" : "")\(repo.branch.map { " · branch \($0)" } ?? "")\n"
            if !repo.diff.isEmpty { text += repo.diff }
            if !repo.submoduleLog.isEmpty { text += "Submodule commits it records:\n\(repo.submoduleLog)\n" }
            if repo.diff.isEmpty, repo.submoduleLog.isEmpty { text += "(records the new commits of its submodules above)\n" }
        }
        if !context.codeSent {
            text += "\n(Only the changed files' names and line counts are given, not their code: describe the change from those "
                + "and from the commit messages.)\n"
        }
        if context.isShortened { text += "\n(Some of the diff was left out to keep this short.)\n" }
        return text
    }

    /// The model's reply as a commit message: no code fences, quotes or "Commit message:" label; trimmed.
    public static func clean(_ reply: String) -> String {
        var lines = reply.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")
        if lines.first?.hasPrefix("```") == true { lines.removeFirst() }
        if lines.last?.hasPrefix("```") == true { lines.removeLast() }
        var message = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        for label in ["Commit message:", "commit message:", "Message:"] where message.hasPrefix(label) {
            message = String(message.dropFirst(label.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        for (open, close) in [("\"", "\""), ("“", "”"), ("'", "'"), ("`", "`")]
            where message.count > 1 && message.hasPrefix(open) && message.hasSuffix(close) && !message.dropFirst().dropLast().contains(close) {
            message = String(message.dropFirst().dropLast())
        }
        // Collapse runs of blank lines.
        while message.contains("\n\n\n") { message = message.replacingOccurrences(of: "\n\n\n", with: "\n\n") }
        return message.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
