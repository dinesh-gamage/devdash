//
//  SQLEditor.swift
//  DevDash
//
//  SQL text editor: syntax highlighting, a context-aware completion popup (see DBCompletions),
//  and the explorer's keyboard shortcuts, which work while the editor has focus.
//

import SwiftUI
import AppKit

struct SQLEditor: NSViewRepresentable {
    @Binding var text: String
    var dialect: SQLDialect = .tsql
    var onSelectionChange: ([NSRange]) -> Void = { _ in }
    /// Suggestions for the text and cursor position.
    var suggest: (_ text: String, _ cursor: Int) -> SQLCompletionResult = { _, c in
        SQLCompletionResult(range: NSRange(location: c, length: 0), items: [], minLength: 1)
    }
    var actions = SQLTextView.Actions()

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false

        let tv = SQLTextView(frame: .zero)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.isRichText = false
        tv.allowsUndo = true
        tv.font = SQLHighlighter.font
        tv.textColor = .labelColor
        tv.drawsBackground = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.textContainerInset = NSSize(width: 8, height: 8)
        tv.delegate = context.coordinator
        tv.string = text
        tv.actions = actions
        tv.suggest = suggest
        tv.dialect = dialect
        SQLHighlighter.apply(to: tv, dialect: dialect)
        scroll.documentView = tv

        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(tv, selector: #selector(SQLTextView.hideCompletions),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        DispatchQueue.main.async { tv.window?.makeFirstResponder(tv) }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = scroll.documentView as? SQLTextView else { return }
        tv.actions = actions
        tv.suggest = suggest
        tv.dialect = dialect
        if tv.string != text {
            tv.string = text
            SQLHighlighter.apply(to: tv, dialect: dialect)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: SQLEditor
        private var typed: String?

        init(_ parent: SQLEditor) { self.parent = parent }

        func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
            typed = replacementString?.count == 1 ? replacementString : (replacementString == "" ? "" : nil)
            return true
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? SQLTextView else { return }
            parent.text = tv.string
            SQLHighlighter.apply(to: tv, dialect: parent.dialect)
            tv.textChanged(typed: typed)
            typed = nil
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            parent.onSelectionChange(tv.selectedRanges.map(\.rangeValue))
        }
    }
}

// MARK: - Text view

final class SQLTextView: NSTextView {
    struct Actions {
        var run: () -> Void = {}
        var cancel: () -> Void = {}
        var save: () -> Void = {}
        var newTab: () -> Void = {}
        var closeTab: () -> Void = {}
        var quickOpen: () -> Void = {}
    }

    var actions = Actions()
    var suggest: ((String, Int) -> SQLCompletionResult)?
    var dialect: SQLDialect = .tsql
    private let popup = CompletionPopup()
    private var completionRange = NSRange(location: 0, length: 0)

    deinit { NotificationCenter.default.removeObserver(self) }

    // MARK: Completion

    /// Called after every edit. `typed` is the single character typed, "" for a delete, nil otherwise.
    func textChanged(typed: String?) {
        guard let typed else { return hideCompletions() }
        guard let c = typed.first else {
            if popup.isVisible { showCompletions(force: false) }   // backspace keeps filtering
            return
        }
        if c.isLetter || c.isNumber || c == "_" || c == "." || c == "@" || c == "#" {
            showCompletions(force: c == ".")
        } else {
            hideCompletions()
        }
    }

    private func showCompletions(force: Bool) {
        guard let suggest, window != nil else { return }
        let cursor = selectedRange().location
        let result = suggest(string, cursor)
        let typedLength = result.range.length
        guard !result.items.isEmpty, force || popup.isVisible || typedLength >= result.minLength else { return hideCompletions() }
        completionRange = result.range
        let caret = firstRect(forCharacterRange: NSRange(location: result.range.location, length: 0), actualRange: nil)
        popup.show(result.items, below: caret, parent: window!) { [weak self] item in self?.accept(item) }
    }

    @objc func hideCompletions() { popup.hide() }

    private func accept(_ item: SQLSuggestion) {
        let range = completionRange
        hideCompletions()
        guard NSMaxRange(range) <= (string as NSString).length else { return }
        let text = needsBrackets(item.text) ? SQLText.bracket(item.text) : item.text
        insertText(text, replacementRange: range)
    }

