import GitFuseCore
import SwiftUI

/// The repo tree (board 1, left column): "All repos", then the root with its submodules nested at every depth.
/// Each row shows the changed-file count, branch (or a Detached chip), ↑↓ against the upstream, and pointer health.
struct RepoSidebar: View {
    @Bindable var session: ProjectSession
    @State private var collapsed: Set<String> = []

    var body: some View {
        List(selection: $session.selection) {
            Section("Repositories") {
                AllReposRow(session: session)
                    .tag(SidebarSelection.all)
                if session.graph != nil {
                    RepoTreeNode(path: "", session: session, collapsed: $collapsed)
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            SidebarFooter(session: session)
        }
        .navigationSplitViewColumnWidth(min: 250, ideal: 300, max: 420)
    }
}

private struct AllReposRow: View {
    let session: ProjectSession

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "list.bullet")
                .foregroundStyle(.secondary)
                .frame(width: 16)
            Text("All repos")
                .fontWeight(.semibold)
            Spacer(minLength: 4)
            if let health = session.health {
                Text(health.changedPaths == 1 ? "1 change" : "\(health.changedPaths) changes")
                    .font(.subheadline.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color.secondary.opacity(0.15)))
            }
        }
        .padding(.vertical, 3)
    }
}

/// A repository row and, below it, its submodules (expanded unless the owner collapsed them).
private struct RepoTreeNode: View {
    let path: String
    let session: ProjectSession
    @Binding var collapsed: Set<String>

    var body: some View {
        if let node = session.graph?[path] {
            if node.children.isEmpty {
                RepoRow(node: node, session: session)
                    .tag(SidebarSelection.repository(path))
            } else {
                DisclosureGroup(isExpanded: expanded) {
                    ForEach(node.children, id: \.self) { child in
                        RepoTreeNode(path: child, session: session, collapsed: $collapsed)
                    }
                } label: {
                    RepoRow(node: node, session: session)
                        .tag(SidebarSelection.repository(path))
                }
            }
        }
    }

    private var expanded: Binding<Bool> {
        Binding {
            !collapsed.contains(path)
        } set: { isExpanded in
            if isExpanded { collapsed.remove(path) } else { collapsed.insert(path) }
        }
    }
}

private struct RepoRow: View {
    let node: RepoNode
    let session: ProjectSession

