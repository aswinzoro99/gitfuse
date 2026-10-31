import GitFuseCore
import SwiftUI

/// GitFuse's mark: three staggered bars on a blue rounded square (the app icon comes later).
struct AppGlyph: View {
    var size: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
            .fill(LinearGradient(colors: [Color(red: 0.14, green: 0.50, blue: 0.96), Color(red: 0.04, green: 0.38, blue: 0.86)],
                                 startPoint: .top, endPoint: .bottom))
            .frame(width: size, height: size)
            .overlay {
                VStack(alignment: .leading, spacing: size * 0.085) {
                    bar(width: 0.24, offset: 0)
                    bar(width: 0.24, offset: 0.09)
                    bar(width: 0.30, offset: 0.18)
                }
                .offset(x: -size * 0.06)
            }
            .shadow(color: Color.blue.opacity(0.28), radius: size * 0.14, y: size * 0.07)
            .accessibilityHidden(true)
    }

    private func bar(width: CGFloat, offset: CGFloat) -> some View {
        Capsule()
            .fill(.white)
            .frame(width: size * width, height: size * 0.075)
            .offset(x: size * offset)
    }
}

/// Dashed target for dropping a repository folder.
struct FolderDropZone: View {
    var isTargeted: Bool
    var compact = false

    var body: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
            .foregroundStyle(isTargeted ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator))
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isTargeted ? AnyShapeStyle(.tint.opacity(0.08)) : AnyShapeStyle(.clear))
            )
            .overlay {
                Label {
                    Text(compact
                         ? "or drop a folder with a \(Text(".git").monospaced()) here"
                         : "Drop a folder that contains \(Text(".git").monospaced()) to add it")
                } icon: {
                    Image(systemName: "arrow.down.to.line")
                }
                .font(.callout)
                .foregroundStyle(isTargeted ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            }
            .frame(height: compact ? 56 : 64)
            .accessibilityElement(children: .combine)
    }
}

/// A small rounded label (repo chips, badges).
struct Chip: View {
    var text: String
    var tint: Color = .secondary
    var monospaced = false
    var filled = false

    var body: some View {
        Text(text)
            .font(monospaced ? .caption.monospaced() : .caption.weight(.medium))
            .foregroundStyle(filled ? .white : tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(filled ? tint : tint.opacity(0.14)))
    }
}

/// Lays children out in rows, wrapping like text.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.map(\.height).reduce(0, +) + lineSpacing * CGFloat(max(rows.count - 1, 0))
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = rows[rows.count - 1].indices.isEmpty ? size.width : rows[rows.count - 1].width + spacing + size.width
            if needed > width, !rows[rows.count - 1].indices.isEmpty {
                rows.append(Row())
            }
            var row = rows.removeLast()
            row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
            rows.append(row)
        }
        return rows
    }
}

enum Format {
    /// "12 ms", "0.9 s", "1:05".
    static func duration(_ seconds: TimeInterval) -> String {
        if seconds < 0.1 { return "\(Int((seconds * 1000).rounded())) ms" }
        if seconds < 60 { return String(format: "%.1f s", seconds) }
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    /// "10:31".
    static func clock(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    /// Like the board: a time today, "Yesterday", a weekday this week, otherwise a date.
    static func lastOpened(_ date: Date, now: Date = .now) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return clock(date) }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        if let days = calendar.dateComponents([.day], from: date, to: now).day, days < 7 {
            return date.formatted(.dateTime.weekday(.abbreviated))
        }
        if calendar.isDate(date, equalTo: now, toGranularity: .year) {
            return date.formatted(.dateTime.month(.abbreviated).day())
        }
        return date.formatted(.dateTime.month(.abbreviated).day().year())
    }

    static func bytes(_ count: Int) -> String {
        count.formatted(.byteCount(style: .file))
    }
}

/// Captures SwiftUI's window actions so the app model (and AppKit callbacks) can open windows.
struct CaptureWindowActions: ViewModifier {
    @Environment(AppModel.self) private var appModel
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content.onAppear {
            let isFirst = appModel.openWindowAction == nil
            appModel.openWindowAction = openWindow
            if isFirst { appModel.firstWindowAppeared() }
        }
    }
}

extension View {
    func capturesWindowActions() -> some View { modifier(CaptureWindowActions()) }
}

extension HeadState {
    var isDetached: Bool {
        if case .detached = self { true } else { false }
    }
}
