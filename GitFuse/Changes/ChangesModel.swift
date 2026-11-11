import AppKit
import Foundation
import GitFuseCore

/// A row in the changes list: a file in a repository, or a submodule pointer in its parent.
struct ChangeID: Hashable, Sendable {
    /// The repository the row belongs to (for a pointer: the parent).
    var repository: String
    /// The file path relative to `repository` (for a pointer: the submodule's path in the parent).
    var path: String
    var isPointer: Bool
}

/// Checkbox state: what the next commit gets.
enum CheckState: Equatable {
    case unchecked
    case mixed
    case checked

    init(_ staging: FileChange.Staging) {
        switch staging {
        case .none: self = .unchecked
        case .partial: self = .mixed
        case .full: self = .checked
        }
    }

    /// The combined state of several rows.
    static func combined(_ states: [CheckState]) -> CheckState {
        if states.isEmpty { return .unchecked }
        if states.allSatisfy({ $0 == .checked }) { return .checked }
        if states.allSatisfy({ $0 == .unchecked }) { return .unchecked }
        return .mixed
    }
}

struct ChangeRow: Identifiable, Hashable {
    enum Kind: Hashable {
        case file(FileChange)
        /// `submodule` is the submodule's path relative to the project root.
        case pointer(submodule: String, report: PointerReport)
    }

    var id: ChangeID
    var kind: Kind

    var file: FileChange? {
        if case .file(let change) = kind { change } else { nil }
    }

    var checkState: CheckState {
        switch kind {
        case .file(let change): CheckState(change.staging)
        case .pointer(_, let report): Self.pointerCheckState(report)
        }
    }

    /// Whether the checkbox can be used: conflicted files need resolving first, and a pointer can't be staged when
    /// that would move it backwards (or when GitFuse can't tell).
    var canToggle: Bool {
        switch kind {
        case .file(let change): !change.isConflicted
        case .pointer(_, let report):
            report.checkedOut != nil && report.commitsBehind == 0 && !report.unknownReasons.contains(.recordedCommitMissing)
        }
    }

    /// Staged pointer = the parent's index holds the submodule's checked-out commit.
    static func pointerCheckState(_ report: PointerReport) -> CheckState {
        guard let staged = report.staged else { return .unchecked }
        return staged == report.checkedOut ? .checked : .mixed
    }

    /// A pointer row appears when the checkout differs from the recorded commit, or a different pointer is staged.
    static func showsPointer(_ report: PointerReport) -> Bool {
        (report.checkedOut != nil && report.checkedOut != report.recorded) || report.staged != nil
    }
}

struct ChangeSection: Identifiable {
    var id: String { repository }
    var repository: String
    var name: String
    var status: RepoStatus?
    var rows: [ChangeRow]

    var fileCount: Int { rows.filter { $0.file != nil }.count }
    var pointerCount: Int { rows.count - fileCount }
    var checkState: CheckState { CheckState.combined(rows.filter(\.canToggle).map(\.checkState)) }
}

enum ChangeSections {
    /// Sections in tree order (parents before submodules). Only repositories with changes appear; the sidebar
    /// selection narrows the list to one repository; the filter matches paths.
    static func build(_ snapshot: ProjectStatusSnapshot, rootName: String, selection: SidebarSelection?,
                      filter: String) -> [ChangeSection] {
        let query = filter.trimmingCharacters(in: .whitespaces).lowercased()
        var sections: [ChangeSection] = []
        for node in snapshot.graph.initialized {
            if case .repository(let path) = selection, path != node.path { continue }
            var rows: [ChangeRow] = []
            for childPath in node.children {
                guard let child = snapshot.graph[childPath], let report = snapshot.pointers[childPath],
                      ChangeRow.showsPointer(report)
                else { continue }
                if !query.isEmpty, !childPath.lowercased().contains(query) { continue }
                rows.append(ChangeRow(id: ChangeID(repository: node.path, path: child.pathInParent, isPointer: true),
                                      kind: .pointer(submodule: childPath, report: report)))
            }
            for change in snapshot.statuses[node.path]?.changes ?? [] {
                if !query.isEmpty, !change.path.lowercased().contains(query) { continue }
                rows.append(ChangeRow(id: ChangeID(repository: node.path, path: change.path, isPointer: false), kind: .file(change)))
            }
            guard !rows.isEmpty else { continue }
            sections.append(ChangeSection(repository: node.path, name: node.isRoot ? rootName : node.path,
                                          status: snapshot.statuses[node.path], rows: rows))
        }
        return sections
    }
}

