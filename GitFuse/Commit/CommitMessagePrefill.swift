import Foundation
import GitFuseCore
import SwiftUI

/// "Prefill" in the commit box (and Repository › Prefill Commit Message): Gemini writes a message from what will be
/// committed, for the owner to edit before committing.
///
/// 1. Reads, with read-only git commands logged under "Prefill commit message", each included repository's staged diff,
///    the submodule commits the parents will record, the branch and recent commit subjects (`PrefillContextLoader`).
/// 2. Sends that to Gemini with the key from the Keychain (`GeminiClient`, model from Settings › Prefill).
/// 3. Puts the reply in the box. What the owner had typed is kept for Undo, and "What was sent" shows the request.
extension ProjectSession {
    /// Whether Prefill has something to work from: at least one repository with checked changes.
    var canPrefillCommitMessage: Bool { !commitCandidates.isEmpty || isPrefilling }

    /// Starts Prefill, or stops it when it's running.
    func prefillCommitMessage() {
        if let task = prefillTask {
            task.cancel()
            prefillTask = nil
            isPrefilling = false
            showCommitBoxNote("Prefill stopped.")
            return
        }
        guard let key = APIKeyStore.read() else {
            prefillNeedsKey = true
            return
        }
        guard let runner = appModelRunner, let graph, !commitCandidates.isEmpty else { return }
        let repositories = commitCandidates
        let includeCode = settings.prefillSendsCode ?? true
        let model = UserDefaults.standard.string(forKey: PreferenceKey.geminiModel) ?? GeminiClient.defaultModel
        prefillNeedsKey = false
        commitBoxNote = nil
        isPrefilling = true
        prefillTask = Task {
            defer {
                isPrefilling = false
                prefillTask = nil
            }
            let context = await PrefillContextLoader.load(
                repositories: repositories, graph: graph, root: root, rootName: name, runner: runner, includeCode: includeCode,
                action: ActionContext(ActionInfo(title: "Prefill commit message"), recorder: log))
            guard !Task.isCancelled else { return }
            guard !context.isEmpty else {
                showCommitBoxNote("Nothing staged to describe yet.")
                return
            }
            let user = CommitMessagePrompt.userText(context)
            do throws(GeminiError) {
                let reply = try await GeminiClient(apiKey: key, model: model)
                    .generate(system: CommitMessagePrompt.systemInstruction, user: user)
                guard !Task.isCancelled else { return }
                let message = CommitMessagePrompt.clean(reply)
                guard !message.isEmpty else {
                    showCommitBoxNote(GeminiError.emptyResponse(reason: nil).explanation)
                    return
                }
                let previous = commitMessage
                commitMessage = message
                prefillResult = PrefillResult(model: model, system: CommitMessagePrompt.systemInstruction, user: user, message: message,
                                              previousMessage: previous, fileCount: context.fileCount, repositoryCount: context.repos.count,
                                              isShortened: context.isShortened, codeSent: context.codeSent)
            } catch {
                if error != .cancelled { showCommitBoxNote(error.explanation) }
            }
        }
    }

    /// Puts back what was in the box before Prefill.
    func undoPrefill() {
        guard let result = prefillResult else { return }
        commitMessage = result.previousMessage
        prefillResult = nil
    }

    /// A short note under the commit box, cleared after a few seconds.
    func showCommitBoxNote(_ note: String) {
        commitBoxNote = note
        Task {
            try? await Task.sleep(for: .seconds(6))
            if commitBoxNote == note { commitBoxNote = nil }
        }
    }
}

/// One Prefill: what was sent and what came back.
struct PrefillResult: Identifiable, Hashable {
    let id = UUID()
    let date = Date.now
    var model: String
    var system: String
    var user: String
    var message: String
    var previousMessage: String
    var fileCount: Int
    var repositoryCount: Int
    var isShortened: Bool
    /// false: only file names, line counts and commit messages were sent (Project Settings).
    var codeSent = true

    var summary: String {
        "\(fileCount) file\(fileCount == 1 ? "" : "s") in \(repositoryCount) repo\(repositoryCount == 1 ? "" : "s")"
    }
}

/// "What was sent": the request exactly as Gemini got it (the key is in a header and never shown).
struct PrefillSentSheet: View {
    let result: PrefillResult
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("What Prefill sent to Gemini").font(.headline)
                Text("POST \(GeminiClient.endpoint(model: result.model).absoluteString) · \(result.date.formatted(date: .omitted, time: .shortened)) · \(result.summary)\(result.isShortened ? " (shortened)" : "") · \((result.system.count + result.user.count) / 1000)k characters")
                    .font(.subheadline.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                Text("Your API key went in the x-goog-api-key header; it isn't shown here or in the Command log.")
                    .font(.subheadline).foregroundStyle(.secondary)
                Label(result.codeSent ? "Code was sent (the staged diff). Turn this off per project in Project Settings."
                      : "No code was sent: only file names, line counts and commit messages (Project Settings).",
                      systemImage: result.codeSent ? "doc.text" : "lock.doc")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            .padding(16)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    block("Instructions (systemInstruction)", result.system)
                    block("The change (contents)", result.user)
                    block("Gemini's reply, as put in the box", result.message)
                }
                .padding(16)
            }
            Divider()
            HStack {
                Spacer()
                Button {
                    Pasteboard.copy("# Instructions\n\(result.system)\n\n# The change\n\(result.user)")
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
                Button("Close", action: close).keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 760, height: 620)
    }

    private func block(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            Text(text)
                .font(.subheadline.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05)))
        }
    }
}
