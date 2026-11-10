import AppKit
import GitFuseCore
import SwiftUI

/// The main area: the project overview for "All repos", or one repository's details. The changes list and diff
/// replace the overview in Phase 3.
struct ProjectDetail: View {
    let session: ProjectSession
    @Environment(AppModel.self) private var appModel

    var body: some View {
        switch session.state {
        case .opening:
            ProgressView("Opening \(session.name)…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let error):
            ContentUnavailableView {
                Label("Can't open \(session.name)", systemImage: "exclamationmark.triangle")
            } description: {
                Text(failureText(error))
            } actions: {
                Button("Try Again") { Task { await session.reassess(appModel: appModel) } }
                Button("Remove from Recents") { appModel.removeRecent(session.id) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .ready:
            Group {
                switch session.selection {
                case .repository(let path):
                    RepoDetailView(session: session, path: path)
                        .id(path)
                case .all, nil:
                    ProjectOverviewView(session: session)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .textBackgroundColor))
        }
    }

    private func failureText(_ error: RepoOpenError) -> String {
        switch error {
        case .notFound: "The folder \(FilePaths.abbreviatingHome(error.path)) doesn't exist anymore."
        case .permissionDenied: "GitFuse isn't allowed to read \(FilePaths.abbreviatingHome(error.path))."
        case .notARepository(_, let message), .gitFailed(_, let message), .ownedByAnotherUser(_, let message):
            "git said: \(message.trimmed)"
        case .notAFolder: "\(FilePaths.abbreviatingHome(error.path)) isn't a folder."
        case .bareRepository: "It's a bare repository, with no working files."
        }
    }
}

// MARK: - Overview (All repos)

/// One line of the overview checklist (board 7b).
private struct CheckItem: Identifiable {
    var id: String
    var level: HealthLevel
    var title: String
    var detail: String
}

private struct ProjectOverviewView: View {
    let session: ProjectSession

    var body: some View {
        if let snapshot = session.status, snapshot.refreshedAt != nil, let graph = session.graph {
            let health = snapshot.health
            ScrollView {
                VStack(spacing: 18) {
                    if !graph.summary.uninitialized.isEmpty {
                        UninitializedSubmodulesBanner(paths: graph.summary.uninitialized) {
                            session.beginSync(.setUp, scope: .some(nil))
                        }
                    }
                    Spacer(minLength: 24)
                    header(health: health, snapshot: snapshot)
                    checklist(items(snapshot: snapshot, health: health))
                    footer(snapshot: snapshot)
                    Spacer(minLength: 24)
                }
                .frame(maxWidth: .infinity)
            }
        } else {
            ProgressView("Reading status…")
        }
    }

    @ViewBuilder
    private func header(health: ProjectHealthSummary, snapshot: ProjectStatusSnapshot) -> some View {
        if health.headline.level == .ok {
            VStack(spacing: 10) {
                ZStack(alignment: .bottomTrailing) {
                    AppGlyph(size: 72)
                    Image(systemName: "checkmark.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .green)
                        .font(.system(size: 26))
                        .background(Circle().fill(Color(nsColor: .textBackgroundColor)).padding(-2))
                        .offset(x: 8, y: 8)
                }
                .padding(.bottom, 6)
                Text("Everything’s in sync")
                    .font(.title2.weight(.semibold))
                Text(health.repositories > 1
                     ? "\(health.repositories) repos clean, pushed, and every submodule at the commit its parent uses."
                     : "Clean and pushed.")
                    .foregroundStyle(.secondary)
            }
        } else {
            VStack(spacing: 8) {
                Text(session.name)
                    .font(.title2.weight(.semibold))
                Text([session.head?.label, health.repositories == 1 ? "1 repo" : "\(health.repositories) repos"]
                    .compactMap { $0 }.joined(separator: " · "))
                    .foregroundStyle(.secondary)
                HeadlineBadge(headline: health.headline)
                    .padding(.top, 2)
            }
        }
    }

    private func checklist(_ items: [CheckItem]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                if index > 0 { Divider() }
                HStack(spacing: 10) {
                    Image(systemName: item.level == .ok ? "checkmark" : item.level.symbol)
                        .foregroundStyle(item.level.color)
                        .fontWeight(.semibold)
                        .frame(width: 18)
                    Text(item.title)
                    Spacer(minLength: 12)
                    Text(item.detail)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .font(.callout)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .accessibilityElement(children: .combine)
            }
        }
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.035)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator))
        .frame(maxWidth: 480)
        .padding(.horizontal, 24)
    }