// MARK: - Actions

extension ProjectSession {
    /// Stages (checks) or unstages (unchecks) rows, grouped per repository. Pointer rows that can't be staged are
    /// skipped. Refreshes the affected repositories right after.
    func setStaged(_ rows: [ChangeRow], staged: Bool) {
        let usable = rows.filter(\.canToggle)
        guard !usable.isEmpty, let runner = appModelRunner else { return }
        let stager = Stager(runner: runner, root: root, patchDirectory: paths.patchDirectory)
        let title = Self.title(staged ? "Stage" : "Unstage", usable)
        let action = ActionContext(ActionInfo(title: title), recorder: log)
        let byRepository = Dictionary(grouping: usable, by: \.id.repository)
        enqueueIndexWrite { [self] in
            for (repository, rows) in byRepository.sorted(by: { $0.key < $1.key }) {
                let paths = rows.flatMap { row -> [String] in
                    if let file = row.file { return Stager.paths(for: file) }
                    return [row.id.path]
                }
                let hasCommits = status?.statuses[repository]?.headCommit != nil
                let result = staged
                    ? await stager.stage(paths, in: repository, action: action)
                    : await stager.unstage(paths, in: repository, hasCommits: hasCommits, action: action)
                if case .failure(let error) = result {
                    await Alerts.showGitError(title: "Couldn't \(staged ? "stage" : "unstage") the changes", error: error)
                }
            }
            await refresh(repositories: Set(byRepository.keys))
        }
    }

    /// Stages one hunk of the unstaged diff, or unstages one hunk of the staged diff.
    func apply(_ hunk: Hunk, of diff: FileDiff, file: FileChange, in repository: String, stage: Bool) {
        guard let runner = appModelRunner else { return }
        let stager = Stager(runner: runner, root: root, patchDirectory: paths.patchDirectory)
        let action = ActionContext(ActionInfo(title: "\(stage ? "Stage" : "Unstage") hunk \(hunk.index + 1) of \(file.fileName)"),
                                   recorder: log)
        enqueueIndexWrite { [self] in
            if case .failure(let error) = await stager.apply(hunk, of: diff, in: repository, reverse: !stage, action: action) {
                await Alerts.showGitError(title: "Couldn't \(stage ? "stage" : "unstage") the hunk", error: error)
            }
            await refresh(repositories: [repository])
        }
    }

    /// Stages (or unstages) selected lines: one patch per hunk, applied with `git apply --cached --recount`.
    func applyLines(_ patches: [Data], file: FileChange, in repository: String, stage: Bool) {
        guard let runner = appModelRunner else { return }
        let stager = Stager(runner: runner, root: root, patchDirectory: paths.patchDirectory)
        let action = ActionContext(ActionInfo(title: "\(stage ? "Stage" : "Unstage") selected lines of \(file.fileName)"), recorder: log)
        enqueueIndexWrite { [self] in
            for patch in patches {
                if case .failure(let error) = await stager.apply(patch: patch, in: repository, reverse: !stage, action: action) {
                    await Alerts.showGitError(title: "Couldn't \(stage ? "stage" : "unstage") the selected lines", error: error)
                    break
                }
            }
            await refresh(repositories: [repository])
        }
    }

