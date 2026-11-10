import AppKit
import GitFuseCore
import SwiftUI

/// The toolbar project switcher (board 9b): open projects (⌘1–⌘9) and recent ones, each opening in its own tab.
struct ProjectSwitcherButton: View {
    let current: ProjectSession
    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(current.health?.headline.level.color ?? .secondary)
                    .frame(width: 7, height: 7)
                    .accessibilityHidden(true)
                Text(current.name)
                    .fontWeight(.semibold)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 4)
        }
        .help(current.health.map { "\($0.headline.text). Switch project" } ?? "Switch project")
        .accessibilityLabel("Project: \(current.name). Switch project")
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            ProjectSwitcherPopover(current: current.id) { isPresented = false }
        }
        #if DEBUG
        .task {
            // DebugHarness: GITFUSE_DEBUG_SHOW_SWITCHER=<project name> opens that window's switcher once.
            if ProcessInfo.processInfo.environment["GITFUSE_DEBUG_SHOW_SWITCHER"] == current.name {
                try? await Task.sleep(for: .seconds(1))
                isPresented = true
            }
        }
        #endif
    }
}

private struct SwitcherEntry: Identifiable {
    var id: ProjectID
    var name: String
    var subtitle: String
    var isOpen: Bool
    var shortcut: String?
    var recent: RecentProject?
    /// Live for open projects, last known for closed ones.
    var health: ProjectHealthSummary?
}

private struct ProjectSwitcherPopover: View {
    let current: ProjectID
    let dismiss: () -> Void
    @Environment(AppModel.self) private var appModel
    @State private var highlighted: ProjectID?
    @FocusState private var isFocused: Bool

    var body: some View {
        let entries = entries()
        VStack(alignment: .leading, spacing: 2) {
            Text("Projects · each opens in its own tab")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.top, 8)
                .padding(.bottom, 4)
            ForEach(entries) { entry in
                row(entry, isHighlighted: entry.id == (highlighted ?? current))
            }
            Divider().padding(.vertical, 4)
            menuButton("Open in new window", shortcut: "⌥↩") {
                if let entry = entries.first(where: { $0.id == (highlighted ?? current) }) { activate(entry, newWindow: true) }
            }
            menuButton("Add project…", shortcut: "⌘O") {
                dismiss()
                appModel.presentOpenPanel()
            }
            menuButton("Show Welcome window", shortcut: "⇧⌘1") {
                dismiss()
                appModel.showWelcome()
            }
        }
        .padding(6)
        .frame(width: 340)
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onAppear {
            highlighted = current
            isFocused = true
        }
        .onKeyPress(keys: [.upArrow, .downArrow, .return]) { press in
            let ids = entries.map(\.id)
            let index = ids.firstIndex(of: highlighted ?? current) ?? 0
            switch press.key {
            case .upArrow:
                highlighted = ids[max(index - 1, 0)]
            case .downArrow:
                highlighted = ids[min(index + 1, ids.count - 1)]
            default:
                if let entry = entries.first(where: { $0.id == (highlighted ?? current) }) {
                    activate(entry, newWindow: press.modifiers.contains(.option))
                }
            }
            return .handled
        }
    }

    private func entries() -> [SwitcherEntry] {
        let open = appModel.orderedSessions.enumerated().map { index, session in
            SwitcherEntry(
                id: session.id, name: session.name,
                subtitle: [session.head?.label ?? "opening…", session.health?.headline.text.lowercasedFirst]
                    .compactMap { $0 }.joined(separator: " · "),
                isOpen: true, shortcut: index < 9 ? "⌘\(index + 1)" : nil, recent: nil, health: session.health
            )
        }
        let openIDs = Set(open.map(\.id))
        let recent = appModel.recents.filter { !openIDs.contains($0.id) }.map { project in
            SwitcherEntry(
                id: project.id, name: project.name,
                subtitle: [project.head?.label, project.health?.headline.text.lowercasedFirst, Format.lastOpened(project.lastOpened)]
                    .compactMap { $0 }.joined(separator: " · "),
                isOpen: false, shortcut: nil, recent: project, health: project.health
            )
        }
        return open + recent
    }

    private func row(_ entry: SwitcherEntry, isHighlighted: Bool) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(entry.health?.headline.level.color ?? .secondary)
                .opacity(entry.isOpen ? 1 : 0.55)
                .frame(width: 7, height: 7)
                .overlay(Circle().strokeBorder(isHighlighted ? Color.white.opacity(0.8) : .clear, lineWidth: 1).padding(-1.5))
                .accessibilityLabel([entry.isOpen ? "Open" : "Not open", entry.health?.headline.text].compactMap { $0 }
                    .joined(separator: ", "))
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.name).fontWeight(.semibold)
                Text(entry.subtitle).font(.subheadline).opacity(0.8)
            }
            Spacer()
            if let shortcut = entry.shortcut {
                Text(shortcut).font(.callout).opacity(0.7)
            }
        }
        .foregroundStyle(isHighlighted ? Color.white : Color.primary)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 6).fill(isHighlighted ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear)))
        .contentShape(Rectangle())
        .onHover { if $0 { highlighted = entry.id } }
        .onTapGesture { activate(entry, newWindow: NSEvent.modifierFlags.contains(.option)) }
        .accessibilityAddTraits(.isButton)
    }

    private func menuButton(_ title: String, shortcut: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                Spacer()
                Text(shortcut).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func activate(_ entry: SwitcherEntry, newWindow: Bool) {
        dismiss()
        if entry.isOpen {
            if newWindow { appModel.router.moveToOwnWindow(entry.id) }
            appModel.router.focus(entry.id)
        } else if let recent = entry.recent {
            appModel.open(recent, mode: newWindow ? .newWindow : .tab)
        }
    }
}

private extension String {
    /// "In sync" → "in sync", "6 to push" unchanged (board 9b's subtitles are lowercase).
    var lowercasedFirst: String {
        guard let first else { return self }
        return first.lowercased() + dropFirst()
    }
}
