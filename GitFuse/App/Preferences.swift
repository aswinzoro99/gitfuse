import AppKit
import SwiftUI

/// UserDefaults keys. Preferences live on this Mac only (never in the owner's repos).
enum PreferenceKey {
    static let didCompleteFirstLaunch = "didCompleteFirstLaunch"
    static let showWelcomeOnLaunch = "showWelcomeOnLaunch"
    static let appearance = "appearance"
    /// The menu bar icon and popover (Phase 8).
    static let showInMenuBar = "showInMenuBar"
    /// Fetch open projects every 15 minutes (skipped in Low Power Mode).
    static let autoFetchEnabled = "autoFetchEnabled"
    /// Minutes between auto-fetches (5, 15, 30 or 60).
    static let autoFetchMinutes = "autoFetchMinutes"
    /// Absolute path of a git binary chosen instead of the login shell's.
    static let gitPathOverride = "gitPathOverride"
    /// Bundle identifier of the app "Open in Terminal" uses (Terminal, iTerm, Ghostty…).
    static let externalTerminal = "externalTerminal"
    /// The Gemini model Prefill uses (the API key itself is in the Keychain, see `APIKeyStore`).
    static let geminiModel = "geminiModel"
    /// The Settings window's selected tab.
    static let settingsTab = "settingsTab"
    /// Push shows the outgoing commits and diffs as a final confirmation before it pushes.
    static let reviewBeforePush = "reviewBeforePush"
    /// Simple local actions (checkout, new branch, rename, track, tag) open a plan card instead of running directly.
    static let planCardsForSimpleActions = "planCardsForSimpleActions"

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            showWelcomeOnLaunch: true,
            reviewBeforePush: true,
            showInMenuBar: true,
            autoFetchEnabled: true,
            autoFetchMinutes: 15,
            appearance: AppearancePreference.auto.rawValue,
        ])
    }
}

enum AppearancePreference: String, CaseIterable, Identifiable {
    case auto, light, dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: "Auto"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    @MainActor
    func apply() {
        NSApp.appearance = switch self {
        case .auto: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    static var current: AppearancePreference {
        AppearancePreference(rawValue: UserDefaults.standard.string(forKey: PreferenceKey.appearance) ?? "") ?? .auto
    }
}
