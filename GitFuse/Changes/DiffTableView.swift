import AppKit
import GitFuseCore
import SwiftUI

/// One row of the diff table.
enum DiffTableRow: Hashable {
    /// "Staged" / "Not staged", when a file has both.
    case section(String)
    /// A hunk header with its checkbox: checked = the hunk is staged.
    case hunk(side: DiffLoader.Side, index: Int, title: String, checked: Bool, enabled: Bool)
    case line(DiffLine)
    case message(String)
}

/// The diff, drawn by an AppKit table so files with tens of thousands of lines scroll smoothly. Rows are drawn
/// directly (no text views); ⌘C copies the selected lines.
struct DiffTableView: NSViewRepresentable {
    let rows: [DiffTableRow]
    /// Identifies the file; the scroll position resets when it changes and is kept otherwise (e.g. after staging a hunk).
    let documentID: String
    let toggleHunk: (DiffLoader.Side, Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let table = DiffNSTableView()
        table.headerView = nil
        table.intercellSpacing = .zero
        table.selectionHighlightStyle = .regular
        table.allowsMultipleSelection = true
        table.backgroundColor = .textBackgroundColor
        table.usesAlternatingRowBackgroundColors = false
        table.gridStyleMask = []
        table.style = .plain
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("diff"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        table.coordinator = context.coordinator

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = .textBackgroundColor
        context.coordinator.table = table
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.toggleHunk = toggleHunk
        guard coordinator.rows != rows || coordinator.documentID != documentID else { return }
        let sameDocument = coordinator.documentID == documentID
        let origin = scroll.contentView.bounds.origin
        coordinator.rows = rows
        coordinator.documentID = documentID
        if let table = coordinator.table, let column = table.tableColumns.first {
            column.minWidth = DiffMetrics.contentWidth(for: rows)
            column.width = max(column.minWidth, scroll.contentSize.width)
            table.reloadData()
            if sameDocument {
                scroll.contentView.scroll(to: origin)
            } else {
                table.scrollRowToVisible(0)
                scroll.contentView.scroll(to: .zero)
            }
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var rows: [DiffTableRow] = []
        var documentID = ""
        var toggleHunk: (DiffLoader.Side, Int) -> Void = { _, _ in }
        weak var table: NSTableView?

        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            switch rows[row] {
            case .line: DiffMetrics.lineHeight
            case .hunk: 30
            case .section: 30
            case .message: 44
            }
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
            if case .line = rows[row] { true } else { false }
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            switch rows[row] {
            case .line(let line):
                let view = tableView.makeView(withIdentifier: DiffLineView.identifier, owner: nil) as? DiffLineView ?? DiffLineView()
                view.line = line
                return view
            case .hunk(let side, let index, let title, let checked, let enabled):
                let view = tableView.makeView(withIdentifier: DiffHunkView.identifier, owner: nil) as? DiffHunkView ?? DiffHunkView()
                view.configure(title: title, checked: checked, enabled: enabled) { [weak self] in
                    self?.toggleHunk(side, index)
                }
                return view
            case .section(let title):
                let view = tableView.makeView(withIdentifier: DiffLabelView.identifier, owner: nil) as? DiffLabelView ?? DiffLabelView()
                view.configure(text: title, bold: true)
                return view
            case .message(let text):
                let view = tableView.makeView(withIdentifier: DiffLabelView.identifier, owner: nil) as? DiffLabelView ?? DiffLabelView()
                view.configure(text: text, bold: false)
                return view
            }
        }

        /// The selected lines as text, for ⌘C.
        func selectedText(_ indexes: IndexSet) -> String {
            indexes.compactMap { index -> String? in
                guard index < rows.count, case .line(let line) = rows[index], line.kind != .noNewlineMarker else { return nil }
                return line.text
            }
            .joined(separator: "\n")
        }
    }
}

@MainActor
enum DiffMetrics {
    static let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    static let lineHeight: CGFloat = 18
    static let numberWidth: CGFloat = 44
    static let gutterWidth: CGFloat = numberWidth * 2 + 22
    static let characterWidth: CGFloat = ("M" as NSString).size(withAttributes: [.font: font]).width

    /// Wide enough for the longest line, so long lines scroll horizontally instead of wrapping.
    static func contentWidth(for rows: [DiffTableRow]) -> CGFloat {
        var longest = 0
        for row in rows {
            if case .line(let line) = row { longest = max(longest, line.text.count + line.text.filter { $0 == "\t" }.count * 3) }
        }
        return gutterWidth + CGFloat(longest) * characterWidth + 24
    }

    static func displayText(_ text: String) -> String {
        text.replacingOccurrences(of: "\t", with: "    ")
    }
}

/// Copies selected lines with ⌘C.
final class DiffNSTableView: NSTableView {
    weak var coordinator: DiffTableView.Coordinator?

