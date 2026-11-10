import GitFuseCore
import SwiftUI

// Semantic colors (CLAUDE.md → product principle 5): green = in sync, amber = attention, red = blocked,
// gray = unknown. Always paired with an icon and a label.

extension HealthLevel {
    var color: Color {
        switch self {
        case .ok: .green
        case .attention: .orange
        case .blocked: .red
        case .unknown: .secondary
        }
    }

    var symbol: String {
        switch self {
        case .ok: "checkmark.circle"
        case .attention: "exclamationmark.circle"
        case .blocked: "exclamationmark.triangle"
        case .unknown: "questionmark.circle"
        }
    }
}

extension PointerHealth {
    var symbol: String {
        switch self {
        case .inSync: "checkmark.circle"
        case .submoduleAhead: "arrow.up.circle"
        case .checkoutBehind: "arrow.down.circle"
        case .diverged: "arrow.triangle.branch"
        case .pointerUnpushed: "icloud.slash"
        case .pointerBackwards: "arrow.uturn.backward.circle"
        case .unknown: "questionmark.circle"
        }
    }

    var label: String { PointerExplanation.label(self) }
}

/// "✓ in sync", "↑ not recorded"… with the full explanation as a tooltip.
struct PointerHealthLabel: View {
    let health: PointerHealth
    var explanation: String?

    var body: some View {
        Label(health.label, systemImage: health.symbol)
            .foregroundStyle(health.level.color)
            .labelStyle(TightLabelStyle())
            .help(explanation ?? health.label)
            .accessibilityLabel("Submodule \(health.label)")
            .accessibilityHint(explanation ?? "")
    }
}

/// The project headline as a capsule (welcome window, overview): "↑ 6 to push", "✓ In sync"…
struct HeadlineBadge: View {
    let headline: ProjectHealthSummary.Headline
    var dimmed = false
    /// `.increased` on a selected list row: the badge turns white (as Mail's do), since red or amber on the accent
    /// colour can't be read. The icon still tells the level.
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        let onSelection = prominence == .increased
        Label(headline.text, systemImage: headline.level.symbol)
            .labelStyle(TightLabelStyle())
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(onSelection ? Color.white : headline.level.color)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(onSelection ? Color.white.opacity(0.2) : headline.level.color.opacity(0.14)))
            .opacity(dimmed && !onSelection ? 0.75 : 1)
    }
}

/// "↑1 ↓0" against the upstream; "↑– ↓–" without one.
struct AheadBehindLabel: View {
    let status: RepoStatus
    /// Only the non-zero counts, and nothing when in step or without an upstream (as VS Code's repository list).
    var hidesZero = false

    var body: some View {
        if hidesZero {
            let ahead = status.ahead ?? 0
            let behind = status.behind ?? 0
            if ahead > 0 || behind > 0 {
                HStack(spacing: 3) {
                    if ahead > 0 { Text("↑\(ahead)") }
                    if behind > 0 { Text("↓\(behind)") }
                }
                .foregroundStyle(.blue)
                .monospacedDigit()
                .help(help)
                .accessibilityLabel(help)
            }
        } else {
            counts
        }
    }

    private var counts: some View {
        HStack(spacing: 3) {
            Text("↑\(status.ahead.map(String.init) ?? "–")")
                .foregroundStyle((status.ahead ?? 0) > 0 ? AnyShapeStyle(.blue) : AnyShapeStyle(.secondary))
            Text("↓\(status.behind.map(String.init) ?? "–")")
                .foregroundStyle((status.behind ?? 0) > 0 ? AnyShapeStyle(.blue) : AnyShapeStyle(.secondary))
        }
        .monospacedDigit()
        .help(help)
        .accessibilityLabel(help)
    }

    private var help: String {
        guard let upstream = status.upstream else {
            return status.isDetached ? "Detached HEAD: no branch, so nothing to compare with" : "No upstream branch"
        }
        guard let ahead = status.ahead, let behind = status.behind else {
            return "\(upstream) doesn't exist (deleted on the remote, or never fetched)"
        }
        return "\(ahead) to push to \(upstream), \(behind) to pull from it"
    }
}

/// Red "⚠ Detached · a1b2c3d" chip.
struct DetachedChip: View {
    let commit: String?
    /// The repository has uncommitted changes, so a commit here may be next: worth a warning. Without changes a
    /// detached HEAD is just how `git submodule update` leaves a submodule, so it stays quiet.
    var hasChanges = true
    /// Just "Detached" (the commit in the tooltip), where the row is narrow.
    var compact = false

    var body: some View {
        let short = commit.map { String($0.prefix(7)) } ?? "?"
        if hasChanges, compact {
            Label("detached", systemImage: "exclamationmark.triangle.fill")
                .labelStyle(TightLabelStyle())
                .foregroundStyle(.orange)
                .help("No branch is checked out (at \(short)), and there are changes here. A commit made now belongs to no "
                    + "branch and can be lost. Checkout a branch before committing.")
        } else if hasChanges {
            Label("Detached · \(short)", systemImage: "exclamationmark.triangle.fill")
                .labelStyle(TightLabelStyle())
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.orange)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.orange.opacity(0.13)))
                .help("No branch is checked out (at \(short)). A commit made here belongs to no branch and can be lost. "
                    + "Checkout a branch before committing.")
        } else {
            Text(compact ? "detached" : "detached · \(short)")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .help("No branch is checked out (at \(short)): normal right after git submodule update. "
                    + "Checkout a branch before you commit here.")
        }
    }
}

/// Gray rounded count ("9 changes" style without the noun).
struct CountBadge: View {
    let count: Int
    var tint: Color = .secondary

    var body: some View {
        Text("\(count)")
            .font(.subheadline.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Capsule().fill(tint.opacity(0.15)))
    }
}

/// Icon and title close together, as in the mockups.
struct TightLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) {
            configuration.icon
            configuration.title
        }
    }
}

extension ProjectStatusSnapshot {
    /// The explanation of a submodule's pointer, for tooltips and the detail pane.
    func explanation(for path: String, rootName: String) -> PointerExplanation? {
        guard let report = pointers[path], let node = graph[path], let parentPath = node.parentPath else { return nil }
        let parentName = parentPath.isEmpty ? rootName : parentPath
        return PointerExplanation(submodule: path, parent: parentName, report: report, submoduleLastFetched: lastFetched[path])
    }
}