    private func footer(snapshot: ProjectStatusSnapshot) -> some View {
        VStack(spacing: 4) {
            Text([
                snapshot.lastFetched[""].map { "Fetched \(Format.lastOpened($0))" } ?? "Not fetched since cloning",
                snapshot.refreshedAt.map { "status read \(Format.clock($0))" },
            ].compactMap { $0 }.joined(separator: " · "))
            if snapshot.health.headline.level != .ok {
                Text("Select a file on the left to see its diff, or a repository in the sidebar for its details.")
            }
            Button("Project Settings…") { session.showsProjectSettings = true }
                .buttonStyle(.link)
                .font(.subheadline)
                .padding(.top, 4)
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
    }

    private func items(snapshot: ProjectStatusSnapshot, health h: ProjectHealthSummary) -> [CheckItem] {
        let rootName = session.name
        func names(_ paths: [String]) -> String {
            paths.map { $0.isEmpty ? rootName : $0 }.joined(separator: ", ")
        }
        var items: [CheckItem] = []

        if h.unreadable > 0 {
            items.append(CheckItem(id: "unreadable", level: .blocked,
                                   title: h.unreadable == 1 ? "1 repo can't be read" : "\(h.unreadable) repos can't be read",
                                   detail: names(snapshot.failures.keys.sorted())))
        }

        if h.changedPaths == 0 {
            items.append(CheckItem(id: "changes", level: .ok, title: "No changed files",
                                   detail: h.repositories == 1 ? "in 1 repo" : "0 in \(h.repositories) repos"))
        } else {
            items.append(CheckItem(
                id: "changes", level: h.conflicted > 0 ? .blocked : .attention,
                title: (h.changedPaths == 1 ? "1 changed file" : "\(h.changedPaths) changed files")
                    + (h.conflicted > 0 ? " · \(h.conflicted) with conflicts" : ""),
                detail: h.repositories == 1 ? "in 1 repo" : "in \(h.repositoriesWithChanges) of \(h.repositories) repos"
            ))
        }

        if h.commitsToPush == 0 && h.commitsToPull == 0 {
            items.append(CheckItem(id: "sync", level: .ok, title: "Nothing to push or pull", detail: "↑0 ↓0 everywhere"))
        } else {
            let repos = snapshot.statuses.filter { ($0.value.ahead ?? 0) > 0 || ($0.value.behind ?? 0) > 0 }.keys.sorted()
            items.append(CheckItem(id: "sync", level: .attention,
                                   title: "\(h.commitsToPush) to push · \(h.commitsToPull) to pull",
                                   detail: names(repos)))
        }

        if h.pointers > 0 {
            let issues = [
                (h.backwardsPointers, "backwards"), (h.unpushedPointers, "unpushed"),
                (h.staleCheckouts, "behind parent"),
                (h.notRecorded, "new commits"), (h.unknownPointers, "can't tell"),
            ].filter { $0.0 > 0 }
            let inSync = snapshot.pointers.values.filter { $0.health == .inSync }.count
            if issues.isEmpty {
                items.append(CheckItem(id: "pointers", level: .ok, title: "Every submodule matches and is pushed",
                                       detail: "\(h.pointers) of \(h.pointers)"))
            } else {
                let level = snapshot.pointers.values.map(\.health.level).max() ?? .unknown
                items.append(CheckItem(id: "pointers", level: level,
                                       title: issues.map { "\($0.0) \($0.1)" }.joined(separator: " · "),
                                       detail: "\(inSync) of \(h.pointers) match"))
            }
        }

        if h.detached == 0 {
            items.append(CheckItem(id: "detached", level: .ok, title: "No detached HEADs", detail: "all on branches"))
        } else {
            let repos = snapshot.statuses.filter(\.value.isDetached).keys.sorted()
            items.append(CheckItem(id: "detached", level: .blocked,
                                   title: h.detached == 1 ? "1 detached HEAD" : "\(h.detached) detached HEADs",
                                   detail: names(repos)))
        }

        if h.uninitialized > 0 {
            items.append(CheckItem(id: "uninitialized", level: .attention,
                                   title: h.uninitialized == 1 ? "1 submodule not initialized"
                                       : "\(h.uninitialized) submodules not initialized",
                                   detail: names(snapshot.graph.summary.uninitialized)))
        }
        return items
    }
}

// MARK: - One repository

private struct RepoDetailView: View {
    let session: ProjectSession
    let path: String