    @objc func copy(_ sender: Any?) {
        guard let text = coordinator?.selectedText(selectedRowIndexes), !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(copy(_:)) { return !selectedRowIndexes.isEmpty }
        return super.validateUserInterfaceItem(item)
    }
}

/// A diff line: old and new line numbers, the +/− marker and the text, on a green/red background.
final class DiffLineView: NSView {
    static let identifier = NSUserInterfaceItemIdentifier("DiffLineView")

    var line: DiffLine? {
        didSet { needsDisplay = true }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.identifier
    }

    convenience init() { self.init(frame: .zero) }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let line else { return }
        let background: NSColor?
        let marker: String
        switch line.kind {
        case .added:
            background = NSColor.systemGreen.withAlphaComponent(0.16)
            marker = "+"
        case .removed:
            background = NSColor.systemRed.withAlphaComponent(0.15)
            marker = "−"
        case .context, .noNewlineMarker:
            background = nil
            marker = " "
        }
        if let background {
            background.setFill()
            bounds.fill()
        }
        // Gutter.
        NSColor.secondaryLabelColor.withAlphaComponent(0.06).setFill()
        NSRect(x: 0, y: 0, width: DiffMetrics.gutterWidth - 8, height: bounds.height).fill()

        let numberAttributes: [NSAttributedString.Key: Any] = [
            .font: DiffMetrics.font, .foregroundColor: NSColor.tertiaryLabelColor,
        ]
        let y = (bounds.height - DiffMetrics.font.boundingRectForFont.height) / 2 + 1
        func drawNumber(_ number: Int?, x: CGFloat) {
            guard let number else { return }
            let text = "\(number)" as NSString
            let width = text.size(withAttributes: numberAttributes).width
            text.draw(at: NSPoint(x: x + DiffMetrics.numberWidth - width - 6, y: y), withAttributes: numberAttributes)
        }
        drawNumber(line.oldNumber, x: 0)
        drawNumber(line.newNumber, x: DiffMetrics.numberWidth)

        let textColor: NSColor = line.kind == .noNewlineMarker ? .secondaryLabelColor : .labelColor
        let markerColor: NSColor = switch line.kind {
        case .added: .systemGreen
        case .removed: .systemRed
        default: .secondaryLabelColor
        }
        (marker as NSString).draw(at: NSPoint(x: DiffMetrics.gutterWidth - 4, y: y),
                                  withAttributes: [.font: DiffMetrics.font, .foregroundColor: markerColor])
        (DiffMetrics.displayText(line.text) as NSString).draw(
            at: NSPoint(x: DiffMetrics.gutterWidth + 10, y: y),
            withAttributes: [.font: DiffMetrics.font, .foregroundColor: textColor]
        )
    }

    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }

    override func accessibilityLabel() -> String? {
        guard let line else { return nil }
        let prefix = switch line.kind {
        case .added: "Added: "
        case .removed: "Removed: "
        default: ""
        }
        return prefix + line.text
    }
}

/// "☑ Hunk 1 of 2  @@ -12,6 +12,21 @@ class TokenRefresher" on a tinted bar.
final class DiffHunkView: NSView {
    static let identifier = NSUserInterfaceItemIdentifier("DiffHunkView")
    private let checkbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let label = NSTextField(labelWithString: "")
    private var onToggle: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.identifier
        wantsLayer = true
        checkbox.target = self
        checkbox.action = #selector(toggled)
        label.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .medium)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        for view in [checkbox, label] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            checkbox.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            checkbox.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: checkbox.trailingAnchor, constant: 6),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
        ])
    }

    convenience init() { self.init(frame: .zero) }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(title: String, checked: Bool, enabled: Bool, onToggle: @escaping () -> Void) {
        label.stringValue = title
        checkbox.state = checked ? .on : .off
        checkbox.isEnabled = enabled
        checkbox.setAccessibilityLabel(checked ? "Hunk staged. Uncheck to unstage" : "Hunk not staged. Check to stage")
        self.onToggle = onToggle
    }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.08).cgColor
    }

    override var wantsUpdateLayer: Bool { true }

    @objc private func toggled() {
        onToggle?()
    }
}

/// A section title ("Staged", "Not staged") or a message ("Binary file").
final class DiffLabelView: NSView {
    static let identifier = NSUserInterfaceItemIdentifier("DiffLabelView")
    private let label = NSTextField(wrappingLabelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.identifier
        label.translatesAutoresizingMaskIntoConstraints = false
        label.isSelectable = true
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -14),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    convenience init() { self.init(frame: .zero) }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(text: String, bold: Bool) {
        label.stringValue = text
        label.font = bold ? .systemFont(ofSize: 12, weight: .semibold) : .systemFont(ofSize: 12)
        label.textColor = bold ? .labelColor : .secondaryLabelColor
    }
}
