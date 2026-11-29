//
//  SQLEditor.swift
//  DevDash
//
//  SQL text editor: syntax highlighting, a context-aware completion popup (see DBCompletions),
//  and the explorer's keyboard shortcuts, which work while the editor has focus.
//

import SwiftUI
import AppKit
import Combine

struct SQLEditor: NSViewRepresentable {
    @Binding var text: String
    var dialect: SQLDialect = .tsql
    var onSelectionChange: (NSRange) -> Void = { _ in }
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
            parent.onSelectionChange(tv.selectedRange())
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

    override func insertTab(_ sender: Any?) { insertText("    ", replacementRange: selectedRange()) }
}

// MARK: - Completion popup

/// A borderless panel under the cursor. It never takes focus; the text view drives it.
@MainActor
final class CompletionPopup {
    final class Model: ObservableObject {
        @Published var items: [SQLSuggestion] = []
        @Published var selected = 0
    }

    private let model = Model()
    private var panel: NSPanel?
    private var onAccept: ((SQLSuggestion) -> Void)?
    private static let rowHeight: CGFloat = 22

    var isVisible: Bool { panel?.isVisible == true }
    var selectedItem: SQLSuggestion? { model.items.indices.contains(model.selected) ? model.items[model.selected] : nil }

    func show(_ items: [SQLSuggestion], below caret: NSRect, parent: NSWindow, onAccept: @escaping (SQLSuggestion) -> Void) {
        self.onAccept = onAccept
        if model.items != items { model.items = items; model.selected = 0 }
        let panel = self.panel ?? makePanel()
        let height = CGFloat(min(items.count, 10)) * Self.rowHeight + 8
        panel.setFrame(NSRect(x: caret.minX - 26, y: caret.minY - height - 2, width: 380, height: height), display: true)
        if panel.parent == nil { parent.addChildWindow(panel, ordered: .above) }
        panel.orderFront(nil)
    }

    func hide() {
        guard let panel, panel.isVisible else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    func move(_ delta: Int) {
        guard !model.items.isEmpty else { return }
        model.selected = (model.selected + delta + model.items.count) % model.items.count
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.becomesKeyOnlyIfNeeded = true
        let list = CompletionList(model: model, rowHeight: Self.rowHeight) { [weak self] item in self?.onAccept?(item) }
        panel.contentView = FirstMouseHostingView(rootView: list)
        self.panel = panel
        return panel
    }
}

/// Lets a click on the (never key) popup act on the first click.
private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct CompletionList: View {
    @ObservedObject var model: CompletionPopup.Model
    let rowHeight: CGFloat
    let accept: (SQLSuggestion) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                        row(item, selected: index == model.selected)
                            .id(index)
                            .onTapGesture { accept(item) }
                    }
                }
                .padding(4)
            }
            .onChange(of: model.selected) { _, index in proxy.scrollTo(index) }
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor)))
    }

    private func row(_ item: SQLSuggestion, selected: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon(item.kind))
                .foregroundColor(color(item.kind))
                .frame(width: 16)
            Text(item.text).font(.system(size: 12, design: .monospaced)).lineLimit(1)
            Spacer(minLength: 8)
            Text(item.detail).font(.system(size: 11)).foregroundColor(selected ? .white.opacity(0.8) : .secondary).lineLimit(1)
        }
        .padding(.horizontal, 6)
        .frame(height: rowHeight)
        .foregroundColor(selected ? .white : .primary)
        .background(RoundedRectangle(cornerRadius: 4).fill(selected ? Color.accentColor : .clear))
        .contentShape(Rectangle())
    }

    private func icon(_ kind: SQLSuggestion.Kind) -> String {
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

    private func color(_ kind: SQLSuggestion.Kind) -> Color {
        switch kind {
        case .column: .teal
        case .table, .view: .blue
        case .procedure, .function: .purple
        case .keyword: .secondary
        case .database, .schema: .orange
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
