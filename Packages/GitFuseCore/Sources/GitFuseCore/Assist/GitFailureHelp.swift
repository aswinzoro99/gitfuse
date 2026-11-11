import Foundation

/// Plain-words help for a failed git command: what happened, why, and what to do in GitFuse.
public struct GitFailureHelp: Hashable, Sendable {
    public var title: String
    public var explanation: String
    public var fix: String

    public init(title: String, explanation: String, fix: String) {
        self.title = title
        self.explanation = explanation
        self.fix = fix
    }
}

/// The failures git users hit most, recognised from what git printed. Matching git's message only picks which help to
/// show; nothing GitFuse does depends on it (decisions always use machine formats, CLAUDE.md rule 4). Unknown failures
/// return nil, and the owner can ask Gemini instead (`GitFailurePrompt`).
public enum GitFailureCatalog {
    struct Entry: Sendable {
        /// Any of these in the output (case-insensitive) picks the entry; the first matching entry wins.
        var phrases: [String]
        /// Only for these subcommands (nil = any).
        var commands: Set<String>?
        var help: GitFailureHelp
    }

    /// The subcommand of git's arguments (`git -C libs/core -c x=y push` → "push").
    public static func subcommand(of arguments: [String]) -> String? {
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            if argument == "-C" || argument == "-c" || argument == "--git-dir" || argument == "--work-tree" {
                index += 2
            } else if argument.hasPrefix("-") {
                index += 1
            } else {
                return argument
            }
        }
        return nil
    }

    /// - Parameters:
    ///   - arguments: git's arguments (without "git").
    ///   - output: What git printed (stderr, then stdout).
    public static func help(arguments: [String], output: String) -> GitFailureHelp? {
        let command = subcommand(of: arguments)
        let text = output.lowercased()
        for entry in entries where entry.commands.map({ command.map($0.contains) ?? false }) ?? true {
            if entry.phrases.contains(where: { text.contains($0.lowercased()) }) { return entry.help }
        }
        return nil
    }

    static let entries: [Entry] = [
        Entry(phrases: ["pre-receive hook declined", "protected branch", "GH006", "hook declined", "[remote rejected]"], commands: ["push"],
              help: GitFailureHelp(
                title: "The remote refused the push",
                explanation: "The server has rules for this branch: it may be protected (changes go through a pull request), or a check on the server failed. The remote's own message above says which.",
                fix: "Push to a new branch instead (New Branch…, then Push) and open a pull request on the website.")),
        Entry(phrases: ["GH001", "exceeds GitHub's file size limit", "Large files detected", "HTTP 413", "file size limit"], commands: ["push"],
              help: GitFailureHelp(
                title: "A file is too large for the remote",
                explanation: "Most hosts reject files over 100 MB. The file is inside a commit, so deleting it in a new commit isn't enough.",
                fix: "Remove the file from the commits that aren't pushed yet (Undo Commit on them, unstage the file, commit again), then push.")),
        Entry(phrases: ["[rejected]", "(fetch first)", "non-fast-forward", "Updates were rejected because"], commands: ["push"],
              help: GitFailureHelp(
                title: "The remote has commits you don't have",
                explanation: "Someone pushed to this branch after your last pull. git refuses to push because the remote would lose their commits.",
                fix: "Pull (⇧⌘P) to bring their commits in, then Push again. GitFuse never force-pushes.")),
        Entry(phrases: ["Permission denied (publickey)", "Authentication failed", "could not read Username", "could not read Password",
                        "terminal prompts disabled", "Invalid username or password", "HTTP Basic: Access denied",
                        "The requested URL returned error: 401", "The requested URL returned error: 403"],
              commands: nil,
              help: GitFailureHelp(
                title: "git couldn't log in to the remote",
                explanation: "GitFuse uses the same login as git in Terminal (your SSH key or saved credentials), and it can't type a password for you.",
                fix: "Run the same command once in GitFuse's Terminal, where git can ask for your password or passphrase. For SSH, `ssh -T git@<host>` checks the key. Then try again here.")),
        Entry(phrases: ["Repository not found", "does not appear to be a git repository"], commands: nil,
              help: GitFailureHelp(
                title: "The remote can't be found, or you have no access to it",
                explanation: "The remote's address is wrong, the repository was moved or deleted, or your account can't see it.",
                fix: "Check the address with `git remote -v` in the Terminal, and that your account can open the repository on the website.")),
        Entry(phrases: ["Could not resolve host", "Connection timed out", "Operation timed out", "Network is unreachable",
                        "Connection refused", "Connection reset", "Could not connect to server"],
              commands: nil,
              help: GitFailureHelp(
                title: "Couldn't reach the remote",
                explanation: "The network, a VPN or the server itself didn't answer.",
                fix: "Check the network or VPN, then try again.")),
        Entry(phrases: ["SSL certificate problem", "server certificate verification failed"], commands: nil,
              help: GitFailureHelp(
                title: "The remote's certificate wasn't trusted",
                explanation: "Common behind a company proxy that replaces certificates.",
                fix: "Ask whoever runs the network for the certificate to trust. Don't turn certificate checks off.")),
        Entry(phrases: ["index.lock", "Another git process seems to be running"], commands: nil,
              help: GitFailureHelp(
                title: "Another git command is using this repository",
                explanation: "git keeps a lock file (.git/index.lock) while it works. Another app (VS Code, Android Studio, a terminal) is running git here, or a git that crashed left the file behind.",
                fix: "Wait a moment and try again. If no other git is running, delete the lock file the message names.")),
        Entry(phrases: ["untracked working tree files would be overwritten"], commands: nil,
              help: GitFailureHelp(
                title: "New files you haven't committed are in the way",
                explanation: "The commits coming in add files with the same names as files you created.",
                fix: "Move, delete or commit those files, then try again.")),
        Entry(phrases: ["Your local changes to the following files would be overwritten", "would be overwritten by",
                        "You have unstaged changes", "cannot pull with rebase", "Please commit or stash them",
                        "Your index contains uncommitted changes"],
              commands: nil,
              help: GitFailureHelp(
                title: "Your uncommitted changes are in the way",
                explanation: "git won't replace files you've changed but not committed.",
                fix: "Commit them, or put them aside with Stash… (⌥⌘S), then try again.")),
        Entry(phrases: ["CONFLICT (", "Automatic merge failed", "could not apply", "Resolve all conflicts manually",
                        "fix conflicts and then commit"],
              commands: nil,
              help: GitFailureHelp(
                title: "Both sides changed the same lines",
                explanation: "git stopped so you can choose what the lines should be.",
                fix: "Open Changes: conflicted files are at the top. Pick a side or edit each one, then Continue. Abort puts everything back as it was.")),
        Entry(phrases: ["divergent branches", "Need to specify how to reconcile", "Not possible to fast-forward"], commands: nil,
              help: GitFailureHelp(
                title: "Your branch and the remote both have new commits",
                explanation: "git can't simply move your branch forward: the two have to be combined.",
                fix: "Use Pull: it shows how it combines them (merge or rebase) before anything runs.")),
        Entry(phrases: ["You are not currently on a branch", "HEAD detached"], commands: nil,
              help: GitFailureHelp(
                title: "No branch is checked out",
                explanation: "This repository is on a detached HEAD (normal after `git submodule update`), so there's no branch to push or pull.",
                fix: "Checkout a branch first (Branches and Tags…, ⌥⌘B).")),
        Entry(phrases: ["has no upstream branch", "There is no tracking information", "no upstream configured"], commands: nil,
              help: GitFailureHelp(
                title: "This branch isn't linked to a remote branch yet",
                explanation: "git doesn't know where to push it or what to pull into it.",
                fix: "Push it once to create it on the remote (Push… does this), or set Tracked Branch from the branch's menu.")),
        Entry(phrases: ["refusing to merge unrelated histories"], commands: nil,
              help: GitFailureHelp(
                title: "The two branches have nothing in common",
                explanation: "They don't share a first commit, which usually means the wrong remote or branch.",
                fix: "Check the remote and branch names. Only combine them if you really mean to.")),
        Entry(phrases: ["nothing to commit", "no changes added to commit"], commands: ["commit"],
              help: GitFailureHelp(
                title: "There's nothing staged to commit",
                explanation: "A commit takes the staged files, and none are staged.",
                fix: "Check the files you want in Changes (their checkboxes), then commit.")),
        Entry(phrases: ["Please tell me who you are", "Author identity unknown", "unable to auto-detect email address"], commands: nil,
              help: GitFailureHelp(
                title: "git doesn't know your name and email yet",
                explanation: "Every commit records who made it.",
                fix: "Set them once in the Terminal: `git config --global user.name \"Your Name\"` and `git config --global user.email you@example.com`.")),
        Entry(phrases: ["not our ref", "did not contain", "unadvertised object"], commands: nil,
              help: GitFailureHelp(
                title: "A submodule commit was never pushed",
                explanation: "The parent uses a commit of a submodule that isn't on that submodule's remote: whoever made it pushed the parent but not the submodule.",
                fix: "Ask them to push that submodule (GitFuse always pushes submodules first). Until then, that submodule can't be updated to it.")),
        Entry(phrases: ["transport 'file' not allowed"], commands: nil,
              help: GitFailureHelp(
                title: "git blocked a submodule stored in a local folder",
                explanation: "Since git 2.38, submodules whose address is a folder on this Mac are off by default, for safety.",
                fix: "If you trust that folder: `git config --global protocol.file.allow always` in the Terminal.")),
        Entry(phrases: ["dubious ownership", "safe.directory"], commands: nil,
              help: GitFailureHelp(
                title: "git doesn't trust who owns this folder",
                explanation: "The folder belongs to another user account, so git won't run its settings.",
                fix: "If it's your folder, run the `git config --global --add safe.directory …` command the message shows, in the Terminal.")),
        Entry(phrases: ["cannot lock ref", "unable to update local ref", "some local refs could not be updated"], commands: nil,
              help: GitFailureHelp(
                title: "A branch name clashes with an old one",
                explanation: "Usually a remote branch was deleted or renamed (for example `feature` and `feature/login` can't both exist).",
                fix: "Run `git fetch --prune` in the Terminal to drop branches the remote deleted, then try again.")),
        Entry(phrases: ["did not match any file(s) known to git", "unknown revision", "invalid reference"], commands: nil,
              help: GitFailureHelp(
                title: "git doesn't know that name",
                explanation: "The branch, tag or file doesn't exist here.",
                fix: "Check the spelling, or Fetch first if a teammate just pushed it.")),
        Entry(phrases: ["already exists"], commands: ["branch", "checkout", "switch", "tag", "worktree"],
              help: GitFailureHelp(
                title: "That name is already taken",
                explanation: "A branch or tag with that name exists already.",
                fix: "Pick another name, or Checkout the existing branch.")),
        Entry(phrases: ["not a git repository"], commands: nil,
              help: GitFailureHelp(
                title: "This folder isn't a git repository",
                explanation: "For a submodule, it means it was never initialized on this Mac.",
                fix: "Initialize Submodules from the Repository menu.")),
    ]
}

