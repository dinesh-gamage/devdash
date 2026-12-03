//
//  CodeEditor.swift
//  DevDash
//
//  Monospaced text editor with regex syntax colouring. `BashHighlighter` colours shell scripts.
//  Same colour rules approach as SQLHighlighter: later rules win, so strings and comments override words in them.
//

import SwiftUI
import AppKit

struct CodeEditor: NSViewRepresentable {
    @Binding var text: String
    var highlighter: (NSTextView) -> Void = { BashHighlighter.apply(to: $0) }
    /// false = read-only preview (text can still be selected and copied).
    var editable = true

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        let tv = scroll.documentView as! NSTextView
        tv.delegate = context.coordinator
        tv.isRichText = false
        tv.allowsUndo = true
        tv.font = BashHighlighter.font
        tv.drawsBackground = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.textContainerInset = NSSize(width: 8, height: 8)
        tv.isEditable = editable
        tv.string = text
        highlighter(tv)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = scroll.documentView as? NSTextView else { return }
        if tv.isEditable != editable { tv.isEditable = editable }
        guard tv.string != text else { return }
        tv.string = text
        highlighter(tv)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: CodeEditor
        init(_ parent: CodeEditor) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            parent.text = tv.string
            parent.highlighter(tv)
        }
    }
}

enum BashHighlighter {
    static let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    private static let bold = NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold)
    private static let italic: NSFont = NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(.italic), size: 13) ?? font

    private static let keywords = try! NSRegularExpression(pattern:
        #"\b(if|then|else|elif|fi|for|while|until|do|done|case|esac|in|function|return|exit|local|export|readonly|set|source|shift|trap|break|continue)\b"#)
    private static let builtins = try! NSRegularExpression(pattern:
        #"\b(echo|printf|cd|test|read|eval|exec|kill|sleep|mkdir|rm|cp|mv|cat|grep|sed|awk|docker|colima|sudo|nc|lsof)\b"#)
    private static let variables = try! NSRegularExpression(pattern: #"\$\{[^}]*\}|\$[A-Za-z_][A-Za-z0-9_]*|\$[0-9@#?*$!-]"#)
    private static let numbers = try! NSRegularExpression(pattern: #"(?<![\w.])\d+(?![\w.])"#)
    private static let strings = try! NSRegularExpression(pattern: #""(?:[^"\\]|\\.)*"?|'[^']*'?"#)
    private static let comments = try! NSRegularExpression(pattern: #"(?m)(?:^|(?<=\s))#.*$"#)

    static func apply(to tv: NSTextView) {
        guard let storage = tv.textStorage else { return }
        let full = NSRange(location: 0, length: storage.length)
        let text = storage.string
        let rules: [(NSRegularExpression, NSColor, NSFont?)] = [
            (keywords, .systemBlue, bold),
            (builtins, .systemPurple, nil),
            (numbers, .systemIndigo, nil),
            (strings, .systemBrown, nil),
            (variables, .systemTeal, nil),      // after strings: "$VAR" stays readable inside quotes
            (comments, .secondaryLabelColor, italic),
        ]
        storage.beginEditing()
        storage.addAttribute(.foregroundColor, value: NSColor.labelColor, range: full)
        storage.addAttribute(.font, value: font, range: full)
        for (regex, color, f) in rules {
            regex.enumerateMatches(in: text, range: full) { m, _, _ in
                guard let r = m?.range else { return }
                storage.addAttribute(.foregroundColor, value: color, range: r)
                if let f { storage.addAttribute(.font, value: f, range: r) }
            }
        }
        storage.endEditing()
    }
}
