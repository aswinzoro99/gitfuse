import GitFuseCore
import SwiftUI

/// The repo tree (board 1, left column): "All repos", then the root with its submodules nested at every depth.
/// One line per repository, like VS Code's repository list: name, branch, ↑↓ only when there's something to push or
/// pull, and the changed-file count. Anything else appears only when something is wrong (detached with changes,
/// not initialized, status unreadable); how a submodule's commit moved shows on its change, not here.
struct RepoSidebar: View {
    @Bindable var session: ProjectSession
    @State private var collapsed: Set<String> = []

    var body: some View {
        // The status line sits below the list, not over it, so rows never scroll under its text.
        VStack(spacing: 0) {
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
            Divider()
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
        HStack(spacing: 6) {
            Image(systemName: node.isInitialized ? "folder" : "folder.badge.questionmark")
                .foregroundStyle(.secondary)
                .frame(width: 16)
            Text(node.isRoot ? session.name : node.pathInParent)
                .fontWeight(.semibold)
                .lineLimit(1)
                .truncationMode(.middle)
                .layoutPriority(1)
            state(snapshot: snapshot, status: status)
                .font(.subheadline)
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
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    /// Branch and ↑↓ normally; otherwise the one thing that's wrong.
    @ViewBuilder
    private func state(snapshot: ProjectStatusSnapshot?, status: RepoStatus?) -> some View {
        if !node.isInitialized {
            Text("not initialized")
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .help("Never initialized, so GitFuse can't look inside. Select it to see the command that initializes it.")
        } else if let failure = snapshot?.failures[node.path] {
            Label("can't read status", systemImage: "xmark.octagon")
                .labelStyle(TightLabelStyle())
                .foregroundStyle(.red)
                .lineLimit(1)
                .help("git said: \(failure)")
        } else if let status {
            if status.isDetached {
                DetachedChip(commit: status.headCommit, hasChanges: status.changedPaths > 0, compact: true)
                    .fixedSize()
            } else {
                if let branch = status.branch {
                    Text(branch)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help("Branch \(branch)")
                }
                AheadBehindLabel(status: status, hidesZero: true)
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

/// "Fetched 10:31 · status 10:42 · git 2.54" (board 1, bottom of the sidebar).
private struct SidebarFooter: View {
    let session: ProjectSession
    @Environment(AppModel.self) private var appModel

    var body: some View {
        HStack(spacing: 6) {
            if session.status?.isRefreshing == true {
                ProgressView().controlSize(.mini)
            }
            Text(statusLine)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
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
