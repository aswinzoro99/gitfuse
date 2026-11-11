import GitFuseCore
import ServiceManagement
import SwiftUI

/// The Settings window (⌘,). Everything is stored on this Mac (UserDefaults, the Gemini key in the Keychain), never
/// in a repository. Every tab is a grouped form like System Settings: labels on the left, controls on the right,
/// explanations under each section.
struct SettingsView: View {
    @AppStorage(PreferenceKey.settingsTab) private var tab = "general"

    var body: some View {
        TabView(selection: $tab) {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag("general")
            GitSettings()
                .tabItem { Label("Git", systemImage: "terminal") }
                .tag("git")
            SyncSettings()
                .tabItem { Label("Sync", systemImage: "arrow.triangle.2.circlepath") }
                .tag("sync")
            SafetySettings()
                .tabItem { Label("Safety", systemImage: "checkmark.shield") }
                .tag("safety")
            PrefillSettings()
                .tabItem { Label("Prefill", systemImage: "wand.and.stars") }
                .tag("prefill")
        }
        .frame(width: 560)
    }
}

/// One tab's form: grouped, sized to its content (no empty space, no scrolling).
private struct SettingsForm<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        Form { content }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The grey explanation under a section, wrapping instead of being cut off.
private struct SectionNote: View {
    let text: String
    var tint: Color = .secondary

    init(_ text: String, tint: Color = .secondary) {
        self.text = text
        self.tint = tint
    }

    var body: some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(tint)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct GeneralSettings: View {
    @AppStorage(PreferenceKey.appearance) private var appearance: AppearancePreference = .auto
    @AppStorage(PreferenceKey.showWelcomeOnLaunch) private var showWelcomeOnLaunch = true
    @AppStorage(PreferenceKey.showInMenuBar) private var showInMenuBar = true
    @AppStorage(PreferenceKey.externalTerminal) private var externalTerminal = "com.apple.Terminal"
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        SettingsForm {
            Section {
                Picker("Appearance", selection: $appearance) {
                    ForEach(AppearancePreference.allCases) { Text($0.title).tag($0) }
                }
                .onChange(of: appearance) { appearance.apply() }
                Toggle("Show the Welcome window when GitFuse opens", isOn: $showWelcomeOnLaunch)
                Toggle("Show GitFuse in the menu bar", isOn: $showInMenuBar)
                Toggle("Open GitFuse at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in
                        do {
                            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                            loginError = nil
                        } catch {
                            loginError = "macOS didn't allow it: \(error.localizedDescription)"
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
            } footer: {
                if let loginError { SectionNote(loginError, tint: .red) }
            }
            Section {
                Picker("Open in Terminal uses", selection: $externalTerminal) {
                    ForEach(ExternalTerminal.installed) { Text($0.name).tag($0.bundleIdentifier) }
                }
            } footer: {
                SectionNote("Repository › Open in Terminal (⌥⌘T) opens the selected repository in this app. The built-in Terminal (⌃`) is separate. Settings live on this Mac only; GitFuse never writes settings into your repositories.")
            }
        }
    }
}

private struct GitSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        SettingsForm {
            Section {
                switch model.gitState {
                case .locating:
                    LabeledContent("git") { ProgressView().controlSize(.small) }
                case .ready(let runner):
                    LabeledContent("git") {
                        Text(runner.installation.executable.path).font(.body.monospaced()).textSelection(.enabled)
                    }
                    LabeledContent("Version", value: runner.installation.versionText)
                    LabeledContent("Chosen", value: runner.installation.isOverride ? "By you" : "From your login shell's PATH")
                case .failed(let error):
                    LabeledContent("git") { Text(error.localizedDescription).foregroundStyle(.red) }
                }
                LabeledContent("Change") {
                    HStack {
                        Button("Choose Another git…") { model.chooseGitBinary() }
                        Button("Use the Default") { model.useDefaultGit() }
                    }
                }
            } footer: {
                SectionNote("GitFuse runs this git binary for every command, with your login shell's environment, so hooks, git-lfs and your SSH setup work as in Terminal. New commands use the change right away.")
            }
        }
    }
}

private struct SyncSettings: View {
    @AppStorage(PreferenceKey.autoFetchEnabled) private var autoFetchEnabled = true
    @AppStorage(PreferenceKey.autoFetchMinutes) private var autoFetchMinutes = 15

    var body: some View {
        SettingsForm {
            Section {
                Toggle("Fetch open projects automatically", isOn: $autoFetchEnabled)
                Picker("Every", selection: $autoFetchMinutes) {
                    ForEach([5, 15, 30, 60], id: \.self) { Text("\($0) minutes").tag($0) }
                }
                .disabled(!autoFetchEnabled)
            } footer: {
                SectionNote("Fetch only downloads: it never changes your branches or files. It's skipped in Low Power Mode and while a commit, pull, push or sequence is running.")
            }
            Section {
                LabeledContent("Pull", value: "Fast-forward only")
            } footer: {
                SectionNote("A branch that has diverged from its remote is combined through Branches (merge or rebase), with a plan card first.")
            }
        }
    }
}

