import GitFuseCore
import SwiftUI

/// The changes list and the diff side by side, with a draggable divider (board 1, middle and right columns).
///
/// A SwiftUI split rather than `HSplitView`, which ignores the toolbar's safe area (see `DrawerSplit`).
struct ChangesWorkspace: View {
    @Bindable var session: ProjectSession
    @State private var selection: Set<ChangeID> = []
    @SceneStorage("changesListWidth") private var listWidth = 340.0
    @State private var dragStartWidth: Double?

    private let minimumList = 250.0
    private let minimumDetail = 360.0

    var body: some View {
        VStack(spacing: 0) {
            // One line at a time, most urgent first, so the list keeps its room: an operation to finish, then the
            // submodule suggestion, then what's new on the remote.
            if !(session.status?.operations.isEmpty ?? true) {
                OperationBanner(session: session)
            } else if session.visibleSuggestion != nil {
                SubmoduleSuggestionBanner(session: session)
            } else {
                WhatsNewBanner(session: session)
            }
            split
        }
    }

    private var split: some View {
        GeometryReader { geometry in
            let maximum = max(minimumList, geometry.size.width - minimumDetail)
            let width = min(max(listWidth, minimumList), maximum)
            HStack(spacing: 0) {
                ChangesListView(session: session, selection: $selection)
                    .frame(width: width)
                handle(maximum: maximum)
                ChangeDetailView(session: session, selection: selection)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        #if DEBUG
        .task {
            // DebugHarness: GITFUSE_DEBUG_SELECT_CHANGE=<project>:<repo path>:<file path or pointer:submodule path>.
            let parts = (ProcessInfo.processInfo.environment["GITFUSE_DEBUG_SELECT_CHANGE"] ?? "")
                .split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3, parts[0] == session.name else { return }
            let isPointer = parts[2].hasPrefix("pointer/")
            let id = ChangeID(repository: parts[1], path: isPointer ? String(parts[2].dropFirst(8)) : parts[2], isPointer: isPointer)
            selection = [id]
            // GITFUSE_DEBUG_STAGE_SELECTED=1: once status is in, stage the selected row the way its checkbox does.
            guard ProcessInfo.processInfo.environment["GITFUSE_DEBUG_STAGE_SELECTED"] != nil else { return }
            for _ in 0..<50 where session.status?.refreshedAt == nil { try? await Task.sleep(for: .milliseconds(100)) }
            guard let snapshot = session.status,
                  let row = ChangeSections.build(snapshot, rootName: session.name, selection: nil, filter: "")
                      .flatMap(\.rows).first(where: { $0.id == id })
            else { return }
            session.setStaged([row], staged: true)
        }
        .task {
            // GITFUSE_DEBUG_SHOW_DISCARD=<project>[:<filter>]: types the filter, then opens the Discard All Changes…
            // sheet for what the list shows (it doesn't confirm it).
            let spec = (ProcessInfo.processInfo.environment["GITFUSE_DEBUG_SHOW_DISCARD"] ?? "")
                .split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard spec.first == session.name else { return }
            if spec.count == 2 { session.changesFilter = spec[1] }
            for _ in 0..<50 where session.status?.refreshedAt == nil { try? await Task.sleep(for: .milliseconds(100)) }
            session.requestDiscardAll()
        }
        .task {
            // GITFUSE_DEBUG_COMMIT=<project>:<message> types the message and opens the plan. With
            // GITFUSE_DEBUG_COMMIT_RUN=<branch> it also fixes detached HEADs with that branch name and presses Run.
            let environment = ProcessInfo.processInfo.environment
            guard let spec = environment["GITFUSE_DEBUG_COMMIT"], spec.hasPrefix(session.name + ":") else { return }
            for _ in 0..<50 where session.status?.refreshedAt == nil { try? await Task.sleep(for: .milliseconds(100)) }
            if environment["GITFUSE_DEBUG_STAGE_SELECTED"] != nil {
                // Wait for the staging above to show up in status.
                for _ in 0..<60 where !(session.status?.statuses.values.contains { $0.changes.contains { $0.staging != .none } } ?? false) {
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
            session.commitMessage = String(spec.dropFirst(session.name.count + 1))
            session.beginCommit()
            for _ in 0..<80 where session.commitFlow == nil { try? await Task.sleep(for: .milliseconds(100)) }
            guard let branch = environment["GITFUSE_DEBUG_COMMIT_RUN"], let flow = session.commitFlow else { return }
            for _ in 0..<50 where flow.phase != .review { try? await Task.sleep(for: .milliseconds(100)) }
            try? await Task.sleep(for: .seconds(2))
            for item in flow.draft?.items ?? [] {
                if case .detachedHead(let repository, _) = item.kind, item.level == .blocked {
                    flow.request.detachedFixes[repository] = .createBranch(branch)
                }
            }
            await flow.run()
        }
        .task {
            // GITFUSE_DEBUG_SYNC=<project>:pull|push|sync|update|setup[:run] opens that sheet for the sidebar selection
            // (and presses its run button).
            let parts = (ProcessInfo.processInfo.environment["GITFUSE_DEBUG_SYNC"] ?? "").split(separator: ":").map(String.init)
            guard parts.count >= 2, parts[0] == session.name else { return }
            for _ in 0..<50 where session.status?.refreshedAt == nil { try? await Task.sleep(for: .milliseconds(100)) }
            let kinds: [String: SyncFlow.Kind] = ["pull": .pull, "push": .push, "sync": .sync, "update": .update, "setup": .setUp]
            session.beginSync(kinds[parts[1]] ?? .push)
            guard parts.count == 3, parts[2] == "run", let flow = session.syncFlow else { return }
            for _ in 0..<100 where flow.phase != .review { try? await Task.sleep(for: .milliseconds(100)) }
            try? await Task.sleep(for: .seconds(2))
            await flow.run()
        }
        #endif
        .onChange(of: session.status?.refreshedAt) {
            // Drop selected rows that disappeared (committed, discarded, or changed back).
            guard let snapshot = session.status, !selection.isEmpty else { return }
            let present = Set(ChangeSections.build(snapshot, rootName: session.name, selection: nil, filter: "")
                .flatMap(\.rows).map(\.id))
            let kept = selection.intersection(present)
            if kept != selection { selection = kept }
        }
    }

    private func handle(maximum: Double) -> some View {
        Rectangle()
            .fill(Color(nsColor: .separatorColor))
            .frame(width: 1)
            .padding(.horizontal, 3)
            .contentShape(Rectangle())
            .pointerStyle(.frameResize(position: .trailing))
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let start = dragStartWidth ?? listWidth
                        dragStartWidth = start
                        listWidth = min(max(start + value.translation.width, minimumList), maximum)
                    }
                    .onEnded { _ in dragStartWidth = nil }
            )
            .accessibilityLabel("Resize changes list")
    }
}
