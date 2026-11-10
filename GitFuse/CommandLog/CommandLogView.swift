import GitFuseCore
import SwiftUI

/// The Command log (board 5): every command GitFuse ran, grouped by action, newest at the bottom.
struct CommandLogPanel: View {
    @Bindable var model: CommandLogModel
    /// "Command log | Terminal" in a project window's bottom panel; nil for the standalone app log window.
    var drawerTab: Binding<DrawerTab>?
    /// Shows a collapse button (the project window's drawer); nil for the standalone app log window.
    var collapse: (() -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            CommandLogList(model: model)
            Divider()
            footer
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }

    /// Full labels when everything fits; otherwise icon-only buttons so the repo chips keep their room (the drawer
    /// sits under the main area, next to the sidebar).
    private var header: some View {
        ViewThatFits(in: .horizontal) {
            headerContent(compact: false)
            headerContent(compact: true)
        }
        .controlSize(.small)
        .padding(.horizontal, 14)
        .frame(height: 40)
    }

    private func headerContent(compact: Bool) -> some View {
        HStack(spacing: 10) {
            if let drawerTab {
                DrawerTabPicker(selection: drawerTab)
            } else {
                Image(systemName: "terminal")
                    .foregroundStyle(.secondary)
                Text("Command log")
                    .font(.headline)
                    .fixedSize()
            }
            if !compact {
                Text(model.commandsToday == 1 ? "1 command today" : "\(model.commandsToday) commands today")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            RepoChips(model: model)
                .frame(maxWidth: .infinity, alignment: .leading)
            SearchField(text: $model.filter.searchText, prompt: compact ? "Search" : "Search commands & output")
                .frame(width: compact ? 130 : 200)
            Toggle(isOn: $model.filter.showBackground) {
                Label("Background", systemImage: "clock.arrow.circlepath")
                    .labelStyle(AdaptiveLabelStyle(iconOnly: compact))
            }
            .toggleStyle(.button)
            .help("Show background commands (startup checks, status refreshes). Hidden by default.")
            .accessibilityLabel("Background commands")
            Button {
                Pasteboard.copy(model.script(for: model.groups))
            } label: {
                Label("Copy as script", systemImage: "doc.on.doc")
                    .labelStyle(AdaptiveLabelStyle(iconOnly: compact))
            }
            .help("Copy the commands shown as a zsh script")
            .disabled(model.groups.isEmpty)
            if let collapse {
                Button(action: collapse) {
                    Image(systemName: "chevron.down")
                }
                .buttonStyle(.borderless)
                .help("Hide the Command log (⇧⌘Y)")
                .accessibilityLabel("Hide Command log")
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Image(systemName: "dollarsign")
            Text("Every command GitFuse ran, exactly as run. Output kept for 30 days.")
            Spacer()
            if model.hiddenBackgroundCount > 0 {
                Text("\(model.hiddenBackgroundCount) background commands hidden")
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }
}

/// Title and icon, or the icon alone (the title stays the accessibility label).
private struct AdaptiveLabelStyle: LabelStyle {
    var iconOnly: Bool

    func makeBody(configuration: Configuration) -> some View {
        if iconOnly {
            configuration.icon
        } else {
            HStack(spacing: 4) {
                configuration.icon
                configuration.title
            }
        }
    }
}

/// The collapsed drawer: one bar that opens the log.
struct CommandLogCollapsedBar: View {
    var model: CommandLogModel
    /// Opens the panel on the Terminal tab (nil hides the button).
    var openTerminal: (() -> Void)?
    var expand: () -> Void

    var body: some View {
        Button(action: expand) {
            HStack(spacing: 10) {
                Image(systemName: "terminal")
                    .foregroundStyle(.secondary)
                Text("Command log")
                    .font(.headline)
                if let last = model.records.last(where: { model.filter.showBackground || !$0.action.isBackground }) {
                    RecordStatusIcon(record: last)
                    Text(last.commandLine)
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                if let openTerminal {
                    Button(action: openTerminal) {
                        Label("Terminal", systemImage: "terminal")
                    }
                    .controlSize(.small)
                    .help("Open your own shell in the selected repository (⌃`)")
                }
                Image(systemName: "chevron.up")
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .frame(height: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Show the Command log (⇧⌘Y)")
        .background(Color(nsColor: .controlBackgroundColor))
    }
}

private struct RepoChips: View {
    @Bindable var model: CommandLogModel

    var body: some View {
        let repositories = model.repositories
        if repositories.count > 1 {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    chip("All repos", selected: model.filter.repository == nil) { model.filter.repository = nil }
                    ForEach(repositories, id: \.self) { repository in
                        chip(repository, selected: model.filter.repository == repository) {
                            model.filter.repository = model.filter.repository == repository ? nil : repository
                        }
                    }
                }
            }
        }
    }

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.callout)
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .foregroundStyle(selected ? Color.white : Color.primary)
                .background(Capsule().fill(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct SearchField: View {
    @Binding var text: String
    var prompt: String

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.quaternary.opacity(0.6)))
    }
}

private struct CommandLogList: View {
    var model: CommandLogModel

    var body: some View {
        let groups = model.groups
        if groups.isEmpty {
            ContentUnavailableView {
                Label(model.records.isEmpty ? "No commands yet" : "No matching commands", systemImage: "terminal")
            } description: {
                Text(model.records.isEmpty
                     ? "Every git command GitFuse runs appears here, exactly as you would type it in Terminal."
                     : "Try another repo, clear the search, or show background commands.")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(groups) { group in
                            ActionGroupView(model: model, group: group, isNewest: group.id == groups.last?.id)
                            Divider()
                        }
                        Color.clear.frame(height: 1).id(bottomID)
                    }
                }
                .onAppear { proxy.scrollTo(bottomID, anchor: .bottom) }
                .onChange(of: model.records.count) {
                    withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(bottomID, anchor: .bottom) }
                }
            }
        }
    }

    private let bottomID = "bottom"
}

private struct ActionGroupView: View {
    var model: CommandLogModel
    var group: ActionGroup
    var isNewest: Bool
    @State private var isHovering = false

    var body: some View {
        let expanded = model.isExpanded(group, isNewest: isNewest)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "chevron.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                    .frame(width: 12)
                GroupStatusIcon(status: group.status)
                Text(group.action.title)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                if group.action.isBackground {
                    Chip(text: "Background")
                }
                Text(Format.clock(group.startedAt))
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
                Text("\(group.records.count == 1 ? "1 command" : "\(group.records.count) commands") · \(Format.duration(group.totalDuration))")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if case .failed(let position, let count) = group.status {
                    Chip(text: position == count ? "stopped at \(position) of \(count)" : "failed at \(position) of \(count)",
                         tint: .red)
                }
                Spacer(minLength: 8)
                Button("Copy as script") {
                    Pasteboard.copy(model.script(for: [group]))
                }
                .buttonStyle(.link)
                .font(.callout)
                .opacity(isHovering ? 1 : 0.6)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
            .background(isHovering ? Color.primary.opacity(0.04) : .clear)
            .onHover { isHovering = $0 }
            .onTapGesture { withAnimation(.easeOut(duration: 0.12)) { model.setExpanded(!expanded, group) } }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityHint(expanded ? "Collapse" : "Expand")

            if expanded {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(group.records) { record in
                        CommandRowView(model: model, record: record)
                    }
                }
                .padding(.bottom, 6)
            }
        }
    }
}

