import GitFuseCore
import SwiftUI

/// GitFuse's mark: three staggered bars on a blue rounded square (the app icon comes later).
/// GitFuse's brand colours (docs/design board 10).
enum Brand {
    /// Fuse Blue: the node's centre, the wordmark's "Fuse".
    static let fuseBlue = Color(red: 11 / 255, green: 107 / 255, blue: 216 / 255)
    /// The icon's gradient ("Spark"), top to bottom.
    static let sparkTop = Color(red: 43 / 255, green: 134 / 255, blue: 242 / 255)
    static let sparkBottom = Color(red: 10 / 255, green: 87 / 255, blue: 190 / 255)
    /// Fuse Blue in light mode, Night Blue (#5AA6FF) in dark mode, for text and lines on window backgrounds.
    static let fuseBlueAdaptive = Color(nsColor: NSColor(name: "GitFuseBlue") { appearance in
        appearance.bestMatch(from: [.darkAqua, .vibrantDark]) != nil
            ? NSColor(srgbRed: 90 / 255, green: 166 / 255, blue: 1, alpha: 1)
            : NSColor(srgbRed: 11 / 255, green: 107 / 255, blue: 216 / 255, alpha: 1)
    })
}

/// The GitFuse mark (docs/design board 10): three strands, a parent and its submodules, fuse into one line that ends
/// in a commit node. Drawn from the board's 100-unit geometry, with its thicker strokes at small sizes.
struct AppGlyph: View {
    var size: CGFloat

    /// The board's stroke width (in 100 units): 10 at 16 px, 8.5 at 32 px, 7.5 from 64 px.
    static func strokeWidth(for size: CGFloat) -> CGFloat {
        size <= 24 ? 10 : size <= 48 ? 8.5 : 7.5
    }

    var body: some View {
        Canvas { context, canvas in
            context.scaleBy(x: canvas.width / 100, y: canvas.height / 100)
            let square = Path(roundedRect: CGRect(x: 0, y: 0, width: 100, height: 100), cornerRadius: 22.5, style: .continuous)
            context.fill(square, with: .linearGradient(Gradient(colors: [Brand.sparkTop, Brand.sparkBottom]),
                                                       startPoint: CGPoint(x: 50, y: 0), endPoint: CGPoint(x: 50, y: 100)))
            context.stroke(Path(roundedRect: CGRect(x: 0.5, y: 0.5, width: 99, height: 99), cornerRadius: 22, style: .continuous),
                           with: .color(.white.opacity(0.18)), lineWidth: 1)
            let style = StrokeStyle(lineWidth: Self.strokeWidth(for: size), lineCap: .round)
            let strands = Path { path in
                path.move(to: CGPoint(x: 22, y: 30))
                path.addCurve(to: CGPoint(x: 62, y: 50), control1: CGPoint(x: 42, y: 30), control2: CGPoint(x: 44, y: 50))
                path.move(to: CGPoint(x: 22, y: 70))
                path.addCurve(to: CGPoint(x: 62, y: 50), control1: CGPoint(x: 42, y: 70), control2: CGPoint(x: 44, y: 50))
            }
            context.stroke(strands, with: .color(.white.opacity(0.7)), style: style)
            context.stroke(Path { $0.move(to: CGPoint(x: 22, y: 50)); $0.addLine(to: CGPoint(x: 64, y: 50)) }, with: .color(.white), style: style)
            context.fill(Path(ellipseIn: CGRect(x: 73 - 10.5, y: 50 - 10.5, width: 21, height: 21)), with: .color(.white))
            context.fill(Path(ellipseIn: CGRect(x: 73 - 4.2, y: 50 - 4.2, width: 8.4, height: 8.4)), with: .color(Brand.fuseBlue))
        }
        .frame(width: size, height: size)
        .shadow(color: Brand.sparkBottom.opacity(0.28), radius: size * 0.05, y: size * 0.06)
        .shadow(color: .black.opacity(0.12), radius: size * 0.007, y: size * 0.007)
        .accessibilityHidden(true)
    }
}

/// The wordmark: "Git" Semibold, "Fuse" Heavy in Fuse Blue (Night Blue in dark mode), tracking −2.5%.
struct Wordmark: View {
    var size: CGFloat

    var body: some View {
        let fuse = Text("Fuse").fontWeight(.heavy).foregroundStyle(Brand.fuseBlueAdaptive)
        Text("\(Text("Git").fontWeight(.semibold))\(fuse)")
            .font(.system(size: size))
            .tracking(-0.025 * size)
            .accessibilityLabel("GitFuse")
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
