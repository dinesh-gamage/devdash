//
//  EngineDetailView.swift
//  DevDash
//
//  Created by Dinesh Gamage on 2026-02-25.
//
//  One engine host: summary with chips on the left, labelled action tiles on the right,
//  details folded, then the live output.
//

import SwiftUI

/// Start / stop / restart an engine host (Colima or Apple's container system).
/// For Colima it also creates, edits and deletes the instance.
struct EngineDetailView: View {
    @ObservedObject var host: EngineRuntime
    @ObservedObject var state = DockerManagerState.shared
    @State private var showingConfig = false
    @State private var confirmStop = false
    @State private var confirmRestart = false
    @State private var confirmDelete = false
    @State private var deleteWithData = false

    /// Colima with no instance yet
    private var needsSetup: Bool { host.engine == .docker && host.colima == nil }
    private var busy: Bool { host.processingAction != nil }
    private var containerCount: Int { state.manager.containers(for: host.engine).count }
    private var runningCount: Int { state.manager.containers(for: host.engine).filter { $0.status == .running }.count }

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
                if needsSetup && !busy {
                    Notice("Colima has no instance yet. Create Instance sets one up with the Docker runtime and starts it.")
                }
                details
            }
            .padding(.horizontal, 24).padding(.vertical, 20)
            Divider()
            CommandOutputView(dataSource: host)
        }
        .sheet(isPresented: $showingConfig) {
            ColimaConfigView(host: host)
        }
        .confirmAlert("Stop \(host.name)?", isPresented: $confirmStop,
                      message: stopMessage("stops"), word: "stop", action: "Stop") {
            host.stop()
        }
        .confirmAlert("Restart \(host.name)?", isPresented: $confirmRestart,
                      message: stopMessage("restarts"), action: "Restart") {
            host.restart()
        }
        .confirmAlert(deleteWithData ? "Delete Colima and Its Data?" : "Delete the Colima Instance?",
                      isPresented: $confirmDelete,
                      message: deleteWithData
                        ? "Deletes the Colima instance with all its images, containers and volumes. That cannot be undone."
                        : "Deletes the Colima instance. Images and volumes are kept for the next instance.",
                      word: "delete", action: "Delete") {
            host.deleteColima(withData: deleteWithData)
        }
        .task {
            await host.checkStatus()
        }
    }

    private func stopMessage(_ verb: String) -> String {
        runningCount > 0
            ? "This \(verb) \(host.name). Its \(runningCount) running container\(runningCount == 1 ? "" : "s") stop too."
            : "This \(verb) \(host.name)."
    }

    // MARK: Summary

    private var summary: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Circle().fill(host.isRunning ? AppTheme.statusRunning : AppTheme.statusStopped).frame(width: 10, height: 10)
                Text(host.name).font(.title2.weight(.semibold)).lineLimit(1)
            }
            ChipRow(chips: chips)
            Text(host.engine.hostDescription).font(.callout).foregroundColor(.secondary).lineLimit(1)
        }
    }

    private var chips: [(String, Color)] {
        var c: [(String, Color)] = []
        switch host.processingAction {
        case .starting: c.append(("Starting", .orange))
        case .stopping: c.append(("Stopping", .orange))
        case .restarting, .killingAndRestarting: c.append(("Restarting", .orange))
        case nil: c.append(host.isRunning ? ("Running", .green) : needsSetup ? ("Not set up", .orange) : ("Stopped", .secondary))
        }
        if let col = host.colima {
            if let cpus = col.cpus { c.append(("\(String(cpus)) CPU", .secondary)) }
            if let mem = col.memoryGiB { c.append(("\(String(mem)) GiB", .secondary)) }
        }
        c.append(("\(String(containerCount)) container\(containerCount == 1 ? "" : "s")", .secondary))
        return c
    }

    // MARK: Tiles

    @ViewBuilder
    private var tiles: some View {
        if needsSetup {
            tile("Create", "plus", tint: .accentColor, disabled: busy) { showingConfig = true }
        } else if host.isRunning {
            tile("Stop", "stop.fill", tint: .red, disabled: busy) { confirmStop = true }
            tile("Restart", "arrow.clockwise", disabled: busy) { confirmRestart = true }
        } else {
            tile("Start", "play.fill", tint: .accentColor, disabled: busy) { host.start() }
        }
        tile("Check", "checkmark.circle", disabled: busy) { Task { await host.checkStatus() } }
        tile("Containers", "shippingbox") { state.selectedSection = .containers(host.engine) }
        if host.engine == .docker && !needsSetup {
            tile("Edit", "pencil", disabled: busy) { showingConfig = true }
            ActionMenuTile("Delete", "trash", options: ["Delete, keep data", "Delete everything"]) { i in
                deleteWithData = i == 1
                confirmDelete = true
            }
            .frame(width: 88)
            .disabled(busy)
        }
    }

    private func tile(_ title: String, _ icon: String, tint: Color? = nil, disabled: Bool = false, _ action: @escaping () -> Void) -> some View {
        ActionTile(title, icon, tint: tint, disabled: disabled, action: action).frame(width: 88)
    }

    // MARK: Details

    private var details: some View {
        FoldBox("Details", summary: host.engine == .docker ? "colima" : "container system") {
            Divider()
            infoLine("Command line tool", host.engine.cli, mono: true)
            Divider()
            infoLine("Start command", ([host.engine.startArgs.tool] + host.engine.startArgs.args).joined(separator: " "), mono: true)
            if let col = host.colima {
                Divider(); infoLine("Instance", col.name, mono: true)
                if let cpus = col.cpus { Divider(); infoLine("CPUs", String(cpus)) }
                if let mem = col.memoryGiB { Divider(); infoLine("Memory", "\(String(mem)) GiB") }
                if let disk = col.diskGiB { Divider(); infoLine("Disk", "\(String(disk)) GiB") }
                if let runtime = col.runtime { Divider(); infoLine("Runtime", runtime) }
            }
            Divider()
            infoLine("Containers in DevDash", "\(String(containerCount)) (\(String(runningCount)) running)")
        }
    }
}

