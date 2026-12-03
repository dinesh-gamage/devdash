//
//  SlackDrafter.swift
//  DevDash
//
//  Puts a draft into a person's Slack DM in the Slack app. Never sends. Adapted from Bee.
//  1. Bring Slack forward.
//  2. Cmd+K, type the name (letters only), find exactly one person whose name starts with it, press that result.
//     Keystrokes go to Slack's process only: Cmd+K, the name's letters, Esc. Never Return.
//  3. Check the window title: "<full name> (DM) - <workspace> - …Slack".
//  4. Find "Message to <full name>", check it is empty, check Slack is still in front, set the text, read it back.
//  Any failed check stops before writing.
//

import AppKit

nonisolated enum SlackDrafter {
    static let bundleID = "com.tinyspeck.slackmacgap"

    enum Result: Equatable { case drafted(String), failed(String) }

    static var allowed: Bool { AX.trusted }

    /// Shows the macOS prompt that adds DevDash to the Accessibility list.
    static func askAccess() {
        let opts = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
    }

    static func draft(_ text: String, to spoken: String) async -> Result {
        guard AX.trusted else {
            await MainActor.run { askAccess() }
            return .failed("DevDash needs Accessibility to type into Slack. Turn on DevDash in System Settings, Privacy and Security, Accessibility, then ask again.")
        }
        let name = spoken.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, name.allSatisfy({ $0.isLetter || $0 == " " || $0 == "." || $0 == "-" || $0 == "'" }) else {
            return .failed("Say the person's name as it is in Slack, letters only.")
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .failed("No message to draft.") }
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return .failed("Slack is not installed.") }

        // 1. Bring Slack forward.
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        guard let slack = try? await NSWorkspace.shared.openApplication(at: appURL, configuration: config) else { return .failed("Couldn't open Slack.") }
        let app = AX.app(slack)
        let keys = Keys(pid: slack.processIdentifier)
        guard AX.wait(seconds: 5, { AX.frontWindow(app) }) != nil else { return .failed("Slack has no window open.") }

        // 2. Open the DM with Slack's search.
        let full: String
        switch openDM(name, app: app, keys: keys) {
        case .failure(let why): return .failed(why.text)
        case .success(let n): full = n
        }

        // 3. The window must now be that DM.
        let expected = full.lowercased() + " (dm)"
        func titleOK() -> Bool {
            guard let w = AX.frontWindow(app) else { return false }
            let t = w.title.lowercased()
            return t.hasPrefix(expected) && t.hasSuffix("slack")
        }
        guard AX.wait(seconds: 5, { titleOK() ? true : nil }) != nil else {
            let now = AX.frontWindow(app)?.title ?? "no window"
            return .failed("Slack didn't open the DM with \(full). It shows \(now). Nothing was typed.")
        }

        // 4. The message box for that person.
        let boxLabel = "message to \(full.lowercased())"
        guard let window = AX.frontWindow(app),
              let box = AX.wait(seconds: 3, { window.first { $0.role == "AXTextArea" && $0.label.lowercased() == boxLabel } }) else {
            return .failed("Couldn't find the message box for \(full). Nothing was typed.")
        }
        guard box.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failed("The message box for \(full) already has text. I left it alone.")
        }
        guard AX.isFrontmost(slack), titleOK() else { return .failed("Slack lost focus before typing. Nothing was typed.") }
        return box.setText(text) ? .drafted(full) : .failed("I couldn't confirm the text in Slack's message box. Please check it.")
    }

    /// Cmd+K, type the name, press the one person whose name starts with it. Returns their full name.
    private static func openDM(_ name: String, app: AXNode, keys: Keys) -> Swift.Result<String, JarvisError> {
        keys.press(40, command: true)   // Cmd+K
        guard let window = AX.frontWindow(app),
              let search = AX.wait(seconds: 2, { window.first { $0.subrole == "AXSearchField" } }),
              AX.wait(seconds: 2, { (search.attr(kAXFocusedAttribute) as? Bool) == true ? true : nil }) != nil else {
            keys.press(53)   // Esc
            return .failure(JarvisError("Slack's search didn't open. Nothing was typed."))
        }
        keys.type(name)
        let wanted = name.lowercased()
        // Result rows read like "Alex Morgan (away, …)". Keep people whose name starts with the spoken name.
        func person(_ n: AXNode) -> String? {
            guard n.subrole == "AXOutlineRow" else { return nil }
            let full = n.title.components(separatedBy: " (").first ?? n.title
            let f = full.lowercased()
            return f == wanted || f.hasPrefix(wanted + " ") ? full : nil
        }
        let rows = AX.wait(seconds: 4) { () -> [AXNode]? in
            let r = window.all { person($0) != nil }
            return r.isEmpty ? nil : r
        } ?? []
        let names = Set(rows.compactMap(person))
        guard rows.count == 1, let full = names.first else {
            clear(window); keys.press(53)
            return .failure(JarvisError(rows.isEmpty
                ? "I couldn't find \(name) in Slack. Nothing was typed."
                : "More than one match in Slack: \(names.sorted().prefix(4).joined(separator: ", ")). Say the full name. Nothing was typed."))
        }
        guard rows[0].press() else { clear(window); keys.press(53); return .failure(JarvisError("Couldn't open the DM with \(full).")) }
        return .success(full)
    }

    private static func clear(_ window: AXNode) {
        _ = window.first { $0.role == "AXButton" && $0.title == "Clear text" }?.press()
    }

    /// Keystrokes to Slack's process only. Just what the DM search needs: Cmd+K, letters, Esc. No Return.
    private struct Keys {
        let pid: pid_t
        func press(_ code: CGKeyCode, command: Bool = false) {
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
                e?.flags = command ? .maskCommand : []
                e?.postToPid(pid)
            }
            usleep(40_000)
        }
        func type(_ text: String) {
            for ch in text.utf16 {
                for down in [true, false] {
                    let e = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
                    var c = ch
                    e?.keyboardSetUnicodeString(stringLength: 1, unicodeString: &c)
                    e?.postToPid(pid)
                }
                usleep(40_000)
            }
        }
    }
}
