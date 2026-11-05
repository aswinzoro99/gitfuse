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
    @State private var showsNewBranch = false
    @State private var isLoading = false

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
                    commitsSection
                    submodulesSection
                }
                .padding(18)
            }
            .frame(maxWidth: .infinity)
            Divider()
            GestureHelp()
                .frame(width: 270)
        }
        .background(Color(nsColor: .textBackgroundColor))
        .task(id: reloadKey) { await load() }
        .onKeyPress(.escape) {
            guard picked != nil else { return .ignored }
            picked = nil
            return .handled
        }
        .sheet(isPresented: $showsNewBranch) {
            NewBranchSheet(session: session, repository: repository, branches: branches, startPoint: focusBranch?.name) {
                showsNewBranch = false
            }
        }
    }

    private var remoteTitle: String {
        let fetched = session.status?.lastFetched[repository].map { " · fetched \(Format.lastOpened($0))" } ?? ""
        return "Remote\(fetched)"
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text("Branches").font(.title3.weight(.semibold))
            Text(repositoryName).foregroundStyle(.secondary)
            if isLoading { ProgressView().controlSize(.small) }
            Spacer()
            Button {
                showsNewBranch = true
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

    @ViewBuilder
    private func contextMenu(_ branch: BranchInfo) -> some View {
        let head = branches.first(where: \.isHead)
        if branch.kind == .local, !branch.isHead {
            Button("Switch to \(branch.name)") { present(.switchTo(branch: branch.name)) }
        }
        if branch.kind == .remote, let local = branch.nameOnRemote {
            if branches.contains(where: { $0.kind == .local && $0.name == local }) {
                Button("Update \(local) from \(branch.name)") {
                    present(.update(branch: local, from: branch.name, isCurrent: head?.name == local))
                }
            } else {
                Button("Check Out as \(local)") { present(.checkoutRemote(remoteBranch: branch.name, localName: local)) }
            }
        }
        if let head, !branch.isHead {
            Divider()
            Button("Merge \(branch.name) into \(head.name)") { present(.merge(source: branch.name)) }
            Button("Rebase \(head.name) onto \(branch.name)") { present(.rebase(onto: branch.name)) }
        }
        if branch.kind == .local {
            Divider()
            if let upstream = branch.upstream, (branch.ahead ?? 0) > 0 || branch.isHead {
                Button("Push to \(upstream)") {
                    let remote = upstream.split(separator: "/").first.map(String.init) ?? "origin"
                    present(.push(branch: branch.name, remote: remote, remoteBranch: String(upstream.dropFirst(remote.count + 1)),
                                  setUpstream: false))
                }
            } else if branch.upstream == nil {
                Button("Push as New Branch") { present(.push(branch: branch.name, remote: "origin", remoteBranch: branch.name, setUpstream: true)) }
            }
            if let upstream = branch.upstream, (branch.behind ?? 0) > 0 {
                Button("Update from \(upstream)") { present(.update(branch: branch.name, from: upstream, isCurrent: branch.isHead)) }
            }
        }
        Divider()
        Button("New Branch from Here…") {
            focusBranch = branch
            showsNewBranch = true
        }
        if branch.kind == .local, !branch.isHead {
            Button("Delete \(branch.name)…", role: .destructive) { present(.delete(branch: branch.name, force: false)) }
        }
        Button("Copy Name") { Pasteboard.copy(branch.name) }
    }

    // MARK: Commits and submodules

    @ViewBuilder
    private var commitsSection: some View {
        if let focus = focusBranch, !focus.isHead, let head = branches.first(where: \.isHead) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("Commits on \(focus.name) not on \(head.name)").font(.subheadline.weight(.semibold))
                    Text("drag one onto \(head.name) to cherry-pick").font(.caption).foregroundStyle(.secondary)
                }
                if commits.isEmpty {
                    Text("None: \(head.name) already has everything on \(focus.name).").font(.callout).foregroundStyle(.secondary)
                }
                FlowLayout(spacing: 8, lineSpacing: 8) {
                    ForEach(commits) { commit in
                        HStack(spacing: 6) {
                            Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
                            Text(commit.shortHash).font(.caption.monospaced()).foregroundStyle(.secondary)
                            Text(commit.subject).lineLimit(1)
                        }
                        .font(.callout)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 8).strokeBorder(picked == .commit(commit) ? Color.accentColor : Color(nsColor: .separatorColor)))
                        .draggable(BranchDragItem.commit(commit).payload)
                        .onTapGesture { tapped(.commit(commit)) }
                        .contextMenu {
                            Button("Cherry-pick onto \(head.name)") { present(.cherryPick(commit: commit.hash, subject: commit.subject)) }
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
                    Text("Submodule pointers").font(.subheadline.weight(.semibold))
                    Text("drag a submodule onto “Latest on remote” to bump it").font(.caption).foregroundStyle(.secondary)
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
                if let report { PointerHealthLabel(health: report.health).font(.caption) }
            }
            Text(newerText(status)).font(.caption).foregroundStyle((status?.behind ?? 0) > 0 ? .orange : .secondary)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).strokeBorder(picked == .submodule(path) ? Color.accentColor : Color(nsColor: .separatorColor)))
        .draggable(BranchDragItem.submodule(path).payload)
        .onTapGesture { tapped(.submodule(path)) }
        .contextMenu {
            Button("Bump to Latest on Remote") { bump(path) }.disabled((status?.behind ?? 0) == 0)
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
            Text("drop to bump pointer").font(.caption)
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
        let plan = BranchPlanner.plan(action, repository: repository, root: session.root, repositoryName: repositoryName)
        let model = ActionPlan(plan: plan, summary: Self.summary(action), notes: notes(for: action), session: session)
        if case .delete(let branch, false) = action {
            model.alternative = ("Delete Anyway…", { [session] in
                session.actionPlan = nil
                Task {
                    try? await Task.sleep(for: .milliseconds(300))
                    let force = BranchPlanner.plan(.delete(branch: branch, force: true), repository: repository, root: session.root,
                                                   repositoryName: repositoryName)
                    session.actionPlan = ActionPlan(plan: force, summary: "git refused because \(branch) has commits that aren't merged anywhere. "
                                                    + "Deleting it anyway can lose them.", session: session)
                }
            })
        }
        session.actionPlan = model
        Task {
            guard let runner = session.appModelRunner else { return }
            model.prediction = await BranchPlanner.predict(action, repository: repository, root: session.root, runner: runner,
                                                           context: ActionContext(.background("Predict \(plan.title)"), recorder: session.log))
        }
    }

    private func notes(for action: BranchAction) -> [String] {
        guard session.status?.statuses[repository]?.isClean == false else { return [] }
        switch action {
        case .switchTo, .switchAndMerge, .checkoutRemote, .merge, .rebase, .cherryPick:
            return ["You have uncommitted changes. git keeps them if they don't clash, and refuses otherwise (nothing is lost)."]
        default:
            return []
        }
    }

    static func summary(_ action: BranchAction) -> String {
        switch action {
        case .merge(let source): "Keeps both histories; adds a merge commit unless it's a fast-forward."
        case .rebase(let onto): "Puts your commits on top of \(onto), rewriting them. Only for commits you haven't pushed."
        case .fastForward(let to): "Moves the current branch to \(to). Only possible if it's strictly behind."
        case .switchAndMerge(_, let target): "Switches to \(target), then merges."
        case .push(let branch, let remote, _, let setUpstream): "Sends \(branch) to \(remote)\(setUpstream ? " and tracks it" : ""). Never forced."
        case .update(let branch, let from, _): "Fast-forwards \(branch) to \(from). Refuses if they've diverged."
        case .cherryPick(_, let subject): "Copies “\(subject)” onto the current branch as a new commit."
        case .switchTo(let branch): "Makes \(branch) the current branch."
        case .checkoutRemote(let remoteBranch, let localName): "Creates \(localName) from \(remoteBranch) and switches to it."
        case .create(let name, _, _, let alsoIn): alsoIn.isEmpty ? "Creates \(name)." : "Creates \(name) here and in \(alsoIn.count) submodule\(alsoIn.count == 1 ? "" : "s")."
        case .delete(let branch, _): "Removes the local branch \(branch). Its remote branch (if any) stays."
        case .bumpSubmodule(let submodule, _, let parent): "Moves \(submodule) to the newest commit on its remote and stages it in \(parent.isEmpty ? "the parent" : parent)."
        }
    }

    private func bump(_ path: String) {
        guard let node = session.graph?[path], let parent = node.parentPath else { return }
        present(.bumpSubmodule(submodule: path, pathInParent: node.pathInParent, parent: parent))
    }

    private func load() async {
        guard let runner = session.appModelRunner else { return }
        isLoading = true
        defer { isLoading = false }
        branches = await BranchLoader.load(repository: repository, root: session.root, runner: runner,
                                           action: ActionContext(.background("Load branches of \(repositoryName)"), recorder: session.log))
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
            Text(menu.title).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.top, 8)
            ForEach(Array(menu.actions.enumerated()), id: \.offset) { index, action in
                Button {
                    choose(action)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title(action)).fontWeight(.semibold)
                        Text(BranchesWorkspace.summary(action)).font(.caption).foregroundStyle(.secondary)
                        if let prediction = predictions[action] { PredictionLabel(prediction: prediction).font(.caption) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(RoundedRectangle(cornerRadius: 6).fill(index == 0 ? Color.accentColor.opacity(0.1) : .clear))
                .keyboardShortcut(index == 0 ? .defaultAction : nil)
            }
            Text("Opens a plan card with the exact commands. Nothing runs yet.")
                .font(.caption).foregroundStyle(.secondary).padding(10)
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

    private func title(_ action: BranchAction) -> String {
        switch action {
        case .merge(let source): "Merge \(source) into the current branch"
        case .rebase(let onto): "Rebase the current branch onto \(onto)"
        case .fastForward(let to): "Fast-forward to \(to)"
        case .switchAndMerge(let source, let target): "Switch to \(target) and merge \(source)"
        case .push(let branch, let remote, let remoteBranch, _): "Push \(branch) to \(remote)/\(remoteBranch)"
        case .update(let branch, let from, _): "Update \(branch) from \(from)"
        case .cherryPick(let commit, _): "Cherry-pick \(commit.prefix(7))"
        default: "\(action)"
        }
    }
}

