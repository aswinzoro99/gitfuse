import GitFuseCore
import SwiftUI

/// The menu bar popover's "what needs you" list: the few most important facts about a project in plain words, each
/// with the action that deals with it. Worst first; at most three shown.
struct MenuBarInsight: Identifiable {
    enum Action {
        case open
        case commit
        case push
        case pull
        case sync(String)
        case setUp

        var title: String {
            switch self {
            case .open: "Open"
            case .commit: "Commit…"
            case .push: "Push…"
            case .pull: "Pull…"
            case .sync: "Update…"
            case .setUp: "Initialize…"
            }
        }

        @MainActor
        func run(_ session: ProjectSession) {
            switch self {
            case .open: break
            case .commit:
                session.requestedMode = .changes
                session.beginCommit()
            case .push: session.beginSync(.push, scope: .some(nil))
            case .pull: session.beginSync(.pull, scope: .some(nil))
            case .sync(let path): session.beginSync(.sync, scope: .some(path))
            case .setUp: session.beginSync(.setUp, scope: .some(nil))
            }
        }
    }

    let id: String
    let level: HealthLevel
    let text: String
    let detail: String
    let action: Action

    /// What needs attention in `session`, worst first.
    @MainActor
    static func all(_ session: ProjectSession) -> [MenuBarInsight] {
        guard let snapshot = session.status else { return [] }
        let name = { (path: String) in path.isEmpty ? session.name : path }
        let statuses = snapshot.statuses
        let pointers = snapshot.pointers
        func parent(_ path: String) -> String { name(snapshot.graph[path]?.parentPath ?? "") }
        func count(_ n: Int, _ one: String, _ many: String) -> String { "\(n) \(n == 1 ? one : many)" }
        var items: [MenuBarInsight] = []

        for (path, message) in snapshot.failures.sorted(by: { $0.key < $1.key }) {
            items.append(MenuBarInsight(id: "unreadable|\(path)", level: .blocked, text: "GitFuse couldn't read \(name(path))",
                                        detail: message, action: .open))
        }
        for (path, status) in statuses.sorted(by: { $0.key < $1.key }) where status.conflicted > 0 {
            items.append(MenuBarInsight(id: "conflict|\(path)", level: .blocked,
                                        text: "\(name(path)): \(count(status.conflicted, "file has", "files have")) conflicts",
                                        detail: "A merge, rebase or cherry-pick stopped here. Resolve the files, then Continue (or Abort) in Changes.",
                                        action: .open))
        }
        for (path, report) in pointers.sorted(by: { $0.key < $1.key }) where report.movesBackwards == true {
            items.append(MenuBarInsight(id: "backwards|\(path)", level: .blocked, text: "\(parent(path)) would move \(path) back to an older commit",
                                        detail: "Pushing would undo teammates' newer \(path) commit. Update \(path) first.", action: .sync(path)))
        }
        for (path, report) in pointers.sorted(by: { $0.key < $1.key }) where report.recordedOnRemote == false {
            items.append(MenuBarInsight(id: "unpushedPointer|\(path)", level: .blocked,
                                        text: "\(parent(path)) uses a \(path) commit that isn't on its remote",
                                        detail: "Teammates couldn't fetch it. Push pushes \(path) first, then \(parent(path)).", action: .push))
        }
        for (path, status) in statuses.sorted(by: { $0.key < $1.key }) where status.isDetached {
            items.append(MenuBarInsight(id: "detached|\(path)", level: .blocked, text: "\(name(path)) is on a detached HEAD",
                                        detail: "It's on a commit, not a branch: commits made there belong to no branch. Update Submodules puts it on its branch.",
                                        action: .sync(path)))
        }
        let toPush = statuses.values.compactMap(\.ahead).reduce(0, +)
        if toPush > 0 {
            let repos = statuses.filter { ($0.value.ahead ?? 0) > 0 }.keys.sorted().map(name)
            items.append(MenuBarInsight(id: "push", level: .attention, text: "\(count(toPush, "commit is", "commits are")) only on this Mac",
                                        detail: "Not pushed yet (\(repos.joined(separator: ", "))). Until you push, nobody else has them and they'd be lost with this Mac.",
                                        action: .push))
        }
        for (path, report) in pointers.sorted(by: { $0.key < $1.key }) where report.needsRecording {
            items.append(MenuBarInsight(id: "record|\(path)", level: .attention,
                                        text: "\(parent(path)) doesn't use \(path)'s \(report.commitsAhead == 1 ? "new commit" : "\(report.commitsAhead) new commits") yet",
                                        detail: "Commit \(parent(path)) to record \(path)'s new commit, so teammates get it too.", action: .commit))
        }
        for (path, report) in pointers.sorted(by: { $0.key < $1.key }) where report.commitsBehind > 0 {
            items.append(MenuBarInsight(id: "stale|\(path)", level: .attention, text: "\(path) is older than what \(parent(path)) uses",
                                        detail: "Usually after pulling \(parent(path)). Update Submodules moves \(path) to the commit it should be at.", action: .sync(path)))
        }
        let toPull = statuses.values.compactMap(\.behind).reduce(0, +)
        if toPull > 0 {
            let fetched = session.lastFetchAttempt.map { "the fetch at \(Format.clock($0))" } ?? "the last fetch"
            items.append(MenuBarInsight(id: "pull", level: .attention, text: "\(count(toPull, "new commit is", "new commits are")) on the remote",
                                        detail: "Teammates' work, found by \(fetched). Pull brings it in.", action: .pull))
        }
        let changed = statuses.values.map(\.changedPaths).reduce(0, +)
        if changed > 0 {
            let repos = statuses.values.filter { !$0.isClean }.count
            items.append(MenuBarInsight(id: "changes", level: .attention,
                                        text: "\(count(changed, "changed file", "changed files")) not committed",
                                        detail: "In \(count(repos, "repo", "repos")). Saved on disk only; commit to keep a version you can go back to.",
                                        action: .commit))
        }
        let uninitialized = snapshot.graph.submodules.filter { !$0.isInitialized }.count
        if uninitialized > 0 {
            items.append(MenuBarInsight(id: "setup", level: .attention, text: "\(count(uninitialized, "submodule isn't", "submodules aren't")) initialized",
                                        detail: "Their folders are empty. Initialize downloads them.", action: .setUp))
        }
        return items
    }
}

