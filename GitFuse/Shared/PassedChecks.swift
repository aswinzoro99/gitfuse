import SwiftUI

/// "✓ 6 checks passed": one line on a plan card. Checks that found nothing don't need reading; click to list them.
/// Also used for notes that need no decision ("6 submodules left as they are").
struct PassedChecks: View {
    let checks: [(title: String, detail: String)]
    /// For notes that aren't passes ("6 left as they are"): another icon, colour and count text.
    var symbol = "checkmark.circle.fill"
    var tint = Color.green
    var summary: (Int) -> String = { "\($0) checks passed" }
    @State private var isExpanded = false

    var body: some View {
        if !checks.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    isExpanded.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: symbol).foregroundStyle(tint)
                        Text(checks.count == 1 ? checks[0].title : summary(checks.count))
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(checks.map(\.title).joined(separator: "\n"))
                if isExpanded {
                    ForEach(Array(checks.enumerated()), id: \.offset) { _, check in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(check.title)
                            Text(check.detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.leading, 22)
                    }
                }
            }
            .font(.callout)
        }
    }
}
