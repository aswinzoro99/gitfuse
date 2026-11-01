import Foundation
import GitFuseCore
import Observation

/// Mirrors a `CommandLog` on the main actor for the Command log drawer, with the drawer's filters and
/// expansion state.
@MainActor @Observable
final class CommandLogModel {
    private var window = CommandRecordWindow()
    var records: [CommandRecord] { window.records }
    var filter = CommandLogFilter()
    /// The project root's chip label (shown first); nil for the app log.
    let rootLabel: String?
    private var expandedGroups: Set<UUID> = []
    private var collapsedGroups: Set<UUID> = []
    private(set) var expandedRecords: Set<UUID> = []
    @ObservationIgnored private var listener: Task<Void, Never>?
    @ObservationIgnored private var pending: [CommandRecord] = []
    @ObservationIgnored private var flushTask: Task<Void, Never>?

    init(log: CommandLog, rootLabel: String?) {
        self.rootLabel = rootLabel
        listener = Task { [weak self] in
            for await event in await log.events() {
                guard let self else { return }
                self.apply(event)
            }
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        flushTask?.cancel()
    }

    /// Changes are applied in batches (at most ~10 times a second), so a status refresh across many repos doesn't
    /// redraw the drawer for every command.
    private func apply(_ event: CommandLogEvent) {
        switch event {
        case .snapshot(let snapshot):
            pending = []
            flushTask?.cancel()
            flushTask = nil
            window.replaceAll(snapshot)
        case .upsert(let record):
            pending.append(record)
            guard flushTask == nil else { return }
            flushTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled else { return }
                self?.flush()
            }
        }
    }

    private func flush() {
        flushTask = nil
        let batch = pending
        pending = []
        for record in batch { window.upsert(record) }
    }

    // MARK: - Derived

    var groups: [ActionGroup] { CommandLogGrouping.groups(records, filter: filter) }

    var repositories: [String] {
        CommandLogGrouping.repositories(in: records, showBackground: filter.showBackground, rootLabel: rootLabel)
    }

    /// Commands started today, background ones included only when shown.
    var commandsToday: Int {
        let calendar = Calendar.current
        return records.filter { calendar.isDateInToday($0.startedAt) && (filter.showBackground || !$0.action.isBackground) }
            .count
    }

    var hiddenBackgroundCount: Int {
        filter.showBackground ? 0 : records.filter(\.action.isBackground).count
    }

    // MARK: - Expansion

    /// The newest group and failed groups start expanded; everything else starts collapsed.
    func isExpanded(_ group: ActionGroup, isNewest: Bool) -> Bool {
        if collapsedGroups.contains(group.id) { return false }
        if expandedGroups.contains(group.id) { return true }
        if case .failed = group.status { return true }
        return isNewest
    }

    func setExpanded(_ expanded: Bool, _ group: ActionGroup) {
        if expanded {
            expandedGroups.insert(group.id)
            collapsedGroups.remove(group.id)
        } else {
            collapsedGroups.insert(group.id)
            expandedGroups.remove(group.id)
        }
    }

    func toggleOutput(_ record: CommandRecord) {
        if expandedRecords.contains(record.id) {
            expandedRecords.remove(record.id)
        } else {
            expandedRecords.insert(record.id)
        }
    }

    // MARK: - Copy

    func script(for groups: [ActionGroup]) -> String {
        CommandLogGrouping.script(for: groups)
    }
}
