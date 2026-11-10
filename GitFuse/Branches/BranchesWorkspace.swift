import AppKit
import GitFuseCore
import SwiftUI

/// What can be dragged (or picked with the first of two clicks) in the Branches view.
enum BranchDragItem: Hashable {
    case branch(BranchInfo)
    case commit(CommitSummary)
    case submodule(String)

    /// Drag payload (plain text, so no custom pasteboard type is needed).
    var payload: String {
        switch self {
        case .branch(let branch): "gitfuse-branch:\(branch.id)"
        case .commit(let commit): "gitfuse-commit:\(commit.hash)"
        case .submodule(let path): "gitfuse-submodule:\(path)"
        }
    }
}

/// Branches (board 4): local and remote branches as cards. Drag one onto another (or click one, then another) for
/// merge / rebase / fast-forward / push / update; drag a commit onto the current branch to cherry-pick; drag a
/// submodule onto "Latest on remote" to bump its pointer. Every gesture opens a plan card first.
struct BranchesWorkspace: View {
    let session: ProjectSession
    @State private var branches: [BranchInfo] = []
    @State private var picked: BranchDragItem?
    @State private var focusBranch: BranchInfo?
    @State private var commits: [CommitSummary] = []
    @State private var menu: DropMenu?
    @State private var targeted: String?
    @State private var tags: [TagInfo] = []
    @State private var isLoading = false
    @SceneStorage("branchBoardShowsHelp") private var showsGestureHelp = false

    private var repository: String {
        if case .repository(let path) = session.selection, session.graph?[path]?.isInitialized == true { return path }
        return ""
    }

    private var repositoryName: String { repository.isEmpty ? session.name : repository }

    /// Reload when the repository, HEAD, any branch tip (refs revision) or remote refs change.
    private var reloadKey: String {
        let status = session.status?.statuses[repository]
        return "\(repository)|\(status?.headCommit ?? "")|\(status?.branch ?? "")|\(session.status?.revisions[repository] ?? 0)"
            + "|\(session.status?.lastFetched[repository]?.timeIntervalSince1970 ?? 0)"
    }