    var body: some View {
        if let node = session.graph?[path] {
            let snapshot = session.status
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header(node)
                    if !node.isInitialized {
                        UninitializedSubmodulesBanner(paths: [path], single: true) {
                            session.beginSync(.setUp, scope: .some(path))
                        }
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    } else if let failure = snapshot?.failures[path] {
                        section("Status") {
                            Label("GitFuse couldn't read this repository's status.", systemImage: "xmark.octagon")
                                .foregroundStyle(.red)
                            Text("git said: \(failure)")
                                .font(.callout.monospaced())
                                .textSelection(.enabled)
                        }
                    } else if let status = snapshot?.statuses[path] {
                        branchSection(status, lastFetched: snapshot?.lastFetched[path])
                        changesSection(status)
                    } else {
                        ProgressView("Reading status…")
                    }
                    if let snapshot, let explanation = snapshot.explanation(for: path, rootName: session.name) {
                        pointerSection(explanation)
                    }
                    if !node.children.isEmpty, let graph = session.graph {
                        childrenSection(node, graph: graph, snapshot: snapshot)
                    }
                }
                .padding(24)
                .frame(maxWidth: 640, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            ContentUnavailableView("No repository selected", systemImage: "folder")
        }
    }

    private func header(_ node: RepoNode) -> some View {
        let url = session.graph?.url(for: path) ?? session.root
        return VStack(alignment: .leading, spacing: 4) {
            Text(node.isRoot ? session.name : path)
                .font(.title2.weight(.semibold))
                .textSelection(.enabled)
            HStack(spacing: 8) {
                Text(FilePaths.abbreviatingHome(url.path))
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    .buttonStyle(.link)
                    .font(.callout)
            }
            if let parent = node.parentPath {
                Text(node.depth > 1 ? "Submodule of \(parent) (nested)" : "Submodule of \(parent.isEmpty ? session.name : parent)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func branchSection(_ status: RepoStatus, lastFetched: Date?) -> some View {
        section("Branch") {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 7) {
                GridRow {
                    factLabel("Checked out")
                    if status.isDetached {
                        HStack(spacing: 8) {
                            DetachedChip(commit: status.headCommit)
                            Text("No branch: a commit here can be lost.")
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Label(status.branch ?? "–", systemImage: "arrow.triangle.branch")
                            .textSelection(.enabled)
                    }
                }
                GridRow {
                    factLabel("Commit")
                    hash(status.headCommit)
                }
                GridRow {
                    factLabel("Upstream")
                    if let upstream = status.upstream {
                        HStack(spacing: 8) {
                            Text(upstream).font(.body.monospaced())
                            if status.upstreamIsGone {
                                Text("gone (deleted on the remote, or never fetched)")
                                    .foregroundStyle(.orange)
                            } else {
                                AheadBehindLabel(status: status)
                            }
                        }
                    } else {
                        Text(status.isDetached ? "none (detached)" : "none").foregroundStyle(.secondary)
                    }
                }
                GridRow {
                    factLabel("Last fetch")
                    Text(lastFetched.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "not since it was cloned")
                        .foregroundStyle(lastFetched == nil ? .secondary : .primary)
                        .help("When git last wrote FETCH_HEAD in this repository. A clone doesn't count as a fetch.")
                }
            }
        }
    }

    private func changesSection(_ status: RepoStatus) -> some View {
        section("Changes") {
            if status.isClean {
                Label("Clean: nothing changed", systemImage: "checkmark")
                    .foregroundStyle(.green)
            } else {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 7) {
                    countRow("Staged", status.staged)
                    countRow("Modified", status.unstaged)
                    countRow("Untracked", status.untracked)
                    countRow("Conflicts", status.conflicted, tint: status.conflicted > 0 ? .red : .primary)
                }
            }
        }
    }

    private func pointerSection(_ explanation: PointerExplanation) -> some View {
        let report = explanation.report
        return section("In \(explanation.parent)") {
            PointerHealthLabel(health: report.health)
                .font(.headline)
            ForEach(Array(explanation.sentences.enumerated()), id: \.offset) { _, sentence in
                Text(sentence)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 7) {
                GridRow {
                    factLabel("Recorded")
                    hash(report.recorded)
                }
                if let staged = report.staged {
                    GridRow {
                        factLabel("Staged")
                        hash(staged)
                    }
                }
                GridRow {
                    factLabel("Checked out")
                    HStack(spacing: 6) {
                        hash(report.checkedOut)
                        if report.commitsAhead > 0 || report.commitsBehind > 0 {
                            Text(relation(report)).foregroundStyle(.secondary)
                        }
                    }
                }
                GridRow {
                    factLabel("On its remote")
                    switch report.recordedOnRemote {
                    case true?: Text("yes")
                    case false?: Text("no").foregroundStyle(.red)
                    case nil: Text("unknown").foregroundStyle(.secondary)
                    }
                }
                if let upstream = report.parentUpstream, let upstreamCommit = report.upstreamRecorded {
                    GridRow {
                        factLabel("\(upstream) records")
                        hash(upstreamCommit)
                    }
                }
            }
            .padding(.top, 4)
        }
    }

    private func childrenSection(_ node: RepoNode, graph: RepoGraph, snapshot: ProjectStatusSnapshot?) -> some View {
        section("Submodules") {
            ForEach(node.children, id: \.self) { child in
                HStack {
                    Button(graph[child]?.pathInParent ?? child) { session.selection = .repository(child) }
                        .buttonStyle(.link)
                    Spacer()
                    if graph[child]?.isInitialized == false {
                        Text("not initialized").foregroundStyle(.secondary)
                    } else if let report = snapshot?.pointers[child] {
                        PointerHealthLabel(health: report.health,
                                           explanation: snapshot?.explanation(for: child, rootName: session.name)?.text)
                    }
                }
            }
        }
    }

    // MARK: Pieces

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 8, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.035)))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator))
        }
    }

    private func factLabel(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.secondary)
            .gridColumnAlignment(.trailing)
    }

    private func hash(_ commit: String?) -> some View {
        Text(commit.map { String($0.prefix(7)) } ?? "–")
            .font(.body.monospaced())
            .textSelection(.enabled)
            .help(commit ?? "")
    }

    @ViewBuilder
    private func countRow(_ title: String, _ count: Int, tint: Color = .primary) -> some View {
        GridRow {
            factLabel(title)
            Text("\(count)")
                .monospacedDigit()
                .foregroundStyle(count == 0 ? .secondary : tint)
        }
    }

    private func relation(_ report: PointerReport) -> String {
        switch (report.commitsAhead, report.commitsBehind) {
        case (let ahead, 0): ahead == 1 ? "1 commit ahead" : "\(ahead) commits ahead"
        case (0, let behind): behind == 1 ? "1 commit behind" : "\(behind) commits behind"
        case (let ahead, let behind): "\(ahead) ahead, \(behind) behind"
        }
    }
}