private struct CommandRowView: View {
    var model: CommandLogModel
    var record: CommandRecord
    @State private var isHovering = false
    @Environment(\.typeIntoTerminal) private var typeIntoTerminal

    var body: some View {
        let showsDetails = model.expandedRecords.contains(record.id)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                RecordStatusIcon(record: record)
                    .frame(width: 14)
                Text("\(Text("$").foregroundStyle(.secondary)) \(record.commandLine)")
                    .font(.callout.monospaced())
                    .lineLimit(showsDetails ? nil : 1)
                    .truncationMode(.tail)
                    .textSelection(.enabled)
                Chip(text: record.repository, monospaced: true)
                Spacer(minLength: 8)
                if isHovering {
                    Button("Copy command") { Pasteboard.copy(record.commandLine) }
                        .controlSize(.small)
                }
                Text(exitText)
                    .font(.subheadline.monospaced())
                    .foregroundStyle(record.isFailure ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .help(exitHelp)
                Text(record.duration.map(Format.duration) ?? "")
                    .font(.subheadline.monospaced())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 44, alignment: .trailing)
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(showsDetails ? 90 : 0))
            }
            .padding(.vertical, 5)
            .contentShape(Rectangle())
            .onTapGesture { model.toggleOutput(record) }

            if showsDetails {
                RecordDetails(record: record)
                    .padding(.leading, 22)
                    .padding(.bottom, 6)
            }
        }
        .padding(.leading, 34)
        .padding(.trailing, 14)
        .background(isHovering ? Color.accentColor.opacity(0.06) : .clear)
        .onHover { isHovering = $0 }
        .contextMenu {
            Button("Copy Command") { Pasteboard.copy(record.commandLine) }
            Button("Copy Command with Folder") {
                Pasteboard.copy("cd \(ShellQuoting.quote(record.directory)) && \(record.commandLine)")
            }
            if let typeIntoTerminal {
                Button("Type into Terminal") { typeIntoTerminal(record.commandLine, record.directory) }
            }
            if !record.stdout.text.isEmpty || !record.stderr.text.isEmpty {
                Button("Copy Output") { Pasteboard.copy(record.stdout.text + record.stderr.text) }
            }
        }
    }

    private var exitText: String {
        switch record.status {
        case .running: "running"
        case .exited(let code): "exit \(code)"
        case .signaled(let signal): "signal \(signal)"
        case .timedOut: "timed out"
        case .cancelled: "cancelled"
        case .failedToLaunch: "didn't start"
        case .refused: "not run"
        }
    }

    private var exitHelp: String {
        switch record.status {
        case .exited(let code) where code != 0 && !record.isFailure:
            "Exit \(code) is a normal answer for this command, not an error."
        case .refused(let reason): reason
        case .failedToLaunch(let reason): reason
        default: ""
        }
    }
}

