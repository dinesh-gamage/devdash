//
//  AX.swift
//  DevDash
//
//  Accessibility helpers for Jarvis (from Bee). Read helpers, press on a checked control,
//  one write (set a text field's value). No Return. Each adapter checks its target before acting.
//

import ApplicationServices
import AppKit

nonisolated struct AXNode: @unchecked Sendable {
    let el: AXUIElement

    func attr(_ a: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(el, a as CFString, &v) == .success ? v : nil
    }
    func string(_ a: String) -> String { (attr(a) as? String) ?? "" }
    var role: String { string(kAXRoleAttribute) }
    var subrole: String { string(kAXSubroleAttribute) }
    var title: String { string(kAXTitleAttribute) }
    var label: String { title.isEmpty ? string(kAXDescriptionAttribute) : title }
    var value: String { string(kAXValueAttribute) }
    var children: [AXNode] { ((attr(kAXChildrenAttribute) as? [AXUIElement]) ?? []).map(AXNode.init) }

    /// Depth-first search, bounded so a huge page cannot hang Jarvis.
    func first(maxNodes: Int = 20_000, _ match: (AXNode) -> Bool) -> AXNode? {
        var stack = [self], seen = 0
        while let n = stack.popLast(), seen < maxNodes {
            seen += 1
            if match(n) { return n }
            stack.append(contentsOf: n.children.reversed())
        }
        return nil
    }

    func all(maxNodes: Int = 20_000, _ match: (AXNode) -> Bool) -> [AXNode] {
        var stack = [self], seen = 0, out: [AXNode] = []
        while let n = stack.popLast(), seen < maxNodes {
            seen += 1
            if match(n) { out.append(n) }
            stack.append(contentsOf: n.children.reversed())
        }
        return out
    }

    /// Presses a control the adapter has identified and checked (a DM result, a details button).
    func press() -> Bool { AXUIElementPerformAction(el, kAXPressAction as CFString) == .success }

    /// The only write: replace a text field's contents. Returns true when reading it back matches.
    func setText(_ text: String) -> Bool {
        AXUIElementSetAttributeValue(el, kAXValueAttribute as CFString, text as CFString)
        usleep(300_000)
        return value.trimmingCharacters(in: .whitespacesAndNewlines) == text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

nonisolated enum AX {
    static var trusted: Bool { AXIsProcessTrusted() }

    /// The app's root element. Electron apps (Slack) only expose their contents after AXManualAccessibility is set.
    static func app(_ running: NSRunningApplication) -> AXNode {
        let el = AXUIElementCreateApplication(running.processIdentifier)
        AXUIElementSetMessagingTimeout(el, 3)
        AXUIElementSetAttributeValue(el, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        return AXNode(el: el)
    }

    static func frontWindow(_ app: AXNode) -> AXNode? {
        (app.attr(kAXFocusedWindowAttribute)).map { AXNode(el: $0 as! AXUIElement) }
            ?? ((app.attr(kAXWindowsAttribute) as? [AXUIElement])?.first).map(AXNode.init)
    }

    /// Polls until `check` returns a value or the time runs out.
    static func wait<T>(seconds: Double = 4, _ check: () -> T?) -> T? {
        let end = Date().addingTimeInterval(seconds)
        repeat {
            if let v = check() { return v }
            usleep(200_000)
        } while Date() < end
        return nil
    }

    static func isFrontmost(_ app: NSRunningApplication) -> Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
    }
}