/// Amber warning for submodules that were never initialized, with the exact command to fix it.
struct UninitializedSubmodulesBanner: View {
    let paths: [String]
    var single = false
    /// Set Up opens the plan for these submodules (nil hides the button).
    var setUp: (() -> Void)?

    private var command: String {
        single ? "git submodule update --init --recursive -- \(ShellQuoting.quote(paths[0]))"
            : "git submodule update --init --recursive"
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.title3)
            VStack(alignment: .leading, spacing: 6) {
                Text(single ? "This submodule isn't initialized"
                     : paths.count == 1 ? "1 submodule isn't initialized" : "\(paths.count) submodules aren't initialized")
                    .fontWeight(.semibold)
                if !single {
                    Text(paths.joined(separator: ", "))
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.tail)
                }
                Text("GitFuse can't look inside until it's downloaded. Set Up runs this (shown again in its plan first):")
                    .font(.callout)
                HStack(spacing: 8) {
                    Text("$ \(command)")
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.06)))
                    Button("Copy") { Pasteboard.copy(command) }
                        .controlSize(.small)
                    if let setUp {
                        Button("Initialize…", action: setUp)
                            .controlSize(.small)
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(Color.orange.opacity(0.12))
        .overlay(alignment: .bottom) { if !single { Divider() } }
        .accessibilityElement(children: .combine)
    }
}
