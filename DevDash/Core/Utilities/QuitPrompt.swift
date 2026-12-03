//
//  QuitPrompt.swift
//  DevDash
//
//  On quit, if services are running, ask which to stop. Stops run through each service's own stop,
//  then the app quits. Services left running are found again by port/check on the next launch.
//

import AppKit

@MainActor
enum QuitPrompt {
    private static var stopping = false

    static func shouldTerminate() -> NSApplication.TerminateReply {
        if stopping { return .terminateLater }
        let running = ServiceManagerState.shared.manager.servicesList.filter(\.isRunning)
        guard !running.isEmpty else { return .terminateNow }

        let alert = NSAlert()
        alert.messageText = "Stop running services before quitting?"
        alert.informativeText = "Unticked services keep running after DevDash quits."
        alert.addButton(withTitle: "Stop Selected & Quit")
        alert.addButton(withTitle: "Quit, Leave Running")
        alert.addButton(withTitle: "Cancel")

        let boxes = running.map { s -> NSButton in
            let b = NSButton(checkboxWithTitle: s.name, target: nil, action: nil)
            b.state = .on
            return b
        }
        let stack = NSStackView(views: boxes)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.frame = NSRect(x: 0, y: 0, width: 300, height: CGFloat(boxes.count) * 22)
        alert.accessoryView = stack

        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            let chosen = zip(running, boxes).filter { $0.1.state == .on }.map(\.0.id)
            guard !chosen.isEmpty else { return .terminateNow }
            stopping = true
            Task { await stop(chosen); NSApp.reply(toApplicationShouldTerminate: true) }
            return .terminateLater
        case .alertSecondButtonReturn:
            return .terminateNow
        default:
            return .terminateCancel
        }
    }

    /// Stops each service and waits until it reports stopped, at most 20 s in all.
    private static func stop(_ ids: [UUID]) async {
        let manager = ServiceManagerState.shared.manager
        let runtimes = ids.compactMap(manager.getRuntime(id:))
        runtimes.forEach { $0.stop() }
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline, runtimes.contains(where: { $0.isRunning || $0.processingAction != nil }) {
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
    }
}
