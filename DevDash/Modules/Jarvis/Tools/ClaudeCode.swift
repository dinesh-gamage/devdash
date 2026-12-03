//
//  ClaudeCode.swift
//  DevDash
//
//  Jarvis and Claude Code sessions.
//  Status: running `claude` processes (their folders, from lsof) plus the tail of each session's own log in
//  ~/.claude/projects/<folder>/<session>.jsonl. Read only. Nothing in ~/.claude is changed.
//  Reading: the last prompt and Claude's last reply, with keys and tokens removed (Redactor), cut short.
//  Sending (after a yes): bring the project's VS Code window forward, check a terminal has the focus, paste, Return.
//  If the focus is not a terminal, the prompt is left on the clipboard and nothing is typed.
//

import AppKit

nonisolated struct ClaudeSessionInfo: Sendable {
    let project: String
    let cwd: String
    let branch: String
    let running: Bool
    let state: String
    let updated: Date
    let lastPrompt: String
    let lastReply: String
}

nonisolated enum ClaudeCode {
    static let projectsDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")

    /// Folders of running Claude Code processes.
    static func runningFolders() async -> Set<String> {
        let env = ProcessInfo.processInfo.environment
        let pids = await ShellCommand.run("/usr/bin/pgrep", ["-d", ",", "-x", "claude"], env: env).stdout
        guard !pids.isEmpty else { return [] }
        let r = await ShellCommand.run("/usr/sbin/lsof", ["-p", pids, "-a", "-d", "cwd", "-Fn"], env: env)
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return Set(r.stdout.split(separator: "\n").filter { $0.hasPrefix("n") }.map { String($0.dropFirst()) }
            .filter { $0 != home && $0 != "/" })
    }

    /// Sessions active in the last `hours`, newest first. One per folder (its newest log).
    static func sessions(hours: Double = 12) async -> [ClaudeSessionInfo] {
        let running = await runningFolders()
        let fm = FileManager.default
        let since = Date().addingTimeInterval(-hours * 3600)
        var out: [ClaudeSessionInfo] = []
        var seen = Set<String>()
        // Running folders first, then any folder whose log changed recently.
        var dirs: [(URL, String?)] = running.map { (projectsDir.appendingPathComponent(encode($0)), $0) }
        for d in (try? fm.contentsOfDirectory(at: projectsDir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            if let m = try? d.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, m > since {
                dirs.append((d, nil))
            }
        }
        for (dir, knownCwd) in dirs where !seen.contains(dir.lastPathComponent) {
            seen.insert(dir.lastPathComponent)
            let logs = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
                .filter { $0.pathExtension == "jsonl" }
                .map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
            guard let newest = logs.max(by: { $0.1 < $1.1 }), newest.1 > since || knownCwd != nil else { continue }
            var info = read(newest.0, updated: newest.1)
            let cwd = knownCwd ?? info.cwd
            let isRunning = running.contains(cwd)
            info = ClaudeSessionInfo(project: URL(fileURLWithPath: cwd).lastPathComponent, cwd: cwd, branch: info.branch,
                                     running: isRunning, state: isRunning ? info.state : "closed", updated: newest.1,
                                     lastPrompt: info.lastPrompt, lastReply: info.lastReply)
            out.append(info)
        }
        return out.sorted { $0.updated > $1.updated }
    }

    /// Claude Code names a project folder by replacing every non letter or digit in the path with "-".
    static func encode(_ path: String) -> String {
        String(path.map { $0.isLetter || $0.isNumber ? $0 : "-" })
    }

    /// State, last prompt and last reply from the end of a session log (last 512 KB only).
    static func read(_ url: URL, updated: Date) -> ClaudeSessionInfo {
        var tail = Data()
        if let h = try? FileHandle(forReadingFrom: url) {
            let size = (try? h.seekToEnd()) ?? 0
            try? h.seek(toOffset: size > 512_000 ? size - 512_000 : 0)
            tail = (try? h.readToEnd()) ?? Data()
            try? h.close()
        }
        let lines = String(decoding: tail, as: UTF8.self).split(separator: "\n").reversed()
        var state: String?, prompt = "", reply = "", cwd = "", branch = ""
        let age = Date().timeIntervalSince(updated)
        for line in lines {
            guard let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let type = o["type"] as? String else { continue }
            if cwd.isEmpty, let c = o["cwd"] as? String { cwd = c }
            if branch.isEmpty, let b = o["gitBranch"] as? String { branch = b }
            if o["isSidechain"] as? Bool == true || o["isMeta"] as? Bool == true { continue }
            let msg = o["message"] as? [String: Any] ?? [:]
            let parts = msg["content"] as? [[String: Any]] ?? []
            switch type {
            case "system" where state == nil && o["subtype"] as? String == "turn_duration":
                state = "finished its turn and is waiting for you"
            case "assistant":
                if state == nil {
                    if let tool = parts.last(where: { $0["type"] as? String == "tool_use" })?["name"] as? String {
                        state = age > 20 ? "is waiting, probably for your permission to run \(tool)" : "is running \(tool)"
                    } else if msg["stop_reason"] as? String == "end_turn" {
                        state = "finished its turn and is waiting for you"
                    } else {
                        state = "is working"
                    }
                }
                if reply.isEmpty {
                    reply = parts.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined(separator: "\n")
                }
            case "user":
                let isResult = parts.contains { $0["type"] as? String == "tool_result" }
                if state == nil { state = age > 120 ? "has been quiet for \(Int(age / 60)) minutes" : "is working" }
                if prompt.isEmpty, !isResult {
                    let text = (msg["content"] as? String)
                        ?? parts.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined(separator: " ")
                    if !text.hasPrefix("<") { prompt = text }
                }
            default: break
            }
            if state != nil, !reply.isEmpty, !prompt.isEmpty, !cwd.isEmpty { break }
        }
        return ClaudeSessionInfo(project: "", cwd: cwd, branch: branch, running: true, state: state ?? "has no activity yet",
                                 updated: updated, lastPrompt: short(prompt, 300), lastReply: short(reply, 900))
    }

    static func short(_ s: String, _ n: Int) -> String {
        let clean = Redactor.clean(s).text.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.count > n ? String(clean.prefix(n)) + "…" : clean
    }

    // MARK: Send a prompt

    enum SendResult { case sent, clipboard(String) }

    /// Brings the VS Code window for `cwd` forward. If a terminal has the keyboard focus there, pastes and presses
    /// Return. Otherwise leaves the prompt on the clipboard.
    @MainActor
    static func send(_ prompt: String, to s: ClaudeSessionInfo) async -> SendResult {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(prompt, forType: .string)
        guard AX.trusted else {
            SlackDrafter.askAccess()
            return .clipboard("DevDash needs Accessibility to type into VS Code. The prompt is on the clipboard.")
        }
        guard let code = NSRunningApplication.runningApplications(withBundleIdentifier: "com.microsoft.VSCode").first else {
            return .clipboard("VS Code is not running. The prompt is on the clipboard.")
        }
        let app = AX.app(code)
        let folder = s.project.lowercased()
        let windows = ((app.attr(kAXWindowsAttribute) as? [AXUIElement]) ?? []).map(AXNode.init)
        guard let win = windows.first(where: { $0.title.lowercased().contains(folder) }) else {
            return .clipboard("No VS Code window shows \(s.project). The prompt is on the clipboard.")
        }
        code.activate()
        AXUIElementPerformAction(win.el, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(win.el, kAXMainAttribute as CFString, kCFBooleanTrue)
        try? await Task.sleep(for: .milliseconds(500))
        let focused = (app.attr(kAXFocusedUIElementAttribute)).map { AXNode(el: $0 as! AXUIElement) }
        let what = [focused?.role, focused?.label, focused?.string(kAXRoleDescriptionAttribute)].compactMap { $0 }.joined(separator: " | ")
        JarvisLog.write("claude", "VS Code focus: \(what)")
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == code.processIdentifier,
              AX.frontWindow(app)?.title.lowercased().contains(folder) == true,
              what.lowercased().contains("terminal") else {
            return .clipboard("The \(s.project) window is in front, but its terminal does not have the focus. Click the Claude terminal and press Command V, then Return.")
        }
        post(9, command: true, pid: code.processIdentifier)   // Cmd+V
        try? await Task.sleep(for: .milliseconds(400))
        post(36, command: false, pid: code.processIdentifier)  // Return
        return .sent
    }

    private static func post(_ key: CGKeyCode, command: Bool, pid: pid_t) {
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down)
            e?.flags = command ? .maskCommand : []
            e?.postToPid(pid)
        }
    }
}