    var body: some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    if let picked { pickedBanner(picked) }
                    HStack(alignment: .top, spacing: 16) {
                        column("Local", branches.filter { $0.kind == .local })
                        column(remoteTitle, branches.filter { $0.kind == .remote })
                    }
                    tagsSection
                    commitsSection
                    submodulesSection
                }
                .padding(18)
            }
            .frame(maxWidth: .infinity)
            if showsGestureHelp {
                Divider()
                GestureHelp()
                    .frame(width: 270)
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .task(id: reloadKey) { await load() }
        .onKeyPress(.escape) {
            guard picked != nil else { return .ignored }
            picked = nil
            return .handled
        }
    }

    private var remoteTitle: String {
        let fetched = session.status?.lastFetched[repository].map { " · fetched \(Format.lastOpened($0))" } ?? ""
        return "Remote\(fetched)"
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text("Branch Board").font(.title3.weight(.semibold))
            Text(repositoryName).foregroundStyle(.secondary)
            if isLoading { ProgressView().controlSize(.small) }
            Spacer()
            Button {
                showsGestureHelp.toggle()
            } label: {
                Image(systemName: "questionmark.circle")
            }
            .buttonStyle(.borderless)
            .help(showsGestureHelp ? "Hide the drag gestures" : "Show what each drag does")
            .accessibilityLabel("Drag gestures help")
            Button {
                session.show(.checkoutRevision(repository: repository, revision: ""))
            } label: {
                Label("Checkout Tag or Revision…", systemImage: "scope")
            }
            .help("Check out any commit, tag or branch by name or hash")
            Button {
                session.show(.newBranch(repository: repository, startPoint: nil))
            } label: {
                Label("New Branch…", systemImage: "plus")
            }
            .keyboardShortcut("b", modifiers: [.command, .shift])
            .help("Create a branch here (⇧⌘B)")
        }
    }

    private func pickedBanner(_ item: BranchDragItem) -> some View {
        HStack {
            Image(systemName: "hand.point.up.left")
            Text("Source picked: \(label(item)). Now click a target.")
            Spacer()
            Button("Cancel") { picked = nil }.keyboardShortcut(.cancelAction)
        }
        .font(.callout)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.12)))
    }

    // MARK: Columns

    private func column(_ title: String, _ items: [BranchInfo]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(title) · \(items.count)").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            if items.isEmpty {
                Text(title.hasPrefix("Local") ? "No local branches" : "No remote branches (fetch to see them)")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(items) { branch in
                BranchCard(branch: branch, isTargeted: targeted == branch.id, isPicked: picked == .branch(branch),
                           isFocused: focusBranch?.id == branch.id)
                    .draggable(BranchDragItem.branch(branch).payload)
                    .dropDestination(for: String.self) { payloads, _ in
                        guard let payload = payloads.first, let source = item(for: payload) else { return false }
                        openMenu(source: source, target: .branch(branch))
                        return true
                    } isTargeted: { targeted = $0 ? branch.id : (targeted == branch.id ? nil : targeted) }
                    .onTapGesture(count: 2) { if branch.kind == .local, !branch.isHead { present(.switchTo(branch: branch.name)) } }
                    .onTapGesture { tapped(.branch(branch)) }
                    .contextMenu { contextMenu(branch) }
                    .popover(item: menuBinding(for: branch.id), arrowEdge: .trailing) { menu in
                        DropMenuView(menu: menu, session: session, repository: repository) { action in
                            self.menu = nil
                            present(action)
                        }
                    }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func menuBinding(for id: String) -> Binding<DropMenu?> {
        Binding(get: { menu?.targetID == id ? menu : nil }, set: { if $0 == nil, menu?.targetID == id { menu = nil } })
    }

    private func contextMenu(_ branch: BranchInfo) -> some View {
        BranchMenuItems(branch: branch, branches: branches, repository: repository, session: session)
    }

    // MARK: Tags

    @ViewBuilder
    private var tagsSection: some View {
        if !tags.isEmpty {
            let remote = ProjectSession.defaultRemote(branches)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("Tags · \(tags.count)").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    Text("right-click a tag to check it out, push or delete it").font(.subheadline).foregroundStyle(.secondary)
                }
                FlowLayout(spacing: 8, lineSpacing: 8) {
                    ForEach(tags.prefix(60)) { tag in
                        HStack(spacing: 5) {
                            Image(systemName: "tag").foregroundStyle(.orange)
                            Text(tag.name).font(.callout.monospaced().weight(.semibold))
                            Text(tag.commit.prefix(7)).font(.subheadline.monospaced()).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 7).strokeBorder(Color(nsColor: .separatorColor)))
                        .contentShape(Rectangle())
                        .help("\(tag.isAnnotated ? "Annotated tag" : "Tag") on \(tag.commit.prefix(7)): \(tag.subject)")
                        .contextMenu { TagMenuItems(tag: tag, remote: remote, repository: repository, session: session) }
                    }
                    if tags.count > 60 {
                        Text("+\(tags.count - 60) more in History").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    // MARK: Commits and submodules

    @ViewBuilder
    private var commitsSection: some View {
        if let focus = focusBranch, !focus.isHead, let head = branches.first(where: \.isHead) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("Commits on \(focus.name) not on \(head.name)").font(.subheadline.weight(.semibold))
                    Text("drag one onto \(head.name) to cherry-pick").font(.subheadline).foregroundStyle(.secondary)
                }
                if commits.isEmpty {
                    Text("None: \(head.name) already has everything on \(focus.name).").font(.callout).foregroundStyle(.secondary)
                }
                FlowLayout(spacing: 8, lineSpacing: 8) {
                    ForEach(commits) { commit in
                        HStack(spacing: 6) {
                            Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
                            Text(commit.shortHash).font(.subheadline.monospaced()).foregroundStyle(.secondary)
                            Text(commit.subject).lineLimit(1)
                        }
                        .font(.callout)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 8).strokeBorder(picked == .commit(commit) ? Color.accentColor : Color(nsColor: .separatorColor)))
                        .draggable(BranchDragItem.commit(commit).payload)
                        .onTapGesture { tapped(.commit(commit)) }
                        .contextMenu {
                            Button("Cherry-pick onto \(head.name)") { present(.cherryPick(commit: commit.hash, subject: commit.subject)) }
                            Button("New Branch Here…") { session.show(.newBranch(repository: repository, startPoint: commit.hash)) }
                            Button("Copy Hash") { Pasteboard.copy(commit.hash) }
                        }
                    }
                }
            }
            .task(id: focus.id + "|" + (head.commit)) {
                guard let runner = session.appModelRunner else { return }
                commits = await BranchLoader.commitsNotOnHead(focus.name, repository: repository, root: session.root, runner: runner,
                                                              action: ActionContext(.background("Commits on \(focus.name)"), recorder: session.log))
            }
        }
    }

    @ViewBuilder
    private var submodulesSection: some View {
        let children = (session.graph?[repository]?.children ?? []).filter { session.graph?[$0]?.isInitialized == true }
        if !children.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("Submodules").font(.subheadline.weight(.semibold))
                    Text("drag a submodule onto “Latest on remote” to bump it").font(.subheadline).foregroundStyle(.secondary)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 10)], spacing: 10) {
                    ForEach(children, id: \.self) { child in
                        submoduleCard(child)
                    }
                    latestDropZone
                }
            }
        }
    }

    private func submoduleCard(_ path: String) -> some View {
        let status = session.status?.statuses[path]
        let report = session.status?.pointers[path]
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(session.graph?[path]?.pathInParent ?? path).fontWeight(.semibold)
                Spacer()
                if let report { PointerHealthLabel(health: report.health).font(.subheadline) }
            }
            Text(newerText(status)).font(.subheadline).foregroundStyle((status?.behind ?? 0) > 0 ? .orange : .secondary)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).strokeBorder(picked == .submodule(path) ? Color.accentColor : Color(nsColor: .separatorColor)))
        .draggable(BranchDragItem.submodule(path).payload)
        .onTapGesture { tapped(.submodule(path)) }
        .contextMenu {
            Button("Update to Latest Remote Commit") { bump(path) }.disabled((status?.behind ?? 0) == 0)
        }
    }

    private func newerText(_ status: RepoStatus?) -> String {
        guard let status else { return "" }
        guard let upstream = status.upstream, let behind = status.behind else {
            return status.isDetached ? "detached: no upstream to compare with" : "no upstream"
        }
        return behind == 0 ? "Checked out = latest on \(upstream)" : "\(upstream) has \(behind) newer commit\(behind == 1 ? "" : "s")"
    }

    private var latestDropZone: some View {
        VStack(spacing: 4) {
            Image(systemName: "arrow.up")
            Text("Latest on remote").fontWeight(.semibold)
            Text("drop to update").font(.subheadline)
        }
        .foregroundStyle(Color.accentColor)
        .frame(maxWidth: .infinity, minHeight: 60)
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(targeted == "latest" ? 0.18 : 0.06)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 1, dash: [5, 3])))
        .dropDestination(for: String.self) { payloads, _ in
            guard let payload = payloads.first, case .submodule(let path)? = item(for: payload) else { return false }
            bump(path)
            return true
        } isTargeted: { targeted = $0 ? "latest" : (targeted == "latest" ? nil : targeted) }
        .onTapGesture {
            if case .submodule(let path)? = picked { bump(path); picked = nil }
        }
    }

    // MARK: Gestures

    private func item(for payload: String) -> BranchDragItem? {
        if payload.hasPrefix("gitfuse-branch:") {
            let id = String(payload.dropFirst("gitfuse-branch:".count))
            return branches.first { $0.id == id }.map(BranchDragItem.branch)
        }
        if payload.hasPrefix("gitfuse-commit:") {
            let hash = String(payload.dropFirst("gitfuse-commit:".count))
            return commits.first { $0.hash == hash }.map(BranchDragItem.commit)
        }
        if payload.hasPrefix("gitfuse-submodule:") { return .submodule(String(payload.dropFirst("gitfuse-submodule:".count))) }
        return nil
    }

    /// Two-click: the first click picks a source, the second (on a target) opens the same menu a drop does.
    private func tapped(_ item: BranchDragItem) {
        if case .branch(let branch) = item { focusBranch = branch }
        guard let source = picked else {
            picked = item
            return
        }
        picked = nil
        guard source != item, case .branch(let target) = item else { return }
        openMenu(source: source, target: .branch(target))
    }

    private func openMenu(source: BranchDragItem, target: BranchDragItem) {
        guard case .branch(let targetBranch) = target else { return }
        let actions = Self.actions(source: source, target: targetBranch, branches: branches)
        guard !actions.isEmpty else {
            NSSound.beep()
            return
        }
        menu = DropMenu(targetID: targetBranch.id, title: "\(label(source)) → \(targetBranch.name)", actions: actions)
    }

    private func label(_ item: BranchDragItem) -> String {
        switch item {
        case .branch(let branch): branch.name
        case .commit(let commit): commit.shortHash
        case .submodule(let path): path
        }
    }

    /// What dropping `source` on `target` can do, most likely first.
    static func actions(source: BranchDragItem, target: BranchInfo, branches: [BranchInfo]) -> [BranchAction] {
        switch source {
        case .branch(let branch):
            if target.kind == .local {
                let isUpstream = target.upstream == branch.name
                if target.isHead {
                    var actions: [BranchAction] = []
                    if isUpstream { actions.append(.update(branch: target.name, from: branch.name, isCurrent: true)) }
                    actions += [.merge(source: branch.name), .rebase(onto: branch.name)]
                    if !isUpstream { actions.append(.fastForward(to: branch.name)) }
                    return actions
                }
                return isUpstream ? [.update(branch: target.name, from: branch.name, isCurrent: false)]
                    : [.switchAndMerge(source: branch.name, target: target.name)]
            }
            // Onto a remote branch: push the local branch there.
            guard branch.kind == .local, let remote = target.remoteName, let remoteBranch = target.nameOnRemote else { return [] }
            return [.push(branch: branch.name, remote: remote, remoteBranch: remoteBranch, setUpstream: branch.upstream == nil)]
        case .commit(let commit):
            return target.isHead ? [.cherryPick(commit: commit.hash, subject: commit.subject)] : []
        case .submodule:
            return []
        }
    }

    private func present(_ action: BranchAction) {
        session.present(action, in: repository)
    }

    private func bump(_ path: String) {
        guard let node = session.graph?[path], let parent = node.parentPath else { return }
        present(.bumpSubmodule(submodule: path, pathInParent: node.pathInParent, parent: parent))
    }

    private func load() async {
        guard let runner = session.appModelRunner else { return }
        isLoading = true
        defer { isLoading = false }
        let context = ActionContext(.background("Load branches of \(repositoryName)"), recorder: session.log)
        branches = await BranchLoader.load(repository: repository, root: session.root, runner: runner, action: context)
        tags = await TagLoader.load(repository: repository, root: session.root, runner: runner, action: context)
        if let focus = focusBranch { focusBranch = branches.first { $0.id == focus.id } }
        if focusBranch == nil { focusBranch = branches.first { $0.kind == .local && !$0.isHead } ?? branches.first { !$0.isHead } }
        #if DEBUG
        // GITFUSE_DEBUG_BRANCH_MERGE=<branch>: opens the plan card for merging that branch into the current one.
        if let source = ProcessInfo.processInfo.environment["GITFUSE_DEBUG_BRANCH_MERGE"], session.actionPlan == nil,
           branches.contains(where: { $0.name == source }) {
            present(.merge(source: source))
        }
        #endif
    }
}

