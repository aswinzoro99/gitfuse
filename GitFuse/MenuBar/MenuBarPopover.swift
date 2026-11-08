import AppKit
import GitFuseCore
import SwiftUI

/// The menu bar glyph's three states, by shape (it's a template image, so no color).
enum MenuBarState {
    /// Every open project clean, pushed and recorded.
    case synced
    /// Changes or commits waiting; nothing wrong.
    case pending
    /// A detached HEAD, conflict, pointer problem or unreadable repo.
    case attention

    @MainActor
    static func current(_ sessions: [ProjectSession]) -> MenuBarState {
        let levels = sessions.compactMap { $0.health?.headline.level }
        if levels.contains(.blocked) { return .attention }
        if levels.contains(.attention) { return .pending }
        return .synced
    }

    /// The GitFuse mark as a 16 pt line glyph (docs/design board 10: strands fusing into a commit node), plus a dot
    /// (pending) or a small triangle (attention) at its top right. The same width in every state, so the menu bar
    /// item doesn't shift.
    var image: NSImage {
        let image = NSImage(size: NSSize(width: 24, height: 22), flipped: true) { _ in
            NSColor.black.set()
            // The 16 × 16 glyph, 3.5 pt from the top.
            let transform = AffineTransform(translationByX: 0, byY: 3.5)
            let glyph = NSBezierPath()
            glyph.move(to: NSPoint(x: 2.5, y: 4))
            glyph.curve(to: NSPoint(x: 9.5, y: 8), controlPoint1: NSPoint(x: 6, y: 4), controlPoint2: NSPoint(x: 6.5, y: 8))
            glyph.move(to: NSPoint(x: 2.5, y: 12))
            glyph.curve(to: NSPoint(x: 9.5, y: 8), controlPoint1: NSPoint(x: 6, y: 12), controlPoint2: NSPoint(x: 6.5, y: 8))
            glyph.move(to: NSPoint(x: 2.5, y: 8))
            glyph.line(to: NSPoint(x: 10.6, y: 8))
            glyph.appendOval(in: NSRect(x: 12.4 - 1.8, y: 8 - 1.8, width: 3.6, height: 3.6))
            glyph.transform(using: transform)
            glyph.lineWidth = 1.6
            glyph.lineCapStyle = .round
            glyph.lineJoinStyle = .round
            glyph.stroke()
            switch self {
            case .synced:
                break
            case .pending:
                NSBezierPath(ovalIn: NSRect(x: 14, y: 1.5, width: 6, height: 6)).fill()
            case .attention:
                let triangle = NSBezierPath()
                triangle.move(to: NSPoint(x: 18, y: 0.3))
                triangle.line(to: NSPoint(x: 22.4, y: 8.5))
                triangle.line(to: NSPoint(x: 13.6, y: 8.5))
                triangle.close()
                triangle.fill()
                // The "!" is cut out of the triangle.
                NSGraphicsContext.current?.compositingOperation = .clear
                let mark = NSBezierPath()
                mark.move(to: NSPoint(x: 18, y: 3.5))
                mark.line(to: NSPoint(x: 18, y: 5.7))
                mark.move(to: NSPoint(x: 18, y: 7.1))
                mark.line(to: NSPoint(x: 18, y: 7.2))
                mark.lineWidth = 1.2
                mark.lineCapStyle = .round
                mark.stroke()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = switch self {
        case .synced: "GitFuse: in sync"
        case .pending: "GitFuse: changes pending"
        case .attention: "GitFuse: attention needed"
        }
        return image
    }
}

/// The menu bar label: the glyph for every open project's health.
struct MenuBarLabel: View {
    let model: AppModel

    var body: some View {
        Image(nsImage: MenuBarState.current(Array(model.sessions.values)).image)
    }
}

/// The popover: one open project's repo tree with health, quick actions, and its menu sequences.
struct MenuBarPopover: View {
    @Environment(AppModel.self) private var model
    @State private var selected: ProjectID?
    @State private var window: NSWindow?

    private var sessions: [ProjectSession] {
        model.router.orderedProjects().compactMap { model.sessions[$0] }
            + model.sessions.values.filter { !model.router.orderedProjects().contains($0.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let session = sessions.first(where: { $0.id == selected }) ?? sessions.first {
                ProjectSummary(session: session, others: sessions, select: { selected = $0 }, perform: perform)
            } else {
                noProjects
            }
        }
        .padding(12)
        .frame(width: 360)
        .background(WindowAccessor { window = $0 })
    }

    private var noProjects: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("No project open").font(.headline)
            ForEach(model.recents.prefix(5)) { project in
                Button {
                    close()
                    model.open(project)
                } label: {
                    HStack {
                        Text(project.name)
                        Spacer()
                        if let health = project.health { HeadlineBadge(headline: health.headline, dimmed: true) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(project.isMissing)
            }
            Button("Open GitFuse") {
                close()
                model.showWelcome()
                NSApp.activate()
            }
            .frame(maxWidth: .infinity)
            .controlSize(.large)
        }
    }

    /// Closes the popover, brings the project's window forward, then runs the action there.
    private func perform(_ session: ProjectSession, _ action: @escaping @MainActor (ProjectSession) -> Void) {
        close()
        model.router.focus(session.id)
        Task {
            try? await Task.sleep(for: .milliseconds(200))
            action(session)
        }
    }

    private func close() {
        window?.orderOut(nil)
    }
}

private struct ProjectSummary: View {
    let session: ProjectSession
    let others: [ProjectSession]
    let select: (ProjectID) -> Void
    let perform: (ProjectSession, @escaping @MainActor (ProjectSession) -> Void) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            tree
            actions
            let sequences = session.sequences.filter(\.showInToolbar)
            if !sequences.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Sequences").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(sequences) { sequence in
                        Button {
                            perform(session) { $0.startSequence(sequence) }
                        } label: {
                            HStack {
                                Image(systemName: "play.fill").font(.caption).foregroundStyle(Color.accentColor)
                                Text(sequence.name)
                                Spacer()
                                if let shortcut = sequence.shortcut { Text("⌃⌥\(shortcut)").font(.caption).foregroundStyle(.secondary) }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            footer
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(nsImage: MenuBarState.synced.image)
                .foregroundStyle(Color.accentColor)
                .frame(width: 32, height: 32)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.14)))
            VStack(alignment: .leading, spacing: 1) {
                if others.count > 1 {
                    Menu(session.name) {
                        ForEach(others, id: \.id) { other in
                            Button(other.name) { select(other.id) }
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .font(.headline)
                } else {
                    Text(session.name).font(.headline)
                }
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if let health = session.health { HeadlineBadge(headline: health.headline) }
        }
    }

    private var subtitle: String {
        let branch = session.head?.label ?? "–"
        let submodules = max((session.graph?.nodes.count ?? 1) - 1, 0)
        return "\(branch) · \(submodules) submodule\(submodules == 1 ? "" : "s")"
    }

    private var tree: some View {
        VStack(spacing: 0) {
            ForEach(session.graph?.depthFirst.filter(\.isInitialized) ?? [], id: \.path) { node in
                row(node)
            }
        }
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
    }

    private func row(_ node: RepoNode) -> some View {
        let status = session.status?.statuses[node.path]
        let pointer = session.status?.pointers[node.path]
        let level: HealthLevel = {
            guard let status else { return .unknown }
            if status.conflicted > 0 || status.isDetached { return .blocked }
            if let pointer, pointer.health.level == .blocked { return .blocked }
            if !status.isClean || (status.ahead ?? 0) > 0 || (status.behind ?? 0) > 0 { return .attention }
            if let pointer, pointer.health.level == .attention { return .attention }
            return .ok
        }()
        return HStack(spacing: 6) {
            Image(systemName: level.symbol).foregroundStyle(level.color).font(.caption)
            Text(node.path.isEmpty ? session.name : node.pathInParent)
                .fontWeight(node.depth == 0 ? .semibold : .regular)
                .lineLimit(1)
                .truncationMode(.middle)
                .layoutPriority(1)
            Spacer(minLength: 4)
            Text(status?.branch ?? (status == nil ? "–" : "detached"))
                .font(.caption.monospaced())
                .foregroundStyle(status?.isDetached == true ? Color.red : .secondary)
                .lineLimit(1)
                .frame(maxWidth: 110, alignment: .trailing)
            Text("\(status?.changedPaths ?? 0)")
                .font(.caption.monospacedDigit())
                .foregroundStyle((status?.changedPaths ?? 0) > 0 ? Color.orange : .secondary)
                .frame(width: 22, alignment: .trailing)
                .help("Changed files")
            Group {
                if let status, status.upstream == nil, !status.isDetached {
                    Text("new").foregroundStyle(Color.accentColor)
                } else {
                    Text("↑\(status?.ahead.map(String.init) ?? "–") ↓\(status?.behind.map(String.init) ?? "–")")
                        .foregroundStyle(Color.accentColor)
                }
            }
            .font(.caption.monospacedDigit())
            .frame(width: 52, alignment: .trailing)
        }
        .padding(.leading, 10 + CGFloat(node.depth) * 14)
        .padding(.trailing, 10)
        .padding(.vertical, 4)
    }

    private var actions: some View {
        Grid(horizontalSpacing: 8, verticalSpacing: 8) {
            GridRow {
                button("Fetch all", "arrow.clockwise") { session in Task { await session.fetchAll() } }
                    .disabled(session.isFetching)
                button("Pull all…", "arrow.down.to.line") { $0.beginSync(.pull, scope: .some(nil)) }
            }
            GridRow {
                button("Commit & push…", "arrow.up.to.line", prominent: true) { session in
                    if (session.health?.changedPaths ?? 0) > 0 { session.beginCommit() } else { session.beginSync(.push, scope: .some(nil)) }
                }
                button("Open GitFuse", "macwindow") { _ in }
            }
        }
    }

    private func button(_ title: String, _ symbol: String, prominent: Bool = false,
                        _ action: @escaping @MainActor (ProjectSession) -> Void) -> some View {
        Button {
            if title == "Fetch all" {
                action(session)
            } else {
                perform(session, action)
            }
        } label: {
            Label(title, systemImage: symbol).frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(MenuBarActionStyle(prominent: prominent))
    }

    private var footer: some View {
        HStack {
            Text(fetchText).font(.caption).foregroundStyle(.secondary)
            Spacer()
        }
    }

    private var fetchText: String {
        let fetched = session.lastFetchAttempt.map { "Fetched \(Format.clock($0))" } ?? "Not fetched yet"
        guard let interval = session.autoFetchInterval else { return fetched + " · auto-fetch off" }
        return fetched + (ProcessInfo.processInfo.isLowPowerModeEnabled ? " · auto-fetch paused (Low Power Mode)" : " · auto-fetch every \(interval) min")
    }
}

private struct MenuBarActionStyle: ButtonStyle {
    let prominent: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.medium))
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 8)
                .fill(prominent ? Color.accentColor : Color.primary.opacity(configuration.isPressed ? 0.14 : 0.07)))
            .opacity(isEnabled ? 1 : 0.5)
    }
}
