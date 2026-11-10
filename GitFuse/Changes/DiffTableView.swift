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
    /// For syntax colouring (by extension).
    var fileName: String? = nil
    /// Old on the left, new on the right (VS Code's side-by-side); otherwise one column (unified).
    var sideBySide = false
    /// The selected rows (indexes into `rows`, line rows only), for staging selected lines. Unified view only.
    var onSelectLines: ((IndexSet) -> Void)? = nil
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
        coordinator.onSelectLines = onSelectLines
        guard coordinator.rows != rows || coordinator.documentID != documentID || coordinator.sideBySide != sideBySide else { return }
        let sameDocument = coordinator.documentID == documentID && coordinator.sideBySide == sideBySide
        let origin = scroll.contentView.bounds.origin
        coordinator.rows = rows
        coordinator.documentID = documentID
        coordinator.sideBySide = sideBySide
        coordinator.language = DiffSyntax.language(forFileName: fileName)
        coordinator.rebuild()
        if let table = coordinator.table, let column = table.tableColumns.first {
            column.minWidth = sideBySide ? 400 : DiffMetrics.contentWidth(for: rows)
            column.width = max(column.minWidth, scroll.contentSize.width)
            // Side by side fits the window (each half clips long lines); unified scrolls sideways.
            scroll.hasHorizontalScroller = !sideBySide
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
        /// What the table shows: a source row, or (side by side) an old/new pair of line rows.
        enum Display {
            case row(Int)
            case pair(old: Int?, new: Int?)
        }

        var rows: [DiffTableRow] = []
        var documentID = ""
        var sideBySide = false
        var language: DiffSyntax.Language?
        var display: [Display] = []
        /// The changed part of a line that was replaced (word-level highlight), by source row.
        var emphasis: [Int: NSRange] = [:]
        var toggleHunk: (DiffLoader.Side, Int) -> Void = { _, _ in }
        var onSelectLines: ((IndexSet) -> Void)?
        weak var table: NSTableView?

        /// Pairs removed and added lines (for side by side and the word-level highlight).
        func rebuild() {
            emphasis = [:]
            display = []
            var index = 0
            while index < rows.count {
                guard case .line(let line) = rows[index], line.kind == .removed || line.kind == .added else {
                    if case .line = rows[index] { display.append(sideBySide ? .pair(old: index, new: index) : .row(index)) } else { display.append(.row(index)) }
                    index += 1
                    continue
                }
                // A run of removed lines, then the added lines that replace them.
                var removed: [Int] = []
                var added: [Int] = []
                while index < rows.count, case .line(let l) = rows[index], l.kind == .removed { removed.append(index); index += 1 }
                while index < rows.count, case .line(let l) = rows[index], l.kind == .added { added.append(index); index += 1 }
                for (old, new) in zip(removed, added) {
                    guard case .line(let a) = rows[old], case .line(let b) = rows[new],
                          let ranges = DiffSyntax.changedRanges(old: DiffMetrics.displayText(a.text), new: DiffMetrics.displayText(b.text))
                    else { continue }
                    emphasis[old] = ranges.old
                    emphasis[new] = ranges.new
                }
                if sideBySide {
                    for k in 0..<max(removed.count, added.count) {
                        display.append(.pair(old: k < removed.count ? removed[k] : nil, new: k < added.count ? added[k] : nil))
                    }
                } else {
                    display += (removed + added).map(Display.row)
                }
            }
        }

        func numberOfRows(in tableView: NSTableView) -> Int { display.count }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            guard case .row(let source) = display[row] else { return DiffMetrics.lineHeight }
            switch rows[source] {
            case .line: return DiffMetrics.lineHeight
            case .hunk: return 30
            case .section: return 30
            case .message: return 44
            }
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
            switch display[row] {
            case .pair: return true
            case .row(let source): if case .line = rows[source] { return true } else { return false }
            }
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard let table, let onSelectLines, !sideBySide else { return }
            var selected = IndexSet()
            for row in table.selectedRowIndexes where row < display.count {
                if case .row(let source) = display[row] { selected.insert(source) }
            }
            onSelectLines(selected)
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            let source: Int
            switch display[row] {
            case .pair(let old, let new):
                let view = tableView.makeView(withIdentifier: DiffPairView.identifier, owner: nil) as? DiffPairView ?? DiffPairView()
                view.configure(old: old.flatMap(line), new: new.flatMap(line), oldEmphasis: old.flatMap { emphasis[$0] },
                               newEmphasis: new.flatMap { emphasis[$0] }, language: language)
                return view
            case .row(let index):
                source = index
            }
            switch rows[source] {
            case .line(let line):
                let view = tableView.makeView(withIdentifier: DiffLineView.identifier, owner: nil) as? DiffLineView ?? DiffLineView()
                view.configure(line, emphasis: emphasis[source], language: language)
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

        private func line(_ index: Int) -> DiffLine? {
            if case .line(let line) = rows[index] { line } else { nil }
        }

        /// The selected lines as text, for ⌘C (side by side: the new side, or the old one when there's no new line).
        func selectedText(_ indexes: IndexSet) -> String {
            indexes.compactMap { index -> String? in
                guard index < display.count else { return nil }
                let source: Int? = switch display[index] {
                case .row(let row): row
                case .pair(let old, let new): new ?? old
                }
                guard let source, let line = line(source), line.kind != .noNewlineMarker else { return nil }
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

/// One line's text: syntax colours, and a stronger tint behind the part that changed (word-level).
@MainActor
enum DiffLineText {
    static func draw(_ line: DiffLine, at point: NSPoint, emphasis: NSRange?, language: DiffSyntax.Language?, clipWidth: CGFloat? = nil) {
        let text = DiffMetrics.displayText(line.text)
        if let emphasis, emphasis.length > 0 {
            let tint: NSColor = line.kind == .added ? .systemGreen : .systemRed
            tint.withAlphaComponent(0.32).setFill()
            NSRect(x: point.x + CGFloat(emphasis.location) * DiffMetrics.characterWidth, y: point.y - 1,
                   width: CGFloat(emphasis.length) * DiffMetrics.characterWidth, height: DiffMetrics.lineHeight - 2).fill()
        }
        let base: NSColor = line.kind == .noNewlineMarker ? .secondaryLabelColor : .labelColor
        let string = NSMutableAttributedString(string: text, attributes: [.font: DiffMetrics.font, .foregroundColor: base])
        if let language, line.kind != .noNewlineMarker { DiffSyntax.highlight(string, language: language) }
        if let clipWidth {
            NSGraphicsContext.saveGraphicsState()
            NSRect(x: point.x, y: 0, width: clipWidth, height: DiffMetrics.lineHeight).clip()
            string.draw(at: point)
            NSGraphicsContext.restoreGraphicsState()
        } else {
            string.draw(at: point)
        }
    }
}

/// A diff line: old and new line numbers, the +/− marker and the text, on a green/red background.
final class DiffLineView: NSView {
    static let identifier = NSUserInterfaceItemIdentifier("DiffLineView")

    private(set) var line: DiffLine?
    private var emphasis: NSRange?
    private var language: DiffSyntax.Language?

    func configure(_ line: DiffLine, emphasis: NSRange?, language: DiffSyntax.Language?) {
        self.line = line
        self.emphasis = emphasis
        self.language = language
        needsDisplay = true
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

        let markerColor: NSColor = switch line.kind {
        case .added: .systemGreen
        case .removed: .systemRed
        default: .secondaryLabelColor
        }
        (marker as NSString).draw(at: NSPoint(x: DiffMetrics.gutterWidth - 4, y: y),
                                  withAttributes: [.font: DiffMetrics.font, .foregroundColor: markerColor])
        DiffLineText.draw(line, at: NSPoint(x: DiffMetrics.gutterWidth + 10, y: y), emphasis: emphasis, language: language)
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

/// Side by side: the old line (number and text) on the left, the new one on the right.
final class DiffPairView: NSView {
    static let identifier = NSUserInterfaceItemIdentifier("DiffPairView")
    private var old: DiffLine?
    private var new: DiffLine?
    private var oldEmphasis: NSRange?
    private var newEmphasis: NSRange?
    private var language: DiffSyntax.Language?

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.identifier
    }

    convenience init() { self.init(frame: .zero) }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    func configure(old: DiffLine?, new: DiffLine?, oldEmphasis: NSRange?, newEmphasis: NSRange?, language: DiffSyntax.Language?) {
        self.old = old
        self.new = new
        self.oldEmphasis = oldEmphasis
        self.newEmphasis = newEmphasis
        self.language = language
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let half = bounds.width / 2
        drawSide(old, number: old?.oldNumber, x: 0, width: half, emphasis: oldEmphasis,
                 tint: old?.kind == .removed ? NSColor.systemRed.withAlphaComponent(0.15) : nil, empty: old == nil)
        drawSide(new, number: new?.newNumber, x: half, width: half, emphasis: newEmphasis,
                 tint: new?.kind == .added ? NSColor.systemGreen.withAlphaComponent(0.16) : nil, empty: new == nil)
        NSColor.separatorColor.setFill()
        NSRect(x: half - 0.5, y: 0, width: 1, height: bounds.height).fill()
    }

    private func drawSide(_ line: DiffLine?, number: Int?, x: CGFloat, width: CGFloat, emphasis: NSRange?, tint: NSColor?, empty: Bool) {
        if empty {
            NSColor.secondaryLabelColor.withAlphaComponent(0.05).setFill()
            NSRect(x: x, y: 0, width: width, height: bounds.height).fill()
            return
        }
        if let tint {
            tint.setFill()
            NSRect(x: x, y: 0, width: width, height: bounds.height).fill()
        }
        NSColor.secondaryLabelColor.withAlphaComponent(0.06).setFill()
        NSRect(x: x, y: 0, width: DiffMetrics.numberWidth, height: bounds.height).fill()
        let y = (bounds.height - DiffMetrics.font.boundingRectForFont.height) / 2 + 1
        if let number {
            let attributes: [NSAttributedString.Key: Any] = [.font: DiffMetrics.font, .foregroundColor: NSColor.tertiaryLabelColor]
            let text = "\(number)" as NSString
            text.draw(at: NSPoint(x: x + DiffMetrics.numberWidth - text.size(withAttributes: attributes).width - 6, y: y), withAttributes: attributes)
        }
        if let line {
            let start = x + DiffMetrics.numberWidth + 8
            DiffLineText.draw(line, at: NSPoint(x: start, y: y), emphasis: emphasis, language: language, clipWidth: width - DiffMetrics.numberWidth - 12)
        }
    }

    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }

    override func accessibilityLabel() -> String? {
        [old.map { "Old: \($0.text)" }, new.map { "New: \($0.text)" }].compactMap { $0 }.joined(separator: ", ")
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
