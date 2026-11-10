import GitFuseCore
import SwiftUI

/// Asking Gemini outside Prefill: only on a click, with the key from the Keychain and the model from Settings ›
/// Prefill. What's sent is always shown before the click (no code: error text or commit messages). Like Prefill, the
/// Keychain is read only when asking, never while drawing.
enum GeminiAsk {
    /// What went wrong, in the owner's words.
    struct Failure: Error {
        var message: String
    }

    static func ask(system: String, user: String) async -> Result<String, Failure> {
        guard let key = APIKeyStore.read() else {
            return .failure(Failure(message: "No Gemini API key is saved. Add one in Settings › Prefill (it stays in your Keychain)."))
        }
        let model = UserDefaults.standard.string(forKey: PreferenceKey.geminiModel) ?? GeminiClient.defaultModel
        do throws(GeminiError) {
            let reply = try await GeminiClient(apiKey: key, model: model).generate(system: system, user: user)
            let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? .failure(Failure(message: GeminiError.emptyResponse(reason: nil).explanation)) : .success(text)
        } catch {
            return .failure(Failure(message: error.explanation.replacingOccurrences(of: "write a message", with: "answer")))
        }
    }
}

/// A Gemini answer in progress or done.
private enum AskState: Equatable {
    case idle
    case asking
    case answered(String)
    case failed(String)
}

/// Markdown from the model (bold, `code`, bullets) as text.
private struct AnswerText: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(text.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                if !line.trimmingCharacters(in: .whitespaces).isEmpty {
                    Text((try? AttributedString(markdown: line, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
                         ?? AttributedString(line))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .textSelection(.enabled)
    }
}

/// "What will be sent": the request's text, exactly.
private struct SentText: View {
    let label: String
    let text: String
    @State private var isExpanded = false

    var body: some View {
        DisclosureGroup(label, isExpanded: $isExpanded) {
            ScrollView {
                Text(text)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 160)
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05)))
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }
}

// MARK: - Why did this fail?

/// Next to a failed command's output: plain-words help from GitFuse's catalog, or (for a message it doesn't know) an
/// answer from Gemini that sees only the command and git's message.
struct FailureHelpButton: View {
    let arguments: [String]
    let output: String
    @State private var isShown = false

    var body: some View {
        Button {
            isShown.toggle()
        } label: {
            Label("Why did this fail?", systemImage: "questionmark.circle")
        }
        .buttonStyle(.link)
        .font(.subheadline)
        .popover(isPresented: $isShown, arrowEdge: .bottom) {
            FailureHelpView(arguments: arguments, output: output)
        }
        #if DEBUG
        // GITFUSE_DEBUG_FAILURE_HELP=1: opens the first help popover that appears.
        .task {
            guard ProcessInfo.processInfo.environment["GITFUSE_DEBUG_FAILURE_HELP"] != nil else { return }
            try? await Task.sleep(for: .seconds(1))
            isShown = true
        }
        #endif
    }
}

struct FailureHelpView: View {
    let arguments: [String]
    let output: String
    @State private var state: AskState = .idle

    var body: some View {
        let help = GitFailureCatalog.help(arguments: arguments, output: output)
        let request = GitFailurePrompt.userText(arguments: arguments, output: output)
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if let help {
                    Text(help.title).font(.headline)
                    Text(help.explanation).fixedSize(horizontal: false, vertical: true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("What to do").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                        Text(LocalizedStringKey(help.fix)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                } else {
                    Text("GitFuse doesn't recognise this message").font(.headline)
                    Text("git's own words are in the output. Gemini can explain them: it gets only the command and that message.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Divider()
                switch state {
                case .idle:
                    Button(help == nil ? "Ask Gemini" : "Ask Gemini Instead") { ask(request) }
                case .asking:
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Asking Gemini…").foregroundStyle(.secondary)
                    }
                case .answered(let answer):
                    Label("Gemini", systemImage: "sparkles").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    AnswerText(text: answer)
                    Text("Check anything it suggests before running it: GitFuse shows a plan card first.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                case .failed(let message):
                    Text(message).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
                SentText(label: state == .idle ? "What Gemini would get" : "What Gemini got", text: request)
            }
            .padding(16)
            .frame(width: 440, alignment: .leading)
        }
        .frame(maxHeight: 520)
    }

    private func ask(_ request: String) {
        state = .asking
        Task {
            switch await GeminiAsk.ask(system: GitFailurePrompt.systemInstruction, user: request) {
            case .success(let answer): state = .answered(answer)
            case .failure(let failure): state = .failed(failure.message)
            }
        }
    }
}

// MARK: - Summarize

/// "Summarize": what a set of commits changes, in a few bullets from their messages (never their code).
struct SummarizeButton: View {
    let groups: [CommitDigestGroup]
    @State private var isShown = false

    var body: some View {
        Button {
            isShown.toggle()
        } label: {
            Label("Summarize", systemImage: "sparkles")
        }
        .help("Gemini summarizes these commits from their messages (no code is sent). Shows what it gets before asking.")
        .disabled(groups.allSatisfy(\.commits.isEmpty))
        .popover(isPresented: $isShown, arrowEdge: .bottom) {
            SummaryView(groups: groups)
        }
    }
}

private struct SummaryView: View {
    let groups: [CommitDigestGroup]
    @State private var state: AskState = .idle

    var body: some View {
        let request = CommitDigestPrompt.userText(groups)
        let total = groups.map(\.total).reduce(0, +)
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("\(total) commit\(total == 1 ? "" : "s")\(groups.count > 1 ? " in \(groups.count) repos" : "")")
                    .font(.headline)
                switch state {
                case .idle:
                    Text("Gemini reads the commit messages and authors below (no code) and writes a short summary.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Summarize with Gemini") { ask(request) }
                case .asking:
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Reading \(total) commit messages…").foregroundStyle(.secondary)
                    }
                case .answered(let answer):
                    AnswerText(text: answer)
                    HStack {
                        Text("From the commit messages only: open a commit to see what it really changes.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Copy") { Pasteboard.copy(answer) }
                            .buttonStyle(.link)
                    }
                case .failed(let message):
                    Text(message).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
                SentText(label: state == .idle ? "What Gemini would get" : "What Gemini got", text: request)
            }
            .padding(16)
            .frame(width: 460, alignment: .leading)
        }
        .frame(maxHeight: 560)
    }

    private func ask(_ request: String) {
        state = .asking
        Task {
            switch await GeminiAsk.ask(system: CommitDigestPrompt.systemInstruction, user: request) {
            case .success(let answer): state = .answered(answer)
            case .failure(let failure): state = .failed(failure.message)
            }
        }
    }
}