private struct BranchCard: View {
    let branch: BranchInfo
    let isTargeted: Bool
    let isPicked: Bool
    let isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary).font(.caption)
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
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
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
                Text("local only").font(.caption).foregroundStyle(.secondary)
            } else if let ahead = branch.ahead, let behind = branch.behind {
                Text("↑\(ahead) ↓\(behind)").font(.caption.monospacedDigit()).foregroundStyle(ahead + behind > 0 ? .blue : .secondary)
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
                gesture("arrow.up", "Submodule → Latest on remote", "Bump the recorded pointer")
                Divider()
                Text("No dragging? Two clicks").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                Text("Click a branch (it's picked), then click the target. Esc cancels. Right-click any card for the same actions; double-click a local branch to switch to it.")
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
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
        .font(.callout)
    }
}

/// New branch: name, start point, switch to it, and optionally the same branch in submodules.
private struct NewBranchSheet: View {
    let session: ProjectSession
    let repository: String
    let branches: [BranchInfo]
    let startPoint: String?
    let close: () -> Void
    @State private var name = ""
    @State private var start = ""
    @State private var switchToIt = true
    @State private var alsoIn: Set<String> = []

    var body: some View {
        let submodules = session.graph?.depthFirst.filter { $0.isInitialized && $0.path != repository
            && (repository.isEmpty || $0.path.hasPrefix(repository + "/")) }.map(\.path) ?? []
        VStack(alignment: .leading, spacing: 14) {
            Text("New branch in \(repository.isEmpty ? session.name : repository)").font(.headline)
            TextField("feature/name", text: $name).textFieldStyle(.roundedBorder)
            Picker("Start from", selection: $start) {
                Text("Current commit (HEAD)").tag("")
                ForEach(branches) { branch in Text(branch.name).tag(branch.name) }
            }
            Toggle("Switch to it", isOn: $switchToIt)
            if !submodules.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Also create it (at their current commit) in:").font(.callout).foregroundStyle(.secondary)
                    ForEach(submodules, id: \.self) { path in
                        Toggle(path, isOn: Binding(get: { alsoIn.contains(path) },
                                                   set: { if $0 { alsoIn.insert(path) } else { alsoIn.remove(path) } }))
                            .toggleStyle(.checkbox)
                    }
                }
            }
            HStack {
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                Button("Continue…") {
                    let action = BranchAction.create(name: name.trimmingCharacters(in: .whitespaces), startPoint: start.isEmpty ? nil : start,
                                                     switchToIt: switchToIt, alsoIn: submodules.filter(alsoIn.contains))
                    let plan = BranchPlanner.plan(action, repository: repository, root: session.root,
                                                  repositoryName: repository.isEmpty ? session.name : repository)
                    close()
                    Task {
                        try? await Task.sleep(for: .milliseconds(300))
                        session.actionPlan = ActionPlan(plan: plan, summary: BranchesWorkspace.summary(action), session: session)
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || name.contains(" "))
            }
        }
        .padding(20)
        .frame(width: 440)
        .onAppear { start = startPoint ?? "" }
    }
}
