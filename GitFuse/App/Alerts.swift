import AppKit
import GitFuseCore

/// Native alerts for opening projects. Shown as a sheet on the key window when there is one.
@MainActor
enum Alerts {
    enum SuperprojectChoice {
        case openSuperproject, openSubmodule, cancel
    }

    @discardableResult
    static func show(_ alert: NSAlert) async -> NSApplication.ModalResponse {
        if let window = NSApp.keyWindow ?? NSApp.mainWindow, window.isVisible, window.attachedSheet == nil {
            return await alert.beginSheetModal(for: window)
        }
        return alert.runModal()
    }

    /// A git command failed: what GitFuse tried, and git's own message. Both are shortened so a command with
    /// hundreds of paths can't grow the alert past the screen; the Command log has them in full.
    static func showGitError(title: String, error: GitCommandError) async {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        let message = error.message(limit: 800)
        if error.commandLine.isEmpty {
            alert.informativeText = message.text
        } else {
            let command = error.commandLine(limit: 240)
            var text = "git said: \(message.text)\n\n$ \(command.text)"
            if command.isShortened || message.isShortened { text += "\n\nThe full command and output are in the Command log." }
            alert.informativeText = text
        }
        await show(alert)
    }

    static func askAboutSuperproject(assessment: RepoAssessment, outermost: URL) async -> SuperprojectChoice {
        let alert = NSAlert()
        let parentName = outermost.lastPathComponent
        alert.messageText = "“\(assessment.name)” is a submodule of “\(parentName)”"
        let chain = assessment.superprojects.count > 1
            ? " (through \(assessment.superprojects.dropLast().map(\.lastPathComponent).joined(separator: " → ")))" : ""
        alert.informativeText = """
            GitFuse works best from the top-level project\(chain): you see changes across all its submodules together \
            and commits and pushes happen in the right order.
            """
        alert.addButton(withTitle: "Open “\(parentName)”")
        alert.addButton(withTitle: "Open “\(assessment.name)” Alone")
        alert.addButton(withTitle: "Cancel")
        return switch await show(alert) {
        case .alertFirstButtonReturn: .openSuperproject
        case .alertSecondButtonReturn: .openSubmodule
        default: .cancel
        }
    }

    /// Explains why a folder can't be opened, with a fix where there is one.
    static func showOpenFailed(_ error: RepoOpenError) async {
        let alert = NSAlert()
        alert.alertStyle = .warning
        var secondButtonAction: (() -> Void)?
        let name = URL(filePath: error.path).lastPathComponent
        let path = FilePaths.abbreviatingHome(error.path)
        switch error {
        case .notFound:
            alert.messageText = "Folder not found"
            alert.informativeText = "\(path) doesn't exist anymore. It may have been moved, renamed or be on a disconnected drive."
        case .notAFolder:
            alert.messageText = "“\(name)” is a file, not a folder"
            alert.informativeText = "Choose the folder of a repository (the one that contains .git)."
        case .permissionDenied:
            alert.messageText = "GitFuse can't read “\(name)”"
            alert.informativeText = """
                macOS privacy settings or the folder's permissions block access to \(path). If it's in Desktop, \
                Documents, Downloads or on an external drive, allow GitFuse under System Settings › Privacy & Security › \
                Files and Folders, then try again.
                """
            alert.addButton(withTitle: "OK")
            alert.addButton(withTitle: "Open Privacy Settings")
            secondButtonAction = {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders") {
                    NSWorkspace.shared.open(url)
                }
            }
        case .notARepository(_, let gitMessage):
            alert.messageText = "“\(name)” isn't a Git repository"
            alert.informativeText = "Choose the folder that contains the .git folder.\n\ngit said: \(gitMessage.trimmed)"
        case .bareRepository:
            alert.messageText = "“\(name)” is a bare repository"
            alert.informativeText = "A bare repository has no working files to show. Open a clone of it instead."
        case .ownedByAnotherUser(let folder, let gitMessage):
            let command = "git config --global --add safe.directory \(ShellQuoting.quote(folder))"
            alert.messageText = "git won't open “\(name)”"
            alert.informativeText = """
                The folder belongs to another user account, so git treats it as unsafe. GitFuse doesn't change your \
                git settings. If you trust this folder, run this in Terminal:

                \(command)

                git said: \(gitMessage.trimmed)
                """
            alert.addButton(withTitle: "OK")
            alert.addButton(withTitle: "Copy Command")
            secondButtonAction = { Pasteboard.copy(command) }
        case .gitFailed(_, let gitMessage):
            alert.messageText = "GitFuse couldn't open “\(name)”"
            alert.informativeText = "git said: \(gitMessage.trimmed)"
        }
        if await show(alert) == .alertSecondButtonReturn { secondButtonAction?() }
    }

    static func gitUnavailable(_ state: GitState) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "GitFuse needs git first"
        if case .failed(let error) = state {
            alert.informativeText = GitProblemText(error).detail + "\n\nFix it in the Welcome window, then try again."
        } else {
            alert.informativeText = "GitFuse is still looking for git. Try again in a moment."
        }
        return alert
    }
}

enum Pasteboard {
    @MainActor
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// User-facing words for git problems.
struct GitProblemText {
    var title: String
    var detail: String

    init(_ error: GitLocatorError) {
        switch error {
        case .notFound(let path):
            title = "git not found"
            detail = "There is no git on your login shell's PATH (\(path)). Install the Command Line Tools or Homebrew git, or choose a git binary."
        case .commandLineToolsMissing:
            title = "git not installed"
            detail = "/usr/bin/git needs Apple's Command Line Tools, which aren't installed. Install them, or choose another git."
        case .overrideNotExecutable(let path):
            title = "Chosen git not found"
            detail = "\(path) doesn't exist or can't be run. Choose another git, or use the one on your PATH."
        case .versionUnreadable(let path, let output):
            title = "git didn't answer"
            detail = "\(path) --version printed: \(output.trimmed.isEmpty ? "nothing" : output.trimmed)"
        case .tooOld(let path, let version, _, let minimum):
            title = "git \(version) is too old"
            detail = "GitFuse needs git \(minimum) or newer; \(path) is \(version). Update it (e.g. brew install git) or choose a newer git."
        }
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
