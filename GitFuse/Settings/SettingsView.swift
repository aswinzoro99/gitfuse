import GitFuseCore
import ServiceManagement
import SwiftUI

/// The Settings window (⌘,). Everything is stored on this Mac (UserDefaults), never in a repository.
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
        .frame(width: 520)
        .scenePadding()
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
        Form {
            Picker("Appearance", selection: $appearance) {
                ForEach(AppearancePreference.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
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
            if let loginError { Text(loginError).font(.caption).foregroundStyle(.red) }
            Picker("Open in Terminal uses", selection: $externalTerminal) {
                ForEach(ExternalTerminal.installed) { Text($0.name).tag($0.bundleIdentifier) }
            }
            .help("The app Project › Open in Terminal (⌥⌘T) opens the selected repository in. The built-in Terminal (⌃`) is separate.")
            Text("Settings live on this Mac only. GitFuse never writes settings into your repositories.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct GitSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            switch model.gitState {
            case .locating:
                LabeledContent("git") { ProgressView().controlSize(.small) }
            case .ready(let runner):
                LabeledContent("git", value: runner.installation.executable.path)
                LabeledContent("Version", value: runner.installation.versionText)
                LabeledContent("Chosen", value: runner.installation.isOverride ? "By you" : "From your login shell's PATH")
            case .failed(let error):
                LabeledContent("git") { Text(error.localizedDescription).foregroundStyle(.red) }
            }
            HStack {
                Button("Choose Another git…") { model.chooseGitBinary() }
                Button("Use the Default") { model.useDefaultGit() }
            }
            Text("GitFuse runs this git binary for every command, with your login shell's environment, so hooks, git-lfs and your SSH setup work as in Terminal. New commands use the change right away.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct SyncSettings: View {
    @AppStorage(PreferenceKey.autoFetchEnabled) private var autoFetchEnabled = true
    @AppStorage(PreferenceKey.autoFetchMinutes) private var autoFetchMinutes = 15

    var body: some View {
        Form {
            Toggle("Fetch open projects automatically", isOn: $autoFetchEnabled)
            Picker("Every", selection: $autoFetchMinutes) {
                ForEach([5, 15, 30, 60], id: \.self) { Text("\($0) minutes").tag($0) }
            }
            .disabled(!autoFetchEnabled)
            Text("Fetch only downloads: it never changes your branches or files. It's skipped in Low Power Mode and while a commit, pull, push or sequence is running.")
                .font(.caption).foregroundStyle(.secondary)
            LabeledContent("Pull", value: "Fast-forward only (diverged branches go through Branches)")
        }
    }
}

private struct SafetySettings: View {
    @AppStorage(PreferenceKey.reviewBeforePush) private var reviewBeforePush = true

    var body: some View {
        Form {
            Toggle("Review the changes before every push", isOn: $reviewBeforePush)
                .help("Push opens a review of the outgoing commits and their diffs; its Push button is the final confirmation")
            LabeledContent("Before pushing", value: "Secret scan · warn over 5 MB · block over 100 MB")
            LabeledContent("Undo points", value: "refs/gitfuse/snapshots/<time>")
            Text("Commits, pulls, merges, rebases and cherry-picks save an undo point first. Undo is offered until you push, as a plan with the exact commands. Destructive commands (reset --hard, branch -D, discarding changes) always need an extra confirmation.")
                .font(.caption).foregroundStyle(.secondary)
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
        Form {
            Section {
                if hasKey {
                    LabeledContent("Gemini API key") {
                        HStack {
                            Label("Saved in your Keychain", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                            Spacer()
                            Button("Remove", role: .destructive) {
                                APIKeyStore.delete()
                                hasKey = false
                                models = []
                                check = nil
                            }
                        }
                    }
                } else {
                    HStack {
                        SecureField("Gemini API key", text: $keyDraft, prompt: Text("Paste your key"))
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
                    Link("Get a key in Google AI Studio", destination: URL(string: "https://aistudio.google.com/apikey")!)
                        .font(.caption)
                }
                HStack {
                    Picker("Model", selection: $model) {
                        ForEach(modelChoices, id: \.self) { Text($0).tag($0) }
                    }
                    Button(isChecking ? "Checking…" : "Check Key") { Task { await checkKey() } }
                        .disabled(!hasKey || isChecking)
                        .help("Asks Gemini which models this key can use (GET /v1beta/models)")
                }
                if let check {
                    Text(check).font(.caption).foregroundStyle(checkFailed ? .red : .secondary)
                }
            }
            Section {
                Text("Prefill (in the commit box) sends this to Google's Gemini API (\(GeminiClient.host)) with your key: the staged diff of each repository being committed (lock and generated files by name only, at most \(PrefillContextLoader.maximumDiffCharacters / 1000)k characters), the submodule commits the parent will record, the branch name and the last 15 commit subjects. Nothing is sent until you click Prefill, and “What was sent” under the commit box shows it exactly.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Check that your company allows sending its code to Gemini before using Prefill on work repositories.")
                    .font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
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
            check = "The key works: \(models.count) text models available."
            checkFailed = false
        } catch {
            check = error.explanation
            checkFailed = true
        }
    }
}

