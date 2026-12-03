//
//  ServiceDetailView.swift
//  DevDash
//
//  Created by Dinesh Gamage on 2026-02-20.
//

import SwiftUI

/// One service: summary with chips on the left, labelled action tiles on the right, details folded,
/// then the live output.
struct ServiceDetailView: View {
    @ObservedObject var service: ServiceRuntime
    @State private var input = ""

    /// Script services start in the background on purpose, so "outside DevDash" doesn't apply
    private var showsExternal: Bool { service.isExternallyManaged && service.config.script == nil }
    private var busy: Bool { service.processingAction != nil }
    private var pinned: Bool { service.config.pinned == true }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 18) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 24) {
                        summary.fixedSize()
                        Spacer(minLength: 16)
                        HStack(spacing: 10) { tiles }
                    }
                    VStack(alignment: .leading, spacing: 18) {
                        summary
                        FlowLayout(spacing: 10) { tiles }
                    }
                }
                if service.isRunning && showsExternal {
                    Notice("Running outside DevDash. Stop works only through its stop command. Kill & Start ends the process on the port and starts it here.")
                } else if !service.isRunning && service.hasPortConflict {
                    Notice("Port \(service.config.port ?? 0) is used by another process (PID \(service.conflictingPID ?? 0)). Kill & Restart ends it and starts this service.")
                }
                if service.acceptsInput {
                    HStack(spacing: 10) {
                        InputField("Send input to the service, then Return", text: $input)
                            .onSubmit(send)
                        Button("Send", action: send).disabled(input.isEmpty)
                    }
                }
                details
            }
            .padding(.horizontal, 24).padding(.vertical, 20)
            Divider()
            CommandOutputView(dataSource: service)
        }
        .sheet(isPresented: Binding(
            get: { service.pendingPrompt != nil },
            set: { if !$0 { service.pendingPrompt = nil } }
        )) {
            ServiceInputPrompt(service: service)
        }
        .task {
            await service.checkStatus()
        }
    }

    // MARK: Summary

    private var summary: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Circle().fill(service.isRunning ? AppTheme.statusRunning : AppTheme.statusStopped).frame(width: 10, height: 10)
                Text(service.config.name).font(.title2.weight(.semibold)).lineLimit(1)
            }
            ChipRow(chips: chips)
            Text(service.config.workingDirectory).font(.system(.caption, design: .monospaced)).foregroundColor(.secondary)
                .lineLimit(1).truncationMode(.middle)
        }
    }

    private var chips: [(String, Color)] {
        var c: [(String, Color)] = []
        switch service.processingAction {
        case .starting: c.append(("Starting", .orange))
        case .stopping: c.append(("Stopping", .orange))
        case .restarting, .killingAndRestarting: c.append(("Restarting", .orange))
        case nil: c.append(service.isRunning ? ("Running", .green) : ("Stopped", .secondary))
        }
        if let p = service.config.port { c.append((":\(p)", .accentColor)) }
        if service.config.script != nil { c.append(("Script", .secondary)) }
        if pinned { c.append(("Pinned", .secondary)) }
        if service.isRunning && showsExternal { c.append(("Outside DevDash", .orange)) }
        if !service.isRunning && service.hasPortConflict { c.append(("Port in use", .red)) }
        return c
    }

    @ViewBuilder
    private var tiles: some View {
        if service.isRunning {
            tile("Stop", "stop.fill", tint: .red, disabled: busy) { service.stop() }
            tile("Restart", "arrow.clockwise", disabled: busy) { service.restart() }
            if showsExternal { tile("Kill & Start", "bolt.fill", tint: .red, disabled: busy) { service.killAndRestart() } }
        } else if service.hasPortConflict {
            tile("Kill & Restart", "bolt.fill", tint: .red, disabled: busy) { service.killAndRestart() }
        } else {
            tile("Start", "play.fill", tint: .accentColor, disabled: busy) { service.start() }
        }
        tile("Check", "checkmark.circle") { Task { await service.checkStatus() } }
        tile(pinned ? "Unpin" : "Pin", pinned ? "pin.slash" : "pin") {
            ServiceManagerState.shared.manager.setPinned(id: service.id, !pinned)
        }
        tile("Edit", "pencil") {
            let state = ServiceManagerState.shared
            state.serviceToEdit = service
            state.showingEditService = true
        }
        tile("Delete", "trash", tint: .red) {
            let state = ServiceManagerState.shared
            state.serviceToDelete = service
            state.showingDeleteConfirmation = true
        }
    }

    private func tile(_ title: String, _ icon: String, tint: Color? = nil, disabled: Bool = false, _ action: @escaping () -> Void) -> some View {
        ActionTile(title, icon, tint: tint, disabled: disabled, action: action).frame(width: 88)
    }

    // MARK: Details

    private var details: some View {
        let c = service.config
        let env = c.environment.count + (c.secretEnv?.count ?? 0)
        return FoldBox("Details") {
            Divider()
            copyLine("Command", c.command)
            Divider()
            copyLine("Folder", c.workingDirectory)
            if let p = c.port { Divider(); infoLine("Port", "\(p)", mono: true) }
            if let s = c.script { Divider(); copyLine("Script", s.path) }
            if let stop = c.stopCommand, !stop.isEmpty, c.script == nil { Divider(); copyLine("Stop command", stop) }
            if let check = c.checkCommand, !check.isEmpty, c.script == nil { Divider(); copyLine("Check command", check) }
            if let log = c.logFile, !log.isEmpty { Divider(); copyLine("Log file", log) }
            if env > 0 {
                Divider()
                infoLine("Variables", (c.environment.keys.sorted() + (c.secretEnv?.keys.sorted().map { "\($0) (secret)" } ?? [])).joined(separator: ", "))
            }
            if let pre = c.prerequisites, !pre.isEmpty {
                Divider()
                infoLine("Runs first", pre.map(\.command).joined(separator: "; "), mono: true)
            }
        }
    }

    private func copyLine(_ label: String, _ value: String) -> some View {
        infoRow(label) {
            Text(value).font(.system(.callout, design: .monospaced)).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
            Button { copyToPasteboard(value) } label: { Image(systemName: "doc.on.doc") }
                .buttonStyle(.plain).foregroundColor(.secondary).pointerStyle(.link).tip("Copy")
        }
    }

    private func send() {
        guard !input.isEmpty else { return }
        service.sendInput(input)
        input = ""
    }
}

/// Popup for a service that is waiting for input
struct ServiceInputPrompt: View {
    @Environment(\.dismiss) var dismiss
    let service: ServiceRuntime
    @State private var answer = ""

    private var prompt: String { service.pendingPrompt ?? "" }
    private var isSecret: Bool {
        let p = prompt.lowercased()
        return ["password", "passphrase", "pin", "secret", "token"].contains { p.contains($0) }
    }

    var body: some View {
        SheetForm("\(service.config.name) Is Asking for Input", width: 600) {
            Text(prompt).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
            Group {
                if isSecret { SecureField("Answer", text: $answer) } else { TextField("Answer", text: $answer) }
            }
            .textFieldStyle(.app)
            .onSubmit(send)
        } footer: {
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Send", action: send).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
        }
    }

    private func send() {
        service.sendInput(answer)
        dismiss()
    }
}