private struct SafetySettings: View {
    @AppStorage(PreferenceKey.reviewBeforePush) private var reviewBeforePush = true
    @AppStorage(PreferenceKey.planCardsForSimpleActions) private var planCardsForSimpleActions = false

    var body: some View {
        SettingsForm {
            Section {
                Toggle("Show a plan card for simple actions too", isOn: $planCardsForSimpleActions)
            } header: {
                Text("Plan cards")
            } footer: {
                SectionNote("Checkout, new branch, rename, tracked branch and new tag normally run straight away and show the command with Undo. Commits, merges, rebases, pushes, deletes and anything across several repositories always show a plan card first.")
            }
            Section("Pushing") {
                Toggle("Review the changes before every push", isOn: $reviewBeforePush)
                LabeledContent("Checks before pushing", value: "Secret scan · warn over 5 MB · block over 100 MB")
            }
            Section {
                LabeledContent("Undo points") {
                    Text("refs/gitfuse/snapshots/<time>").font(.body.monospaced()).textSelection(.enabled)
                }
            } header: {
                Text("Undo")
            } footer: {
                SectionNote("Commits, pulls, merges, rebases and cherry-picks save an undo point first. Undo is offered until you push, as a plan with the exact commands. Destructive commands (reset --hard, branch -D, discarding changes) always need an extra confirmation.")
            }
        }
    }
}

/// Prefill's Gemini key (Keychain) and model, and exactly what it sends.
private struct PrefillSettings: View {
    @AppStorage(PreferenceKey.geminiModel) private var model = GeminiClient.defaultModel
    @State private var keyDraft = ""
    @State private var hasKey = APIKeyStore.hasKey
    @State private var models: [String] = []
    @State private var check: String?
    @State private var checkFailed = false
    @State private var isChecking = false

    var body: some View {
        SettingsForm {
            Section {
                LabeledContent("API key") {
                    if hasKey {
                        HStack {
                            Label("Saved in Keychain", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                                .fixedSize()
                            Button("Remove", role: .destructive) {
                                APIKeyStore.delete()
                                hasKey = false
                                models = []
                                check = nil
                            }
                        }
                    } else {
                        HStack {
                            SecureField("API key", text: $keyDraft, prompt: Text("Paste your key"))
                                .labelsHidden()
                                .frame(maxWidth: 240)
                            Button("Save") {
                                if APIKeyStore.save(keyDraft) {
                                    keyDraft = ""
                                    hasKey = true
                                    Task { await checkKey() }
                                } else {
                                    check = "The Keychain didn't accept the key."
                                    checkFailed = true
                                }
                            }
                            .disabled(keyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    }
                }
                Picker("Model", selection: $model) {
                    ForEach(modelChoices, id: \.self) { Text($0).tag($0) }
                }
                LabeledContent("Check") {
                    HStack {
                        if let check {
                            Text(check).font(.subheadline).foregroundStyle(checkFailed ? .red : .secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Button(isChecking ? "Checking…" : "Check Key") { Task { await checkKey() } }
                            .disabled(!hasKey || isChecking)
                            .help("Asks Gemini which models this key can use (GET /v1beta/models)")
                    }
                }
            } header: {
                Text("Gemini")
            } footer: {
                if !hasKey {
                    Link("Get a key in Google AI Studio", destination: URL(string: "https://aistudio.google.com/apikey")!)
                        .font(.subheadline)
                }
            }
            Section {
                SectionNote("Prefill (in the commit box) sends this to Google's Gemini API (\(GeminiClient.host)) with your key: the staged diff of each repository being committed (lock and generated files by name only, at most \(PrefillContextLoader.maximumDiffCharacters / 1000)k characters), the submodule commits the parent will record, the branch name and the last 15 commit subjects. Nothing is sent until you click Prefill, and “What was sent” under the commit box shows it exactly.")
                SectionNote("Prefill sends the staged code. For a work repository whose code mustn't leave the company, turn off "
                            + "“Prefill may send code to Gemini” in its Project Settings: then only file names, line counts and commit "
                            + "messages go. “Why did this fail?” and Summarize never send code.", tint: .orange)
            } header: {
                Text("What's sent")
            }
        }
    }

    /// The models the key can use (once checked), always including the chosen one and the default.
    private var modelChoices: [String] {
        var choices = models.isEmpty ? [GeminiClient.defaultModel, "gemini-3.5-flash-lite"] : models
        if !choices.contains(model) { choices.insert(model, at: 0) }
        return choices
    }

    private func checkKey() async {
        guard let key = APIKeyStore.read() else { return }
        isChecking = true
        defer { isChecking = false }
        do {
            let all = try await GeminiClient(apiKey: key).models()
            // Text models only (not image, speech, embedding or live models).
            let skip = ["image", "tts", "audio", "live", "embedding", "imagen", "veo", "robotics", "computer-use", "aqa"]
            models = all.filter { name in name.hasPrefix("gemini") && !skip.contains { name.contains($0) } }
                .sorted { ($0.contains("flash") ? 0 : 1, $0) < ($1.contains("flash") ? 0 : 1, $1) }
            check = "Works: \(models.count) text models."
            checkFailed = false
        } catch {
            check = error.explanation
            checkFailed = true
        }
    }
}
