import GitFuseCore
import SwiftUI

/// Phase 0 placeholder: an empty window that proves the app links GitFuseCore.
struct ContentView: View {
    var body: some View {
        Text("GitFuse \(GitFuseCore.version)")
            .font(.callout)
            .foregroundStyle(.tertiary)
            .frame(minWidth: 900, maxWidth: .infinity, minHeight: 600, maxHeight: .infinity)
    }
}

#Preview {
    ContentView()
}