    private func needsBrackets(_ name: String) -> Bool {
        name.range(of: #"^[A-Za-z_#@][\w@$#]*$"#, options: .regularExpression) == nil
    }

    override func resignFirstResponder() -> Bool {
        hideCompletions()
        return super.resignFirstResponder()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { hideCompletions() }
        super.viewWillMove(toWindow: newWindow)
    }

    override func mouseDown(with event: NSEvent) {
        hideCompletions()
        super.mouseDown(with: event)
    }

    // MARK: Keys

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if flags == .command {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "\r": hideCompletions(); actions.run(); return true
            case ".": actions.cancel(); return true
            case "s": actions.save(); return true
            case "t": actions.newTab(); return true
            case "w": actions.closeTab(); return true
            case "o": actions.quickOpen(); return true
            case "/": toggleComment(); return true
            case "l": selectLines(); return true
            case "d": deleteLines(); return true
            case "]": indentLines(out: false); return true
            case "[": indentLines(out: true); return true
            default: break
            }
        }
        if flags == [.command, .shift] {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "k": deleteLines(); return true
            case "d": duplicateLines(down: true); return true
            default: break
            }
        }
        if flags == .control, event.charactersIgnoringModifiers == " " {
            showCompletions(force: true)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if mods.contains(.option), !mods.contains(.command), event.keyCode == 125 || event.keyCode == 126 {
            hideCompletions()
            let down = event.keyCode == 125
            mods.contains(.shift) ? duplicateLines(down: down) : moveLines(down: down)   // ⇧⌥↑↓ / ⌥↑↓
            return
        }
        if mods.contains(.command), !mods.contains(.option), !mods.contains(.control), (123...126).contains(event.keyCode) {
            hideCompletions()
            let shift = mods.contains(.shift)
            switch (event.keyCode, shift) {
            case (125, false): duplicateLines(down: true)                 // ⌘↓ duplicate line
            case (126, false): super.keyDown(with: event)                 // ⌘↑ unchanged
            case (123, false): moveLeftAndModifySelection(nil)            // ⌘← select one character
            case (124, false): moveRightAndModifySelection(nil)           // ⌘→
            case (123, true): moveWordLeftAndModifySelection(nil)         // ⇧⌘← select one word
            case (124, true): moveWordRightAndModifySelection(nil)        // ⇧⌘→
            case (126, true): moveUpAndModifySelection(nil)               // ⇧⌘↑ select one line
            default: moveDownAndModifySelection(nil)                      // ⇧⌘↓
            }
            return
        }
        if popup.isVisible {
            switch event.keyCode {
            case 125: popup.move(1); return               // ↓
            case 126: popup.move(-1); return              // ↑
            case 36, 76, 48:                              // Return, Enter, Tab
                if let item = popup.selectedItem { accept(item) }
                return
            case 53: hideCompletions(); return            // Esc
            case 123, 124: hideCompletions()              // ← →
            default: break
            }
        }
        if event.keyCode == 96 { actions.run(); return }  // F5
        super.keyDown(with: event)
    }

    /// Tab indents a multi-line selection; otherwise four spaces.
    override func insertTab(_ sender: Any?) {
        let r = selectedRange()
        if r.length > 0, (string as NSString).substring(with: r).contains("\n") { return indentLines(out: false) }
        insertText("    ", replacementRange: r)
    }
    override func insertBacktab(_ sender: Any?) { indentLines(out: true) }   // ⇧Tab

    /// Return keeps the current line's indent.
    override func insertNewline(_ sender: Any?) {
        let ns = string as NSString
        let line = ns.substring(with: ns.lineRange(for: NSRange(location: selectedRange().location, length: 0)))
        insertText("\n" + line.prefix { $0 == " " || $0 == "\t" }, replacementRange: selectedRange())
    }

    // MARK: Line editing (VS Code keys)

    /// Text last copied as a whole line (⌘C with nothing selected); ⌘V of it goes in above the current line.
    private var copiedLine: String?

    override func copy(_ sender: Any?) {
        guard selectedRange().length == 0 else { copiedLine = nil; return super.copy(sender) }
        var (line, _) = lines(selectedLineBlock)
        line += "\n"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(line, forType: .string)
        copiedLine = line
    }

    override func cut(_ sender: Any?) {
        guard selectedRange().length == 0 else { copiedLine = nil; return super.cut(sender) }
        copy(sender)
        deleteLines()
    }

    override func paste(_ sender: Any?) {
        guard let line = copiedLine, NSPasteboard.general.string(forType: .string) == line, selectedRange().length == 0 else {
            return pasteAsPlainText(sender)
        }
        let sel = selectedRange()
        let start = selectedLineBlock.location
        replace(NSRange(location: start, length: 0), with: line, select: NSRange(location: sel.location + len(line), length: 0))
    }

    /// Whole lines under the selection(s), including the last line's newline when there is one.
    private var selectedLineBlock: NSRange {
        let ns = string as NSString
        let ranges = selectedRanges.map(\.rangeValue)
        let lo = ranges.map(\.location).min() ?? 0
        let hi = ranges.map { NSMaxRange($0) - ($0.length > 0 ? 1 : 0) }.max() ?? lo
        return ns.lineRange(for: NSRange(location: lo, length: max(0, min(hi, ns.length) - lo)))
    }

    /// One undoable edit; then selects `select` (in the new text).
    private func replace(_ range: NSRange, with text: String, select: NSRange) {
        guard shouldChangeText(in: range, replacementString: text) else { return }
        replaceCharacters(in: range, with: text)
        didChangeText()
        setSelectedRange(select)
        scrollRangeToVisible(select)
    }

    /// The text of `range` without its final newline, and whether it had one.
    private func lines(_ range: NSRange) -> (String, Bool) {
        let t = (string as NSString).substring(with: range)
        return t.hasSuffix("\n") ? (String(t.dropLast()), true) : (t, false)
    }
    private func len(_ s: String) -> Int { (s as NSString).length }

    /// ⇧⌥↓ / ⇧⌥↑ / ⇧⌘D: copies the selected lines below (or above); the cursor goes with the copy below.
    func duplicateLines(down: Bool) {
        let block = selectedLineBlock, sel = selectedRange()
        let (a, nl) = lines(block)
        replace(block, with: a + "\n" + a + (nl ? "\n" : ""),
                select: NSRange(location: sel.location + (down ? len(a) + 1 : 0), length: sel.length))
    }

    /// ⌥↓ / ⌥↑: swaps the selected lines with the next (or previous) line.
    func moveLines(down: Bool) {
        let ns = string as NSString
        let block = selectedLineBlock, sel = selectedRange()
        let (a, _) = lines(block)
        if down {
            guard NSMaxRange(block) < ns.length else { return }
            let next = ns.lineRange(for: NSRange(location: NSMaxRange(block), length: 0))
            let region = NSUnionRange(block, next)
            let (b, nl) = lines(next)
            replace(region, with: b + "\n" + a + (nl ? "\n" : ""),
                    select: NSRange(location: sel.location + len(b) + 1, length: sel.length))
        } else {
            guard block.location > 0 else { return }
            let prev = ns.lineRange(for: NSRange(location: block.location - 1, length: 0))
            let region = NSUnionRange(prev, block)
            let (p, _) = lines(prev)
            let (_, nl) = lines(block)
            replace(region, with: a + "\n" + p + (nl ? "\n" : ""),
                    select: NSRange(location: sel.location - len(p) - 1, length: sel.length))
        }
    }

    /// ⇧⌘K: deletes the selected lines.
    func deleteLines() {
        var block = selectedLineBlock
        let ns = string as NSString
        // Last line: take the newline before it instead, so no empty line is left.
        if NSMaxRange(block) == ns.length, block.location > 0, !ns.substring(with: block).hasSuffix("\n") {
            block = NSRange(location: block.location - 1, length: block.length + 1)
        }
        replace(block, with: "", select: NSRange(location: min(block.location, ns.length - block.length), length: 0))
    }

    /// ⌘L: selects the current line(s); again extends to the next line.
    func selectLines() {
        let ns = string as NSString
        var block = selectedLineBlock
        if selectedRange() == block, NSMaxRange(block) < ns.length {
            block = NSUnionRange(block, ns.lineRange(for: NSRange(location: NSMaxRange(block), length: 0)))
        }
        setSelectedRange(block)
    }

    /// ⌘] / Tab indents the selected lines by four spaces; ⌘[ / ⇧Tab removes up to four.
    func indentLines(out: Bool) {
        let block = selectedLineBlock
        let lines = (string as NSString).substring(with: block).components(separatedBy: "\n")
        let changed = lines.enumerated().map { i, line -> String in
            if i == lines.count - 1 && line.isEmpty { return line }   // after the block's final newline
            if !out { return line.isEmpty ? line : "    " + line }
            let n = line.prefix(4).prefix { $0 == " " }.count
            return line.hasPrefix("\t") ? String(line.dropFirst()) : String(line.dropFirst(n))
        }.joined(separator: "\n")
        guard changed != (string as NSString).substring(with: block) else { return }
        let length = (changed as NSString).length
        replace(block, with: changed, select: NSRange(location: block.location, length: changed.hasSuffix("\n") ? length - 1 : length))
    }

    // MARK: Comments

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        let item = NSMenuItem(title: "Toggle Comment", action: #selector(toggleComment), keyEquivalent: "/")
        item.target = self
        menu.insertItem(item, at: 0)
        menu.insertItem(.separator(), at: 1)
        return menu
    }

    /// ⌘/: comments every line touched by the selection(s) with `-- `, or uncomments them when all
    /// already are. One undo step.
    @objc func toggleComment() {
        hideCompletions()
        let ns = string as NSString
        // The whole-line block covering every selected range (column selections included).
        let ranges = selectedRanges.map(\.rangeValue)
        let lo = ranges.map(\.location).min() ?? 0
        let hi = ranges.map { NSMaxRange($0) - ($0.length > 0 ? 1 : 0) }.max() ?? lo
        let block = ns.lineRange(for: NSRange(location: lo, length: max(0, min(hi, ns.length) - lo)))
        let (text, changed) = SQLText.toggledLineComments(ns.substring(with: block))
        guard changed, shouldChangeText(in: block, replacementString: text) else { return }
        replaceCharacters(in: block, with: text)
        didChangeText()
        let length = (text as NSString).length
        setSelectedRange(NSRange(location: block.location, length: text.hasSuffix("\n") ? length - 1 : length))
    }
}