    /// The plan that discards these rows (files only; pointer rows can't be discarded here).
    func discardPlan(for rows: [ChangeRow]) -> (plan: Plan, items: [Discarder.Item])? {
        let items = rows.compactMap { row in row.file.map { Discarder.Item(repository: row.id.repository, change: $0) } }
            .filter { !$0.change.path.hasSuffix("/") }
        guard !items.isEmpty else { return nil }
        let withoutCommits = Set(items.map(\.repository).filter { status?.statuses[$0]?.headCommit == nil })
        return (Discarder.plan(items, projectRoot: root, repositoriesWithoutCommits: withoutCommits, rootName: name), items)
    }

    /// The rows the Changes list shows: sidebar selection and filter applied, collapsed groups included.
    var visibleChangeRows: [ChangeRow] {
        guard let status else { return [] }
        return ChangeSections.build(status, rootName: name, selection: selection, filter: changesFilter).flatMap(\.rows)
    }

    /// Whether any repository has changed files (enables Repository › Discard All Changes…).
    var hasFileChanges: Bool {
        status?.statuses.values.contains { !$0.changes.isEmpty } ?? false
    }

    /// Discard All Changes… (Repository menu, ⌥⌘⌫) or a group header's "Discard N Changes in …": asks to discard
    /// every file the list shows, or one group's. Pointer rows are skipped. The sheet says when the list was
    /// narrowed, so "all" can't be mistaken for more (or less) than it is. Beeps when there's nothing to discard.
    func requestDiscardAll(in section: ChangeSection? = nil) {
        let rows = section?.rows ?? visibleChangeRows
        guard let (plan, items) = discardPlan(for: rows) else {
            NSSound.beep()
            return
        }
        var scope = ""
        if let section {
            scope += " in \(section.name)"
        } else if case .repository(let path) = selection {
            scope += " in \(path.isEmpty ? name : path)"
        }
        let filter = changesFilter.trimmingCharacters(in: .whitespaces)
        if !filter.isEmpty { scope += " matching “\(filter)”" }
        var notes: [String] = []
        if !scope.isEmpty { notes.append("Only files\(scope), as the list shows them.") }
        if rows.contains(where: \.id.isPointer) { notes.append("Submodule commits in the parent stay as they are.") }
        discardRequest = DiscardRequest(plan: plan, items: items, note: notes.isEmpty ? nil : notes.joined(separator: " "))
    }

    /// Copies the files to the Trash, then runs the approved discard plan. Returns where the copies went.
    func discard(_ plan: Plan, items: [Discarder.Item]) async -> URL? {
        guard let runner = appModelRunner else { return nil }
        let backup: URL?
        do {
            // Off the main thread: discarding everything can mean copying hundreds of files (or a few large ones).
            let root = root, name = name
            backup = try await Task.detached { try Discarder.backUp(items, projectRoot: root, rootName: name) }.value
        } catch {
            await Alerts.showGitError(title: "Nothing was discarded",
                                      error: GitCommandError(commandLine: "", message: "GitFuse couldn't copy the files to the Trash first: \(error.localizedDescription)"))
            return nil
        }
        do {
            let approved = try plan.approve(confirmingDestructiveSteps: true)
            let result = await approved.run(with: runner, action: ActionContext(ActionInfo(title: plan.title), recorder: log))
            if let failure = result.failure {
                await Alerts.showGitError(title: "Discarding stopped", error: failure)
            }
        } catch {
            return nil
        }
        await refresh(repositories: Set(items.map(\.repository)))
        return backup
    }

    private static func title(_ verb: String, _ rows: [ChangeRow]) -> String {
        if rows.count == 1, let row = rows.first {
            return row.id.isPointer ? "\(verb) \(row.id.path)" : "\(verb) \((row.id.path as NSString).lastPathComponent)"
        }
        return "\(verb) \(rows.count) changes"
    }
}
