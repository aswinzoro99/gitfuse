import GitFuseCore
import ServiceManagement
import SwiftUI

/// The Settings window (⌘,). Everything is stored on this Mac (UserDefaults), never in a repository.
struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
            GitSettings()
                .tabItem { Label("Git", systemImage: "terminal") }
            SyncSettings()
                .tabItem { Label("Sync", systemImage: "arrow.triangle.2.circlepath") }
            SafetySettings()
                .tabItem { Label("Safety", systemImage: "checkmark.shield") }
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
    var body: some View {
        Form {
            LabeledContent("Before pushing", value: "Secret scan · warn over 5 MB · block over 100 MB")
            LabeledContent("Undo points", value: "refs/gitfuse/snapshots/<time>")
            Text("Commits, pulls, merges, rebases and cherry-picks save an undo point first. Undo is offered until you push, as a plan with the exact commands. Destructive commands (reset --hard, branch -D, discarding changes) always need an extra confirmation.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