// MARK: - Completion popup

/// A borderless panel under the cursor with a plain NSTableView. It never takes focus; the text view
/// drives it. (AppKit, not SwiftUI: a SwiftUI list in a non-key panel didn't redraw reliably.)
@MainActor
final class CompletionPopup: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private var items: [SQLSuggestion] = []
    private var panel: NSPanel?
    private var table: NSTableView!
    private var onAccept: ((SQLSuggestion) -> Void)?
    private static let rowHeight: CGFloat = 24

    var isVisible: Bool { panel?.isVisible == true }
    var selectedItem: SQLSuggestion? {
        let row = table?.selectedRow ?? -1
        return items.indices.contains(row) ? items[row] : nil
    }

    func show(_ items: [SQLSuggestion], below caret: NSRect, parent: NSWindow, onAccept: @escaping (SQLSuggestion) -> Void) {
        self.onAccept = onAccept
        let panel = self.panel ?? makePanel()
        let changed = items != self.items
        self.items = items
        if changed {
            table.reloadData()
            table.selectRowIndexes([0], byExtendingSelection: false)
            table.scrollRowToVisible(0)
        }
        let height = CGFloat(min(items.count, 10)) * Self.rowHeight + 10
        panel.setFrame(NSRect(x: caret.minX - 30, y: caret.minY - height - 4, width: 420, height: height), display: true)
        if panel.parent == nil { parent.addChildWindow(panel, ordered: .above) }
        panel.orderFront(nil)
    }

    func hide() {
        guard let panel, panel.isVisible else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    func move(_ delta: Int) {
        guard !items.isEmpty else { return }
        let row = (max(table.selectedRow, 0) + delta + items.count) % items.count
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.becomesKeyOnlyIfNeeded = true

        let background = NSVisualEffectView()
        background.material = .menu
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 8
        background.layer?.masksToBounds = true

        table = NSTableView()
        table.addTableColumn(NSTableColumn(identifier: .init("item")))
        table.headerView = nil
        table.rowHeight = Self.rowHeight
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.style = .plain
        table.selectionHighlightStyle = .regular
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 4),
            scroll.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -4),
            scroll.topAnchor.constraint(equalTo: background.topAnchor, constant: 5),
            scroll.bottomAnchor.constraint(equalTo: background.bottomAnchor, constant: -5),
        ])
        panel.contentView = background
        self.panel = panel
        return panel
    }

    @objc private func clicked() {
        if let item = selectedItem { onAccept?(item) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    /// The panel is never key, so rows would draw the grey "inactive" selection. Keep it blue.
    private final class RowView: NSTableRowView {
        override var isEmphasized: Bool { get { true } set {} }
    }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { RowView() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = items[row]
        let icon = NSImageView(image: NSImage(systemSymbolName: Self.icon(item.kind), accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = Self.color(item.kind)
        let text = NSTextField(labelWithString: item.text)
        text.font = .monospacedSystemFont(ofSize: 12.5, weight: .regular)
        text.lineBreakMode = .byTruncatingTail
        let detail = NSTextField(labelWithString: item.detail)
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        detail.setContentCompressionResistancePriority(.required, for: .horizontal)
        let stack = NSStackView(views: [icon, text, NSView(), detail])
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 6, bottom: 0, right: 8)
        icon.widthAnchor.constraint(equalToConstant: 16).isActive = true
        return stack
    }

    private static func icon(_ kind: SQLSuggestion.Kind) -> String {
        switch kind {
        case .column: "c.square"
        case .table: "tablecells"
        case .view: "eye"
        case .procedure: "gearshape"
        case .function: "function"
        case .keyword: "textformat"
        case .database: "cylinder"
        case .schema: "folder"
        }
    }

    private static func color(_ kind: SQLSuggestion.Kind) -> NSColor {
        switch kind {
        case .column: .systemTeal
        case .table, .view: .systemBlue
        case .procedure, .function: .systemPurple
        case .keyword: .secondaryLabelColor
        case .database, .schema: .systemOrange
        }
    }
}

// MARK: - Highlighting

enum SQLHighlighter {
    static let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    private static let keywordFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold)
    private static let commentFont: NSFont = {
        let base = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        return NSFont(descriptor: base.fontDescriptor.withSymbolicTraits(.italic), size: 13) ?? base
    }()

    private static let numberRegex = try! NSRegularExpression(pattern: "\\b\\d+(?:\\.\\d+)?\\b")
    private static let variableRegex = try! NSRegularExpression(pattern: "@@?\\w+")
    private static let stringRegex = try! NSRegularExpression(pattern: "N?'(?:[^']|'')*'?")
    private static let commentRegex = try! NSRegularExpression(pattern: "--[^\\n]*|/\\*[\\s\\S]*?(?:\\*/|$)")

    /// Calm, Xcode-like colours (no red, which is kept for errors). Later rules win, so strings and
    /// comments override words inside them.
    static func apply(to tv: NSTextView, dialect: SQLDialect) {
        guard let storage = tv.textStorage else { return }
        let full = NSRange(location: 0, length: storage.length)
        let text = storage.string
        let rules: [(NSRegularExpression, NSColor, NSFont?)] = [
            (dialect.keywordRegex, .systemBlue, keywordFont),
            (dialect.typeRegex, .systemTeal, nil),
            (dialect.functionRegex, .systemPurple, nil),
            (numberRegex, .systemIndigo, nil),
            (variableRegex, .systemMint, nil),
            (stringRegex, .systemBrown, font),
            (commentRegex, .secondaryLabelColor, commentFont),
        ]
        storage.beginEditing()
        storage.addAttribute(.foregroundColor, value: NSColor.labelColor, range: full)
        storage.addAttribute(.font, value: font, range: full)
        for (regex, color, font) in rules {
            regex.enumerateMatches(in: text, range: full) { match, _, _ in
                guard let r = match?.range else { return }
                storage.addAttribute(.foregroundColor, value: color, range: r)
                if let font { storage.addAttribute(.font, value: font, range: r) }
            }
        }
        storage.endEditing()
    }
}