private struct RecordDetails: View {
    var record: CommandRecord
    @State private var showsFullOutput = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !record.stdout.text.isEmpty {
                OutputBlock(text: limited(record.stdout.text), isError: false)
            }
            if !record.stderr.text.isEmpty {
                OutputBlock(text: limited(record.stderr.text), isError: record.isFailure)
            }
            if record.isFailure, case .exited = record.status {
                FailureHelpButton(arguments: record.arguments, output: record.stderr.text + "\n" + record.stdout.text)
            }
            if record.stdout.text.count + record.stderr.text.count > Self.displayLimit, !showsFullOutput {
                Button("Show all output") { showsFullOutput = true }
                    .buttonStyle(.link)
                    .font(.subheadline)
            }
            if record.stdout.isTruncated || record.stderr.isTruncated {
                Label("Showing the start and end of \(Format.bytes(max(record.stdout.byteCount, record.stderr.byteCount))) of output.",
                      systemImage: "scissors")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if record.stdout.text.isEmpty, record.stderr.text.isEmpty, record.note == nil, record.status.isFinished {
                Text("No output.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if let note = record.note {
                Label(note, systemImage: "info.circle")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if case .refused(let reason) = record.status {
                Label(reason, systemImage: "nosign")
                    .font(.subheadline)
                    .foregroundStyle(.red)
            }
            if case .failedToLaunch(let reason) = record.status {
                Label(reason, systemImage: "exclamationmark.triangle")
                    .font(.subheadline)
                    .foregroundStyle(.red)
            }
            Text(context)
                .font(.subheadline.monospaced())
                .foregroundStyle(.tertiary)
                .textSelection(.enabled)
        }
    }

    private static let displayLimit = 20_000

    private func limited(_ text: String) -> String {
        guard !showsFullOutput, text.count > Self.displayLimit else { return text }
        return String(text.prefix(Self.displayLimit)) + "\n…"
    }

    private var context: String {
        var parts = ["in \(FilePaths.abbreviatingHome(record.directory))"]
        if !record.environment.isEmpty {
            parts.append(record.environment.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))
        }
        if record.displayExecutable != record.executablePath {
            parts.append(record.executablePath)
        }
        return parts.joined(separator: " · ")
    }
}

private struct OutputBlock: View {
    var text: String
    var isError: Bool

    var body: some View {
        Text(text.hasSuffix("\n") ? String(text.dropLast()) : text)
            .font(.system(size: 11.5, design: .monospaced))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 6)
            .padding(.horizontal, 10)
            .background(isError ? Color.red.opacity(0.10) : Color.primary.opacity(0.04))
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(isError ? Color.red : Color.secondary.opacity(0.4))
                    .frame(width: 2)
            }
    }
}

/// Icon for one command. Colour always comes with a distinct shape (and the exit text next to it).
struct RecordStatusIcon: View {
    var record: CommandRecord

    var body: some View {
        Group {
            switch record.status {
            case .running:
                ProgressView().controlSize(.mini)
            case .exited where !record.isFailure:
                Image(systemName: "checkmark").foregroundStyle(.green)
            case .exited, .signaled, .failedToLaunch:
                Image(systemName: "xmark").foregroundStyle(.red)
            case .timedOut:
                Image(systemName: "clock.badge.xmark").foregroundStyle(.red)
            case .cancelled:
                Image(systemName: "stop.circle").foregroundStyle(.orange)
            case .refused:
                Image(systemName: "nosign").foregroundStyle(.red)
            }
        }
        .font(.callout.weight(.semibold))
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        switch record.status {
        case .running: "Running"
        case .exited where !record.isFailure: "Succeeded"
        case .timedOut: "Timed out"
        case .cancelled: "Cancelled"
        case .refused: "Not run"
        default: "Failed"
        }
    }
}

private struct GroupStatusIcon: View {
    var status: ActionGroup.Status

    var body: some View {
        switch status {
        case .running:
            ProgressView().controlSize(.small)
        case .succeeded:
            Image(systemName: "checkmark.circle").foregroundStyle(.green).accessibilityLabel("Succeeded")
        case .failed:
            Image(systemName: "xmark.circle").foregroundStyle(.red).accessibilityLabel("Failed")
        }
    }
}