// MARK: - Pieces

struct DropMenu: Identifiable {
    let id = UUID()
    let targetID: String
    let title: String
    let actions: [BranchAction]
}

/// The menu a drop (or a two-click) opens: each possible action with GitFuse's prediction.
private struct DropMenuView: View {
    let menu: DropMenu
    let session: ProjectSession
    let repository: String
    let choose: (BranchAction) -> Void
    @State private var predictions: [BranchAction: ActionPrediction] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(menu.title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.top, 8)
            ForEach(Array(menu.actions.enumerated()), id: \.offset) { index, action in
                Button {
                    choose(action)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title(action)).fontWeight(.semibold)
                        Text(action.summary).font(.subheadline).foregroundStyle(.secondary)
                        if let prediction = predictions[action] { PredictionLabel(prediction: prediction).font(.subheadline) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(RoundedRectangle(cornerRadius: 6).fill(index == 0 ? Color.accentColor.opacity(0.1) : .clear))
                .keyboardShortcut(index == 0 ? .defaultAction : nil)
            }
            Spacer().frame(height: 6)
        }
        .padding(4)
        .frame(width: 380)
        .task {
            guard let runner = session.appModelRunner else { return }
            for action in menu.actions {
                predictions[action] = await BranchPlanner.predict(action, repository: repository, root: session.root, runner: runner,
                                                                  context: ActionContext(.background("Predict"), recorder: session.log))
            }
        }
    }

    private func title(_ action: BranchAction) -> String { action.menuTitle }
}

