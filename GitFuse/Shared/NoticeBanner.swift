import SwiftUI

/// One compact line above the changes list: what's going on, and the button that deals with it.
/// The Changes view shows at most one suggestion at a time, so the list keeps its room.
struct NoticeBanner<Actions: View>: View {
    let symbol: String
    let tint: Color
    let title: String
    let detail: String
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .foregroundStyle(tint)
                    .accessibilityHidden(true)
                Text(title)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                    .layoutPriority(1)
                Text(detail)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(detail)
                Spacer(minLength: 8)
                actions
            }
            .font(.callout)
            .controlSize(.small)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(tint.opacity(0.1))
            Divider()
        }
        .accessibilityElement(children: .contain)
    }
}