/// The list: one row per item, worst first, with its action button.
struct MenuBarInsightList: View {
    let session: ProjectSession
    let perform: (ProjectSession, @escaping @MainActor (ProjectSession) -> Void) -> Void

    var body: some View {
        let items = MenuBarInsight.all(session)
        VStack(alignment: .leading, spacing: 8) {
            if items.isEmpty {
                allClear
            } else {
                ForEach(items.prefix(3)) { item in row(item) }
                if items.count > 3 {
                    Text("+\(items.count - 3) more in GitFuse").font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func row(_ item: MenuBarInsight) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: item.level.symbol).foregroundStyle(item.level.color).font(.callout)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.text).font(.callout.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                Text(item.detail).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Button(item.action.title) {
                let action = item.action
                perform(session) { action.run($0) }
            }
            .controlSize(.small)
        }
    }

    private var allClear: some View {
        let fetched = session.lastFetchAttempt
        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.callout)
            VStack(alignment: .leading, spacing: 2) {
                Text("Everything is committed and pushed").font(.callout.weight(.medium))
                Text(fetched.map { "As of the fetch at \(Format.clock($0)). New commits on the remote show up after the next fetch." }
                     ?? "Not fetched yet, so new commits on the remote aren't counted. Fetch all checks.")
                    .font(.subheadline)
                    .foregroundStyle(fetched == nil ? Color.orange : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// "?" in the popover: what the icon means and what GitFuse does in the background, in four lines.
struct MenuBarHelp: View {
    let autoFetchMinutes: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("What GitFuse does in the background").font(.headline)
            item("eye", "Watches your files",
                 "When files change, it reads git status (read-only commands such as git status and git rev-list) to update these numbers. Reading never changes anything.")
            item("arrow.down.circle", autoFetchMinutes.map { "Fetches every \($0) minutes" } ?? "Auto-fetch is off",
                 "git fetch downloads new commits from your remotes so ↓ counts are current. It never changes your branches or files. Skipped in Low Power Mode.")
            item("doc.text.magnifyingglass", "Never acts on its own",
                 "Committing, pulling and pushing always open a plan card in the window with the exact git commands first. Every command is in the Command log.")
            Divider()
            Text("The menu bar icon").font(.headline)
            HStack(spacing: 14) {
                legend(.synced, "All committed and pushed")
                legend(.pending, "Something waiting")
                legend(.attention, "Needs you")
            }
            Text("Numbers: changed files · ↑ commits to push · ↓ commits to pull (from the last fetch).")
                .font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(width: 340)
    }

    private func item(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(Color.accentColor).frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.semibold))
                Text(text).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func legend(_ state: MenuBarState, _ text: String) -> some View {
        VStack(spacing: 4) {
            Image(nsImage: state.image)
            Text(text).font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
    }
}