/// "Ask Gemini" for a failure the catalog doesn't know. Sends the command and what git printed (passwords and tokens
/// in addresses masked), never code.
public enum GitFailurePrompt {
    public static let systemInstruction = """
        You help a developer who is learning git understand why a git command failed. They use GitFuse, a Mac git \
        client that shows every git command it runs; it has Pull, Push, Fetch, Stash, Branches and Tags, Update \
        Submodules, Undo, and a built-in Terminal.

        Reply in plain words, at most 120 words, in three short parts: what happened, why, what to do. Prefer GitFuse's \
        buttons; when a git command is needed, put it on its own line in backticks.
        Never suggest commands that throw work away (reset --hard, push --force, clean -fd, checkout -- .) unless \
        nothing else works, and then say exactly what would be lost.
        Use only what the message says. If it isn't clear, say so.
        """

    /// What's sent: the command line and git's output, at most 4,000 characters, credentials masked.
    public static func userText(arguments: [String], output: String) -> String {
        let command = masked(ShellQuoting.commandLine(executable: "git", arguments: arguments))
        var printed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if printed.count > 4_000 { printed = String(printed.prefix(2_000)) + "\n…\n" + String(printed.suffix(2_000)) }
        return "Command:\n\(command)\n\nWhat git printed:\n\(masked(printed))"
    }

    /// Passwords and tokens in addresses (`https://user:token@host` → `https://***@host`) and known key patterns.
    public static func masked(_ text: String) -> String {
        var result = text.replacing(#/([A-Za-z][A-Za-z0-9+.\-]*://)[^/\s@]+@/#) { "\($0.output.1)***@" }
        for pattern in SecretScanner.patterns {
            guard let regex = try? Regex(pattern.regex) else { continue }
            result = result.replacing(regex, with: "***")
        }
        return result
    }
}
