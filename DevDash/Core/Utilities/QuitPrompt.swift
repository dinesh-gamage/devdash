//
//  QuitPrompt.swift
//  DevDash
//
//  On quit, if services are running, ask which to stop. Stops run through each service's own stop,
//  then the app quits. Services left running are found again by port/check on the next launch.
//  The window stays open while stopping and shows progress.
//

import AppKit
import SwiftUI
import Combine

@MainActor
enum QuitPrompt {
    private static var stopping = false
    private static var window: NSWindow?

    static func shouldTerminate() -> NSApplication.TerminateReply {
        if stopping { return .terminateLater }
        let running = ServiceManagerState.shared.manager.servicesList.filter(\.isRunning)
        guard !running.isEmpty else { return .terminateNow }

        let model = QuitModel(running: running)
        let win = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 200),
                          styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        let host = NSHostingView(rootView: QuitPromptView(model: model))
        host.sizingOptions = [.preferredContentSize]
        win.contentView = host
        win.center()
        window = win

        NSApp.activate(ignoringOtherApps: true)
        switch NSApp.runModal(for: win) {
        case .OK:
            let chosen = model.chosen
            guard !chosen.isEmpty else { close(); return .terminateNow }
            stopping = true
            model.stoppingTotal = chosen.count
            model.stoppingLeft = chosen.compactMap { id in model.all.first { $0.id == id }?.name }
            Task {
                await stop(chosen, model)
                close()
                NSApp.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        case .continue:
            close()
            return .terminateNow
        default:
            close()
            return .terminateCancel
        }
    }

    private static func close() { window?.orderOut(nil); window = nil }

    /// Stops each service and waits until it reports stopped, at most 20 s in all.
    private static func stop(_ ids: [UUID], _ model: QuitModel) async {
        let manager = ServiceManagerState.shared.manager
        let runtimes = ids.compactMap(manager.getRuntime(id:))
        runtimes.forEach { $0.stop() }
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            let left = runtimes.filter { $0.isRunning || $0.processingAction != nil }
            model.stoppingLeft = left.map(\.config.name)
            if left.isEmpty { break }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
    }
}

// MARK: - Model

@MainActor
final class QuitModel: ObservableObject {
    struct Group: Identifiable { let id: String; let title: String; let services: [ServiceInfo] }

    let groups: [Group]
    @Published var picked: Set<UUID>
    /// Set once stopping starts.
    @Published var stoppingTotal: Int?
    @Published var stoppingLeft: [String] = []

    init(running: [ServiceInfo]) {
        // Services that belong to a stack are listed under it; the rest under "Services".
        var left = running
        var groups: [Group] = []
        for stack in StackManager.shared.stacks {
            let ids = stack.members.compactMap { m -> UUID? in if case .service(let id) = m { return id } else { return nil } }
            let members = ids.compactMap { id in left.first { $0.id == id } }
            if members.isEmpty { continue }
            left.removeAll { s in members.contains { $0.id == s.id } }
            groups.append(Group(id: "stack-\(stack.id)", title: "\(stack.name) stack", services: members))
        }
        if !left.isEmpty {
            groups.append(Group(id: "other", title: groups.isEmpty ? "Running services" : "Other services",
                                services: left.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }))
        }
        self.groups = groups
        picked = Set(running.map(\.id))
    }

    var all: [ServiceInfo] { groups.flatMap(\.services) }
    var chosen: [UUID] { all.map(\.id).filter(picked.contains) }

    func toggle(_ ids: [UUID]) {
        if ids.allSatisfy(picked.contains) { picked.subtract(ids) } else { picked.formUnion(ids) }
    }
}

// MARK: - View

private struct QuitPromptView: View {
    @ObservedObject var model: QuitModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if let total = model.stoppingTotal { progress(total) } else { list }
            Divider()
            footer
        }
        .frame(width: 560)
        .controlSize(.extraLarge)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 4) {
                Text(model.stoppingTotal == nil ? "Quit DevDash?" : "Stopping services").font(.title3.weight(.semibold))
                Text(model.stoppingTotal == nil
                     ? "\(model.all.count) service\(model.all.count == 1 ? " is" : "s are") running. Ticked ones stop first. Unticked ones keep running, and DevDash finds them again next time."
                     : "DevDash quits when they have stopped, or after 20 seconds.")
                    .font(.callout).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 22).padding(.top, 26).padding(.bottom, 16)
    }

    private var list: some View {
        let ids = model.all.map(\.id)
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                InfoBox {
                    CheckRow(on: ids.allSatisfy(model.picked.contains), toggle: { model.toggle(ids) }) {
                        Text(model.picked.isEmpty ? "Stop none" : "Stop \(model.picked.count) of \(ids.count)")
                            .font(.callout.weight(.medium))
                        Spacer(minLength: 0)
                    }
                }
                ForEach(model.groups) { g in group(g) }
            }
            .padding(.horizontal, 22).padding(.vertical, 16)
        }
        .frame(height: min(440, CGFloat(model.all.count) * 41 + CGFloat(model.groups.count) * 40 + 90))
    }

    private func group(_ g: QuitModel.Group) -> some View {
        let gids = g.services.map(\.id)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(g.title).font(.callout.weight(.semibold))
                Text("\(g.services.count)").font(.callout).foregroundColor(.secondary)
                Spacer()
                if model.groups.count > 1 {
                    Button(gids.allSatisfy(model.picked.contains) ? "Untick all" : "Tick all") { model.toggle(gids) }
                        .buttonStyle(.link).pointerStyle(.link)
                }
            }
            InfoBox {
                ForEach(Array(g.services.enumerated()), id: \.element.id) { i, s in
                    if i > 0 { Divider() }
                    CheckRow(on: model.picked.contains(s.id), toggle: { model.toggle([s.id]) }) {
                        Text(s.name).font(.callout)
                        Spacer(minLength: 8)
                        if let p = s.port {
                            Text(verbatim: ":\(p)").font(.system(.caption, design: .monospaced)).foregroundColor(.secondary)
                        }
                    }
                }
            }
        }
    }

    private func progress(_ total: Int) -> some View {
        let done = total - model.stoppingLeft.count
        return VStack(alignment: .leading, spacing: 10) {
            ProgressView(value: Double(done), total: Double(max(total, 1)))
            Text(model.stoppingLeft.isEmpty ? "All stopped"
                 : "\(done) of \(total) stopped. Waiting for \(model.stoppingLeft.prefix(3).joined(separator: ", "))\(model.stoppingLeft.count > 3 ? " and \(model.stoppingLeft.count - 3) more" : "")")
                .font(.callout).foregroundColor(.secondary)
        }
        .padding(.horizontal, 22).padding(.vertical, 20)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if model.stoppingTotal == nil {
                Button("Cancel") { NSApp.stopModal(withCode: .cancel) }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Quit, Leave Running") { NSApp.stopModal(withCode: .continue) }
                Button(model.picked.isEmpty ? "Quit" : "Stop \(model.picked.count) & Quit") { NSApp.stopModal(withCode: .OK) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            } else {
                ProgressView().controlSize(.small)
                Text("Stopping").font(.callout).foregroundColor(.secondary)
                Spacer()
                Button("Quit Now") { NSApp.reply(toApplicationShouldTerminate: true) }
                    .tip("Quit without waiting. Services still stopping finish on their own.")
            }
        }
        .padding(.horizontal, 22).padding(.vertical, 14)
    }
}