private struct BranchCard: View {
    let branch: BranchInfo
    let isTargeted: Bool
    let isPicked: Bool
    let isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary).font(.subheadline)
                Text(branch.name).font(.callout.monospaced().weight(.semibold)).lineLimit(1).truncationMode(.middle)
                if branch.isHead {
                    Text("HEAD").font(.caption2.weight(.bold)).foregroundStyle(.white)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Capsule().fill(Color.accentColor))
                }
                Spacer()
                counts
            }
            Text("\(branch.subject) · \(branch.author) · \(branch.date.formatted(.relative(presentation: .named)))")
                .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 9).fill(isTargeted ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.03)))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(border, lineWidth: isTargeted || isPicked || branch.isHead ? 2 : 1))
        .contentShape(Rectangle())
        .help(branch.kind == .local ? "Drag onto another branch to merge, rebase or fast-forward, or onto a remote branch to push. Double-click to switch."
              : "Drag onto a local branch to update or merge it.")
    }

    private var border: Color {
        if isTargeted || isPicked { return .accentColor }
        if branch.isHead { return .accentColor.opacity(0.6) }
        return isFocused ? Color.primary.opacity(0.25) : Color(nsColor: .separatorColor)
    }

    @ViewBuilder
    private var counts: some View {
        if branch.kind == .local {
            if branch.upstream == nil {
                Text("local only").font(.subheadline).foregroundStyle(.secondary)
            } else if let label = branch.syncLabel {
                Text(label).font(.subheadline.monospacedDigit()).foregroundStyle(.blue).help(branch.syncHelp)
            } else {
                Text(branch.ahead == nil ? "remote branch gone" : "up to date").font(.subheadline).foregroundStyle(.secondary).help(branch.syncHelp)
            }
        }
    }
}

private struct GestureHelp: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Drag gestures").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                gesture("arrow.triangle.merge", "Branch → branch", "Merge, rebase or fast-forward")
                gesture("arrow.up.to.line", "Local → its remote", "Push")
                gesture("arrow.down.to.line", "Remote → its local", "Update (fast-forward)")
                gesture("point.topleft.down.to.point.bottomright.curvepath", "Commit → current branch", "Cherry-pick")
                gesture("arrow.up", "Submodule → Latest on remote", "Update it to the newest commit")
                Divider()
                Text("No dragging? Two clicks").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                Text("Click a branch, then its target (Esc cancels). Right-click a card for its actions; double-click to checkout.")
                    .font(.callout).foregroundStyle(.secondary)
                Text("Either way, a plan card with the exact commands appears before anything runs.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .padding(16)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func gesture(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).frame(width: 28, height: 28).background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.semibold)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .font(.callout)
    }
}
