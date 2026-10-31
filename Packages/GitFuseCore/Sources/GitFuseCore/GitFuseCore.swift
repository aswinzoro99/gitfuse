/// GitFuseCore holds all of GitFuse's git logic.
///
/// Rules (see CLAUDE.md): no SwiftUI/AppKit imports, all git goes through `GitRunner` (Phase 1),
/// and every invocation produces a `CommandRecord`.
public enum GitFuseCore {
    public static let version = "0.1.0"
}
