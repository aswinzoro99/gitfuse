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

    var body: some View {
        Label(headline.text, systemImage: headline.level.symbol)
            .labelStyle(TightLabelStyle())
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(headline.level.color)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(headline.level.color.opacity(0.14)))
            .opacity(dimmed ? 0.75 : 1)
    }
}

/// "↑1 ↓0" against the upstream; "↑– ↓–" without one.
struct AheadBehindLabel: View {
    let status: RepoStatus

    var body: some View {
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

    var body: some View {
        Label("Detached · \(commit.map { String($0.prefix(7)) } ?? "?")", systemImage: "exclamationmark.triangle.fill")
            .labelStyle(TightLabelStyle())
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.red)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.red.opacity(0.13)))
            .help("No branch is checked out. A commit made here belongs to no branch and can be lost. "
                + "Checkout a branch before committing.")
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