    var body: some View {
        let snapshot = session.status
        let status = snapshot?.statuses[node.path]
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Image(systemName: node.isInitialized ? "folder" : "folder.badge.questionmark")
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
                Text(node.isRoot ? session.name : node.pathInParent)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                if session.settings.isLeftAlone(node.path) {
                    Image(systemName: "pause.circle")
                        .foregroundStyle(.secondary)
                        .help("Left alone in Project Settings: GitFuse shows it but never fetches, pulls, commits or pushes it.")
                        .accessibilityLabel("Left alone")
                }
                if let status, status.changedPaths > 0 {
                    CountBadge(count: status.changedPaths, tint: status.conflicted > 0 ? .red : .secondary)
                        .help(changesHelp(status))
                }
            }
            detailLine(snapshot: snapshot, status: status)
                .font(.subheadline)
                .padding(.leading, 21)
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func detailLine(snapshot: ProjectStatusSnapshot?, status: RepoStatus?) -> some View {
        if !node.isInitialized {
            Label("not initialized", systemImage: "circle.dashed")
                .labelStyle(TightLabelStyle())
                .foregroundStyle(.secondary)
                .help("Never initialized, so GitFuse can't look inside. Select it to see the command that initializes it.")
        } else if let failure = snapshot?.failures[node.path] {
            Label("can't read status", systemImage: "xmark.octagon")
                .labelStyle(TightLabelStyle())
                .foregroundStyle(.red)
                .help("git said: \(failure)")
        } else if let status {
            HStack(spacing: 6) {
                if status.isDetached {
                    DetachedChip(commit: status.headCommit)
                        .fixedSize()
                } else {
                    Label(status.branch ?? "", systemImage: "arrow.triangle.branch")
                        .labelStyle(TightLabelStyle())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .layoutPriority(-1)
                }
                if !status.isDetached {
                    AheadBehindLabel(status: status)  // a detached HEAD has nothing to compare with
                }
                Spacer(minLength: 4)
                trailing(snapshot: snapshot)
            }
        } else {
            Text("Reading status…")
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func trailing(snapshot: ProjectStatusSnapshot?) -> some View {
        if let snapshot {
            if node.isRoot {
                let toRecord = snapshot.childrenToRecord(of: "")
                if !toRecord.isEmpty {
                    Label("\(toRecord.count) with new commits", systemImage: "arrow.up.circle")
                        .labelStyle(TightLabelStyle())
                        .foregroundStyle(.orange)
                        .fixedSize()
                        .help("\(toRecord.joined(separator: ", ")) \(toRecord.count == 1 ? "has" : "have") commits "
                            + "\(session.name) doesn't record yet.")
                }
            } else if let report = snapshot.pointers[node.path] {
                PointerHealthLabel(health: report.health,
                                   explanation: snapshot.explanation(for: node.path, rootName: session.name)?.text)
                    .fixedSize()
            }
        }
    }

    private func changesHelp(_ status: RepoStatus) -> String {
        var parts: [String] = []
        if status.staged > 0 { parts.append("\(status.staged) staged") }
        if status.unstaged > 0 { parts.append("\(status.unstaged) modified") }
        if status.untracked > 0 { parts.append("\(status.untracked) untracked") }
        if status.conflicted > 0 { parts.append("\(status.conflicted) with conflicts") }
        return parts.joined(separator: " · ")
    }
}

/// Pointer-health legend and "Fetched 10:31 · git 2.54" (board 1, bottom of the sidebar).
private struct SidebarFooter: View {
    let session: ProjectSession
    @Environment(AppModel.self) private var appModel
    @AppStorage("showsPointerLegend") private var showsLegend = true

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let graph = session.graph, !graph.submodules.isEmpty {
                legend
            }
            HStack(spacing: 6) {
                if session.status?.isRefreshing == true {
                    ProgressView().controlSize(.mini)
                }
                Text(statusLine)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var legend: some View {
        VStack(alignment: .leading, spacing: 5) {
            Button {
                withAnimation(.snappy(duration: 0.2)) { showsLegend.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Text("Submodule status")
                        .font(.subheadline.weight(.semibold))
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.bold))
                        .rotationEffect(.degrees(showsLegend ? 90 : 0))
                    Spacer()
                }
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(showsLegend ? "Hide submodule status legend" : "Show submodule status legend")
            if showsLegend {
                ForEach(legendStates, id: \.self) { health in
                    Label {
                        // No fixedSize here: under the window's zero-width minimum-size pass it would wrap letter
                        // by letter and force the whole window thousands of points tall.
                        Text(PointerExplanation.legend(health))
                            .lineLimit(2)
                    } icon: {
                        Image(systemName: health.symbol)
                            .foregroundStyle(health.level.color)
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))
    }

    /// The three from the design, plus any other state currently in the tree.
    private var legendStates: [PointerHealth] {
        let present = Set(session.status?.pointers.values.map(\.health) ?? [])
        let base: Set<PointerHealth> = [.inSync, .submoduleAhead, .pointerUnpushed]
        return PointerHealth.allCases.filter { base.contains($0) || present.contains($0) }
    }

    private var statusLine: String {
        var parts: [String] = []
        if let fetched = session.status?.lastFetched[""] {
            parts.append("Fetched \(Format.lastOpened(fetched))")
        } else if session.status?.refreshedAt != nil {
            parts.append("Not fetched since cloning")
        }
        if let refreshed = session.status?.refreshedAt {
            parts.append("status \(Format.clock(refreshed))")
        }
        if let installation = appModel.installation {
            parts.append("git \(installation.version.major).\(installation.version.minor)")
        }
        return parts.joined(separator: " · ")
    }
}
