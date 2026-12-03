//
//  VMDetailView.swift
//  DevDash
//

import SwiftUI

/// One VM: summary with chips on the left, labelled action tiles on the right, details in a box,
/// then the command output.
struct VMDetailView: View {
    @ObservedObject var state = VMManagerState.shared
    let vm: VMInfo
    @ObservedObject var output: CommandOutputViewModel
    @State private var confirmStop = false

    private var action: String? { state.manager.busy[vm.id] }
    private var busy: Bool { action != nil }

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
                details
            }
            .padding(.horizontal, 24).padding(.vertical, 20)
            Divider()
            CommandOutputView(dataSource: output)
        }
        .confirmAlert("Stop \(vm.name)?", isPresented: $confirmStop,
                      message: "Shuts the VM down. Anything running inside it ends.",
                      word: "stop", action: "Stop") {
            Task { await state.manager.stop(vm) }
        }
    }

    // MARK: Summary

    private var summary: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Circle().fill(vm.isRunning ? AppTheme.statusRunning : AppTheme.statusStopped).frame(width: 10, height: 10)
                Text(vm.name).font(.title2.weight(.semibold)).lineLimit(1)
            }
            ChipRow(chips: chips)
            if let line = greyLine {
                Text(line).font(.system(.caption, design: .monospaced)).foregroundColor(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
        }
    }

    private var chips: [(String, Color)] {
        var c: [(String, Color)] = []
        if let action {
            c.append((action, .orange))
        } else {
            c.append((vm.status, vm.isRunning ? .green : .secondary))
        }
        c.append((vm.provider.displayName, .secondary))
        if let cpus = vm.cpus { c.append((cpus == 1 ? "1 CPU" : "\(String(cpus)) CPUs", .secondary)) }
        if let mem = bytes(vm.memoryBytes) { c.append((mem, .secondary)) }
        return c
    }

    private var greyLine: String? {
        if let dir = vm.dir { return dir }
        if let port = vm.sshPort, port > 0 { return "ssh 127.0.0.1:\(String(port))" }
        return nil
    }

    @ViewBuilder
    private var tiles: some View {
        if vm.isRunning {
            tile("Stop", "stop.fill", tint: .red, disabled: busy) { confirmStop = true }
            tile("Shell", "terminal", disabled: busy) { state.manager.openShell(vm) }
        } else {
            tile("Start", "play.fill", tint: .accentColor, disabled: busy) { Task { await state.manager.start(vm) } }
        }
        tile("Refresh", "arrow.clockwise", disabled: busy || state.manager.isLoading) {
            Task { await state.manager.refresh() }
        }
        tile("Delete", "trash", tint: .red, disabled: busy) { state.vmToDelete = vm }
    }

    private func tile(_ title: String, _ icon: String, tint: Color? = nil, disabled: Bool = false, _ action: @escaping () -> Void) -> some View {
        ActionTile(title, icon, tint: tint, disabled: disabled, action: action).frame(width: 88)
    }

    // MARK: Details

    private var details: some View {
        InfoBox {
            infoLine("Provider", vm.provider.displayName)
            Divider()
            infoLine("Status", action ?? vm.status)
            if let cpus = vm.cpus { Divider(); infoLine("CPUs", String(cpus)) }
            if let mem = bytes(vm.memoryBytes) { Divider(); infoLine("Memory", mem) }
            if let disk = bytes(vm.diskBytes) { Divider(); infoLine("Disk", disk) }
            if let arch = vm.arch { Divider(); infoLine("Architecture", arch, mono: true) }
            if let port = vm.sshPort, port > 0 { Divider(); copyLine("SSH", "127.0.0.1:\(String(port))") }
            if let dir = vm.dir { Divider(); copyLine("Folder", dir) }
            Divider()
            copyLine("Shell command", vm.provider.shellCommand(vm.name))
        }
    }

    private func copyLine(_ label: String, _ value: String) -> some View {
        infoRow(label) {
            Text(value).font(.system(.callout, design: .monospaced)).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
            Button { copyToPasteboard(value) } label: { Image(systemName: "doc.on.doc") }
                .buttonStyle(.plain).foregroundColor(.secondary).pointerStyle(.link).tip("Copy")
        }
    }

    private func bytes(_ b: Int64?) -> String? {
        b.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .memory) }
    }
}