/// Create the Colima instance, or change its specs
struct ColimaConfigView: View {
    @Environment(\.dismiss) var dismiss
    @ObservedObject var host: EngineRuntime

    @State private var cpus = 2
    @State private var memoryGiB = 4
    @State private var diskGiB = 100

    private var creating: Bool { host.colima == nil }
    private let maxCPUs = ProcessInfo.processInfo.processorCount
    private let maxMemoryGiB = Int(ProcessInfo.processInfo.physicalMemory / 1_073_741_824)
    /// Colima can grow a disk but not shrink it
    private var minDiskGiB: Int { host.colima?.diskGiB ?? 10 }

    var body: some View {
        SheetForm(creating ? "Create Colima Instance" : "Edit Colima Instance",
                  subtitle: creating
                    ? "Creates the default Colima instance with the Docker runtime and starts it."
                    : "Colima restarts to apply the change. Running containers stop. The disk can only grow.",
                  width: 600) {
            InfoBox {
                stepperRow("CPUs", "of \(String(maxCPUs))", value: $cpus, range: 1...maxCPUs)
                Divider()
                stepperRow("Memory", "GiB of \(String(maxMemoryGiB))", value: $memoryGiB, range: 1...maxMemoryGiB)
                Divider()
                stepperRow("Disk", "GiB", value: $diskGiB, range: minDiskGiB...2000, step: 10)
            }
        } footer: {
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button(creating ? "Create" : "Apply") {
                host.configureColima(cpus: cpus, memoryGiB: memoryGiB, diskGiB: diskGiB)
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
        }
        .onAppear {
            guard let c = host.colima else { return }
            cpus = c.cpus ?? cpus
            memoryGiB = c.memoryGiB ?? memoryGiB
            diskGiB = max(c.diskGiB ?? diskGiB, minDiskGiB)
        }
    }

    private func stepperRow(_ label: String, _ unit: String, value: Binding<Int>, range: ClosedRange<Int>, step: Int = 1) -> some View {
        HStack(spacing: 12) {
            Text(label).font(.callout).frame(width: 80, alignment: .leading)
            Text(verbatim: String(value.wrappedValue)).font(.body.monospacedDigit().weight(.medium))
            Text(unit).font(.callout).foregroundColor(.secondary)
            Spacer(minLength: 12)
            Stepper(value: value, in: range, step: step) { EmptyView() }
                .labelsHidden()
                .controlSize(.regular)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 48)
    }
}
