import AppKit
import GitFuseCore
import SwiftUI

/// The flat changes list (board 1, middle column): every changed file across the parent and its submodules,
/// grouped by repository, with submodule pointer moves as their own rows. A checked box means "in the next commit"
/// (staged); Space toggles the selected rows.
struct ChangesListView: View {
    @Bindable var session: ProjectSession
    @Binding var selection: Set<ChangeID>
    @State private var collapsed: Set<String> = []

    var body: some View {
        let sections = session.status.map {
            ChangeSections.build($0, rootName: session.name, selection: session.selection, filter: session.changesFilter)
        } ?? []
        VStack(spacing: 0) {
            header(sections)
            Divider()
            if sections.isEmpty {
                emptyState
            } else {
                list(sections)
            }
            Divider()
            CommitBox(session: session)
        }
        .background(Color(nsColor: .controlBackgroundColor))
        .onChange(of: session.selection) { selection = [] }
    }

    // MARK: Header

    private func header(_ sections: [ChangeSection]) -> some View {
        let rows = sections.flatMap(\.rows)
        let files = rows.filter { $0.file != nil }.count
        let pointers = rows.count - files
        let state = CheckState.combined(rows.filter(\.canToggle).map(\.checkState))
        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                TriStateCheckbox(state: state) { session.setStaged(rows, staged: state != .checked) }
                    .disabled(rows.isEmpty)
                    .help(state == .checked ? "Uncheck everything (unstage)" : "Check everything (stage)")
                Text("Changes")
                    .font(.headline)
                Text(summary(files: files, pointers: pointers, repos: sections.count))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                IndexWriteSpinner(isActive: session.pendingIndexWrites > 0)
                Spacer(minLength: 4)
                Button {
                    session.showsStash = true
                } label: {
                    Image(systemName: "tray.and.arrow.down")
                }
                .buttonStyle(.borderless)
                .help("Stash changes (⌥⌘S). Stashes and shelves are under Stashes (⌃⌘5)")
                .accessibilityLabel("Stash")
                if !sections.isEmpty {
                    Button(collapsed.isEmpty ? "Collapse all" : "Expand all") {
                        collapsed = collapsed.isEmpty ? Set(sections.map(\.id)) : []
                    }
                    .buttonStyle(.link)
                    .font(.callout)
                }
            }
            SearchField(text: $session.changesFilter, prompt: "Filter files")
                .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func summary(files: Int, pointers: Int, repos: Int) -> String {
        var parts = [files == 1 ? "1 file" : "\(files) files"]
        if pointers > 0 { parts.append(pointers == 1 ? "1 submodule" : "\(pointers) submodules") }
        if repos > 1 { parts.append("\(repos) repos") }
        return parts.joined(separator: " · ")
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: session.changesFilter.isEmpty ? "checkmark.circle" : "magnifyingglass")
                .font(.title)
                .foregroundStyle(session.changesFilter.isEmpty ? .green : .secondary)
            Text(session.changesFilter.isEmpty ? "No changes" : "No files match “\(session.changesFilter)”")
                .font(.headline)
            if session.changesFilter.isEmpty, session.status?.refreshedAt == nil {
                Text("Reading status…").foregroundStyle(.secondary)
            } else if session.changesFilter.isEmpty {
                // Nothing left to commit: the next step, if there is one.
                let scope = session.actionScope
                let ahead = scope.map { session.status?.statuses[$0]?.ahead ?? 0 } ?? session.health?.commitsToPush ?? 0
                if ahead > 0 {
                    Button("Push \(ahead == 1 ? "1 Commit" : "\(ahead) Commits")…") { session.beginSync(.push) }
                        .buttonStyle(.borderedProminent)
                        .disabled(session.syncFlow != nil)
                        .help("Check readiness, then push submodules first and the parent last (⇧⌘U)")
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: List

    private func list(_ sections: [ChangeSection]) -> some View {
        List(selection: $selection) {
            ForEach(sections) { section in
                Section {
                    if !collapsed.contains(section.id) {
                        ForEach(section.rows) { row in
                            ChangeRowView(row: row, session: session)
                                .tag(row.id)
                                .contextMenu { contextMenu(for: row, sections: sections) }
                        }
                    }
                } header: {
                    SectionHeader(section: section, isCollapsed: collapsed.contains(section.id), session: session) {
                        if collapsed.contains(section.id) { collapsed.remove(section.id) } else { collapsed.insert(section.id) }
                    }
                    .contextMenu {
                        let files = section.fileCount
                        Button("Shelve \(files == 1 ? "1 Change" : "\(files) Changes") in \(section.name)…") {
                            session.requestShelve(section.rows)
                        }
                        .disabled(files == 0)
                        Button("Discard \(files == 1 ? "1 Change" : "\(files) Changes") in \(section.name)…") {
                            session.requestDiscardAll(in: section)
                        }
                        .disabled(files == 0)
                    }
                }
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .onKeyPress(.space) {
            let rows = selectedRows(in: sections)
            guard !rows.isEmpty else { return .ignored }
            let state = CheckState.combined(rows.filter(\.canToggle).map(\.checkState))
            session.setStaged(rows, staged: state != .checked)
            return .handled
        }
        .onDeleteCommand {
            requestDiscard(selectedRows(in: sections))
        }
    }

    private func selectedRows(in sections: [ChangeSection]) -> [ChangeRow] {
        sections.flatMap(\.rows).filter { selection.contains($0.id) }
    }

    /// The context menu acts on the selection when the clicked row is part of it, otherwise on the clicked row.
    @ViewBuilder
    private func contextMenu(for row: ChangeRow, sections: [ChangeSection]) -> some View {
        let targets = selection.contains(row.id) ? selectedRows(in: sections) : [row]
        let stageable = targets.filter(\.canToggle)
        Button(targets.count == 1 ? "Stage" : "Stage \(targets.count) Changes") { session.setStaged(targets, staged: true) }
            .disabled(stageable.allSatisfy { $0.checkState == .checked })
        Button(targets.count == 1 ? "Unstage" : "Unstage \(targets.count) Changes") { session.setStaged(targets, staged: false) }
            .disabled(stageable.allSatisfy { $0.checkState == .unchecked })
        Divider()
        Button(targets.count == 1 ? "Shelve…" : "Shelve \(targets.count) Changes…") { session.requestShelve(targets) }
            .disabled(!targets.contains { $0.file != nil })
        Button("Discard Changes…") { requestDiscard(targets) }
            .disabled(!targets.contains { $0.file != nil })
        Divider()
        if targets.count == 1 {
            let url = fileURL(row)
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            Button("Open") { NSWorkspace.shared.open(url) }
                .disabled(row.file?.kind == .deleted)
            Button("Copy Path") { Pasteboard.copy(row.id.repository.isEmpty ? row.id.path : row.id.repository + "/" + row.id.path) }
            if let file = row.file, !file.isUntracked {
                Button("Show History of This File") { session.showHistory(path: file.path, in: row.id.repository) }
            }
        }
    }

    private func fileURL(_ row: ChangeRow) -> URL {
        let repository = session.graph?.url(for: row.id.repository) ?? session.root
        return repository.appending(path: row.id.path)
    }

    private func requestDiscard(_ rows: [ChangeRow]) {
        guard let (plan, items) = session.discardPlan(for: rows) else { return }
        session.discardRequest = DiscardRequest(plan: plan, items: items)
    }
}

struct DiscardRequest: Identifiable {
    let id = UUID()
    var plan: Plan
    var items: [Discarder.Item]
    /// What a "discard all" was narrowed to (repository, filter) and what it leaves alone; shown on the sheet.
    var note: String?
}

/// "☑ libs/core  feature/login   2 files" with a collapse chevron.
private struct SectionHeader: View {
    let section: ChangeSection
    let isCollapsed: Bool
    let session: ProjectSession
    let toggleCollapsed: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Button(action: toggleCollapsed) {
                Image(systemName: "chevron.right")
                    .font(.subheadline.weight(.semibold))
                    .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                    .frame(width: 12)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel(isCollapsed ? "Expand \(section.name)" : "Collapse \(section.name)")
            TriStateCheckbox(state: section.checkState) {
                session.setStaged(section.rows, staged: section.checkState != .checked)
            }
            .help(section.checkState == .checked ? "Unstage everything in \(section.name)" : "Stage everything in \(section.name)")
            Text(section.name)
                .font(.callout.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
            if let status = section.status {
                if status.isDetached {
                    DetachedChip(commit: status.headCommit).fixedSize()
                } else if let branch = status.branch {
                    Text(branch)
                        .font(.subheadline.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 4)
            Text(counts)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize()
        }
        .padding(.vertical, 2)
    }

    private var counts: String {
        var parts: [String] = []
        if section.fileCount > 0 { parts.append(section.fileCount == 1 ? "1 file" : "\(section.fileCount) files") }
        if section.pointerCount > 0 { parts.append(section.pointerCount == 1 ? "1 submodule" : "\(section.pointerCount) submodules") }
        return parts.joined(separator: " · ")
    }
}

/// One file ("☑ M src/auth/TokenRefresher.kt  +17 −2") or pointer ("☑ ⟜ libs/core  +1 commit — Add token refresh").
private struct ChangeRowView: View {
    let row: ChangeRow
    let session: ProjectSession

    var body: some View {
        HStack(spacing: 7) {
            TriStateCheckbox(state: row.checkState) {
                session.setStaged([row], staged: row.checkState != .checked)
            }
            .disabled(!row.canToggle)
            .help(checkboxHelp)
            switch row.kind {
            case .file(let change):
                fileContent(change)
            case .pointer(let submodule, let report):
                pointerContent(submodule: submodule, report: report)
            }
        }
        .padding(.vertical, 1)
    }

    private var checkboxHelp: String {
        switch row.kind {
        case .file(let change):
            if change.isConflicted { return "Resolve the conflict before staging this file." }
            return row.checkState == .checked ? "In the next commit. Uncheck to unstage." : "Check to stage it for the next commit."
        case .pointer(_, let report):
            if report.commitsBehind > 0 {
                return "Staging this would make the parent use an older commit (the submodule is behind the commit it uses). Sync it instead."
            }
            if !row.canToggle { return "GitFuse can't tell whether this moves forward. Fetch first." }
            return row.checkState == .checked ? "The submodule's new commit is staged in its parent. Uncheck to unstage." : "Check to make the parent use the submodule's new commit in the next commit."
        }
    }

    private func fileContent(_ change: FileChange) -> some View {
        HStack(spacing: 7) {
            StatusBadge(kind: change.kind)
            HStack(spacing: 0) {
                if let original = change.originalPath {
                    Text(original + " → ").foregroundStyle(.secondary)
                }
                Text(change.directory).foregroundStyle(.secondary)
                Text(change.fileName).foregroundStyle(.primary)
            }
            .lineLimit(1)
            .truncationMode(.head)
            .help(change.originalPath.map { "\($0) → \(change.path)" } ?? change.path)
            Spacer(minLength: 4)
            lineCount(change)
        }
    }

    @ViewBuilder
    private func lineCount(_ change: FileChange) -> some View {
        if change.isUntracked {
            Text("new").font(.subheadline).foregroundStyle(.green)
        } else if let counts = session.status?.lineCounts[row.id.repository]?[change.path] {
            if let additions = counts.additions, let deletions = counts.deletions {
                HStack(spacing: 4) {
                    if additions > 0 { Text("+\(additions)").foregroundStyle(.green) }
                    if deletions > 0 { Text("−\(deletions)").foregroundStyle(.red) }
                }
                .font(.subheadline.monospacedDigit())
            } else {
                Text("binary").font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    /// "packages/payments  1 new commit" and the newest commit's message: what the parent would start using.
    private func pointerContent(submodule: String, report: PointerReport) -> some View {
        let move = PointerMove(report: report, submodule: submodule)
        let summary = move.summary == "no change" && report.staged != nil ? "staged" : move.summary
        return HStack(spacing: 7) {
            Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.blue)
                .frame(width: 18)
                .help("Submodule: which of its commits the parent uses")
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(row.id.path).fontWeight(.semibold)
                    Text(summary)
                        .font(.callout)
                        .lineLimit(1)
                        .fixedSize()
                        .foregroundStyle(move.tint)
                }
                if let subject = (move.added.first ?? move.removed.first)?.subject {
                    Text(subject)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
        }
    }
}

/// "M", "A", "D"… in a small colored square, with the full word for VoiceOver and the tooltip.
struct StatusBadge: View {
    let kind: FileChange.Kind

    var body: some View {
        Text(letter)
            .font(.caption2.monospaced().weight(.bold))
            .foregroundStyle(color)
            .frame(width: 18, height: 16)
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(color.opacity(0.16)))
            .help(name)
            .accessibilityLabel(name)
    }

    /// New files show as "A" whether or not they're staged yet, like the design.
    private var letter: String { kind == .untracked ? "A" : kind.letter }

    private var name: String {
        switch kind {
        case .modified: "Modified"
        case .added: "Added"
        case .deleted: "Deleted"
        case .renamed: "Renamed"
        case .copied: "Copied"
        case .typeChanged: "Type changed"
        case .untracked: "New file"
        case .conflicted: "Conflict"
        }
    }

    private var color: Color {
        switch kind {
        case .modified, .typeChanged: .orange
        case .added, .untracked, .copied: .green
        case .deleted, .conflicted: .red
        case .renamed: .blue
        }
    }
}

/// A checkbox with a mixed state (some staged). Clicking runs `action`.
/// A small spinner while stage/unstage actions run, so a slow one (hundreds of new files) visibly responds to the
/// click. It appears only after a moment, so quick actions don't flicker.
private struct IndexWriteSpinner: View {
    let isActive: Bool
    @State private var isShown = false

    var body: some View {
        HStack {
            if isShown {
                ProgressView()
                    .controlSize(.small)
                    .help("Updating what goes in the next commit…")
                    .accessibilityLabel("Updating what goes in the next commit")
            }
        }
        .task(id: isActive) {
            guard isActive else {
                isShown = false
                return
            }
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { isShown = true }
        }
    }
}

struct TriStateCheckbox: View {
    let state: CheckState
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14))
                .foregroundStyle(state == .unchecked ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
                .opacity(isEnabled ? 1 : 0.4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Include in next commit")
        .accessibilityValue(state == .checked ? "checked" : state == .mixed ? "partly" : "unchecked")
    }

    private var symbol: String {
        switch state {
        case .checked: "checkmark.square.fill"
        case .mixed: "minus.square.fill"
        case .unchecked: "square"
        }
    }
}
