import GitFuseCore
import SwiftUI

/// The toolbar's branch button: click it for the branch popup (like Android Studio's): search, the common actions,
/// then every branch and tag; click one for what you can do with it. With submodules, the repository menu at the
/// top picks whose branches these are (the sidebar's selection by default).
struct ToolbarBranchButton: View {
    @Bindable var session: ProjectSession
    let label: String
    let help: String

    var body: some View {
        Button {
            session.showsBranchPopover.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.triangle.branch").font(.caption)
                Text(label).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help + "\nClick for branches and tags (⌥⌘B)")
        .accessibilityLabel("Branch \(label)")
        .popover(isPresented: $session.showsBranchPopover, arrowEdge: .bottom) {
            BranchPopover(session: session)
        }
    }
}

struct BranchPopover: View {
    let session: ProjectSession
    @State private var repository = ""
    @State private var search = ""
    @State private var branches: [BranchInfo] = []
    @State private var tags: [TagInfo] = []
    @State private var isLoading = true

    private var repositories: [String] {
        session.graph?.depthFirst.filter(\.isInitialized).map(\.path) ?? [""]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                SearchField(text: $search, prompt: "Search branches, tags and actions")
                if repositories.count > 1 {
                    Picker("Repository", selection: $repository) {
                        ForEach(repositories, id: \.self) { path in
                            Text(path.isEmpty ? "\(session.name) (parent)" : path).tag(path)
                        }
                    }
                    .controlSize(.small)
                }
            }
            .padding(12)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    actions
                    branchSection("Local", branches.filter { $0.kind == .local })
                    ForEach(remoteNames, id: \.self) { remote in
                        branchSection("Remote · \(remote)", branches.filter { $0.kind == .remote && $0.remoteName == remote })
                    }
                    tagSection
                    if isLoading { ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding() }
                }
                .padding(.vertical, 6)
            }
            .frame(height: 440)
            Divider()
            Text("Every action opens a plan card with the exact git commands first.")
                .font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal, 12).padding(.vertical, 8)
        }
        .frame(width: 380)
        .onAppear { repository = session.actionScope ?? "" }
        .task(id: repository) { await load() }
    }

    private var remoteNames: [String] {
        Array(Set(branches.compactMap(\.remoteName))).sorted { ($0 == "origin" ? 0 : 1, $0) < ($1 == "origin" ? 0 : 1, $1) }
    }

    private func matches(_ text: String) -> Bool {
        let query = search.trimmingCharacters(in: .whitespaces)
        return query.isEmpty || text.localizedCaseInsensitiveContains(query)
    }

    // MARK: Actions

    private struct QuickAction: Identifiable {
        let title: String
        let symbol: String
        let shortcut: String
        let run: @MainActor () -> Void
        var id: String { title }
    }

    private var quickActions: [QuickAction] {
        let name = session.repositoryName(repository)
        return [
            QuickAction(title: "Pull \(name)…", symbol: "arrow.down", shortcut: "⇧⌘P") { [session, repository] in
                session.showsBranchPopover = false
                session.beginSync(.pull, scope: .some(repository))
            },
            QuickAction(title: "Push \(name)…", symbol: "arrow.up", shortcut: "⇧⌘U") { [session, repository] in
                session.showsBranchPopover = false
                session.beginSync(.push, scope: .some(repository))
            },
            QuickAction(title: "New Branch…", symbol: "plus", shortcut: "") { [session, repository] in
                session.show(.newBranch(repository: repository, startPoint: nil))
            },
            QuickAction(title: "Check Out Tag or Revision…", symbol: "scope", shortcut: "") { [session, repository] in
                session.show(.checkoutRevision(repository: repository, revision: ""))
            },
            QuickAction(title: "Show History", symbol: "clock.arrow.circlepath", shortcut: "⌃⌘2") { [session, repository] in
                session.showHistory(in: repository)
            },
        ].filter { matches($0.title) }
    }

    @ViewBuilder
    private var actions: some View {
        let actions = quickActions
        ForEach(actions) { action in
            Button(action: action.run) {
                HStack(spacing: 8) {
                    Image(systemName: action.symbol).frame(width: 18).foregroundStyle(Color.accentColor)
                    Text(action.title)
                    Spacer()
                    Text(action.shortcut).font(.caption).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .contentShape(Rectangle())
            }
            .buttonStyle(PopoverRowStyle())
        }
        if !actions.isEmpty { Divider().padding(.vertical, 4) }
    }

    // MARK: Branches and tags

    @ViewBuilder
    private func branchSection(_ title: String, _ items: [BranchInfo]) -> some View {
        let shown = items.filter { matches($0.name) }
        if !shown.isEmpty {
            sectionTitle(title)
            ForEach(shown) { branch in
                Menu {
                    BranchMenuItems(branch: branch, branches: branches, repository: repository, session: session)
                } label: {
                    row(symbol: branch.isHead ? "checkmark" : branch.kind == .local ? "arrow.triangle.branch" : "cloud",
                        tint: branch.isHead ? .accentColor : branch.kind == .local ? .secondary : .purple,
                        name: branch.name, detail: detail(branch), isCurrent: branch.isHead)
                }
                .menuStyle(.button)
                .buttonStyle(PopoverRowStyle())
                .menuIndicator(.hidden)
            }
        }
    }

    @ViewBuilder
    private var tagSection: some View {
        let shown = tags.filter { matches($0.name) }
        if !shown.isEmpty {
            let remote = ProjectSession.defaultRemote(branches)
            sectionTitle("Tags")
            ForEach(shown.prefix(search.isEmpty ? 15 : 200)) { tag in
                Menu {
                    TagMenuItems(tag: tag, remote: remote, repository: repository, session: session)
                } label: {
                    row(symbol: "tag", tint: .orange, name: tag.name, detail: String(tag.commit.prefix(7)), isCurrent: false)
                }
                .menuStyle(.button)
                .buttonStyle(PopoverRowStyle())
                .menuIndicator(.hidden)
            }
            if search.isEmpty, shown.count > 15 {
                Text("\(shown.count - 15) more: type to search").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12)
            }
        }
    }

    private func detail(_ branch: BranchInfo) -> String {
        if branch.kind == .local {
            if branch.upstream == nil { return "local only" }
            if let ahead = branch.ahead, let behind = branch.behind, ahead + behind > 0 { return "↑\(ahead) ↓\(behind)" }
        }
        return ""
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 2)
    }

    private func row(symbol: String, tint: Color, name: String, detail: String, isCurrent: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).frame(width: 18).foregroundStyle(tint)
            Text(name).fontWeight(isCurrent ? .semibold : .regular).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 6)
            Text(detail).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .contentShape(Rectangle())
    }

    private func load() async {
        guard let runner = session.appModelRunner else { return }
        isLoading = true
        defer { isLoading = false }
        let context = ActionContext(.background("Load branches of \(session.repositoryName(repository))"), recorder: session.log)
        branches = await BranchLoader.load(repository: repository, root: session.root, runner: runner, action: context)
        tags = await TagLoader.load(repository: repository, root: session.root, runner: runner, action: context)
    }
}

/// A full-width row that highlights under the pointer, like a menu item.
private struct PopoverRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HoverHighlight(isPressed: configuration.isPressed) { configuration.label }
    }
}

private struct HoverHighlight<Content: View>: View {
    let isPressed: Bool
    @ViewBuilder let content: Content
    @State private var isHovered = false

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 5)
                .fill(isPressed || isHovered ? Color.accentColor.opacity(0.14) : .clear)
                .padding(.horizontal, 4))
            .onHover { isHovered = $0 }
    }
}
