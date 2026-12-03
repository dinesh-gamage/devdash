//
//  ContainerDetailView.swift
//  DevDash
//
//  Created by Dinesh Gamage on 2026-02-25.
//
//  One container: summary with chips on the left, labelled action tiles on the right,
//  details folded, then the live output. Opened from the containers list.
//

import SwiftUI

struct ContainerDetailView: View {
    @ObservedObject var container: ContainerRuntime
    var back: (() -> Void)?

    private var state: DockerManagerState { .shared }
    private var busy: Bool { container.processingAction != nil }
    private var engine: ContainerEngine { container.config.resolvedEngine }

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
                if !state.isRunning(engine) {
                    Notice("\(engine.hostName) is not running. Start it before starting this container.")
                }
                ContainerDetailsBox(config: container.config, dockerId: container.dockerId)
            }
            .padding(.horizontal, 24).padding(.vertical, 20)
            Divider()
            CommandOutputView(dataSource: container)
        }
        .task {
            await container.checkStatus()
        }
    }

    // MARK: Summary

    private var summary: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                if let back {
                    Button(action: back) { Image(systemName: "chevron.left") }
                        .buttonStyle(.borderless).pointerStyle(.link).tip("Back to the containers")
                }
                Circle().fill(containerStatusColor(container.status)).frame(width: 10, height: 10)
                Text(container.config.name).font(.title2.weight(.semibold)).lineLimit(1)
            }
            ChipRow(chips: containerChips(status: container.status, action: container.processingAction,
                                          ports: container.config.ports, engine: engine))
            Text(container.config.image).font(.system(.callout, design: .monospaced)).foregroundColor(.secondary)
                .lineLimit(1).truncationMode(.middle)
        }
    }

    // MARK: Tiles

    @ViewBuilder
    private var tiles: some View {
        if container.isRunning {
            tile("Stop", "stop.fill", tint: .red, disabled: busy) { container.stop() }
            tile("Restart", "arrow.clockwise", disabled: busy) { container.restart() }
        } else {
            tile("Start", "play.fill", tint: .accentColor, disabled: busy) { container.start() }
        }
        tile("Check", "checkmark.circle", disabled: busy) { Task { await container.checkStatus() } }
        if container.isRunning, let id = container.dockerId {
            tile("Shell", "apple.terminal") { ContainerTerminal.exec(engine: engine, dockerId: id) }
        }
        tile("Edit", "pencil", disabled: busy) {
            state.containerToEdit = container
            state.showingEditContainer = true
        }
        tile("Remove", "minus.circle", disabled: busy) {
            state.containerToDelete = container
            state.showingRemoveContainerConfirmation = true
        }
        tile("Delete", "trash", tint: .red, disabled: busy) {
            state.containerToDelete = container
            state.showingDeleteContainerConfirmation = true
        }
    }

    private func tile(_ title: String, _ icon: String, tint: Color? = nil, disabled: Bool = false, _ action: @escaping () -> Void) -> some View {
        ActionTile(title, icon, tint: tint, disabled: disabled, action: action).frame(width: 88)
    }
}

// MARK: - Shared pieces

/// Folded settings of a container: what DevDash passes to `create`.
struct ContainerDetailsBox: View {
    let config: ContainerConfig
    let dockerId: String?
    /// false when the caller already shows the ID, image and ports
    var basics = true

    var body: some View {
        FoldBox(basics ? "Details" : "Settings", summary: basics ? config.image : nil) {
            if basics {
                if let dockerId { Divider(); containerCopyLine("Container ID", dockerId) }
                Divider(); containerCopyLine("Image", config.image)
            }
            if basics && !config.ports.isEmpty {
                Divider(); infoLine("Ports", config.ports.map(\.dockerFormat).joined(separator: ", "), mono: true)
            }
            ForEach(config.volumes) { v in
                Divider(); containerCopyLine(v.readOnly ? "Volume (read only)" : "Volume", v.dockerFormat)
            }
            if !config.environment.isEmpty {
                Divider(); infoLine("Variables", config.environment.keys.sorted().joined(separator: ", "))
            }
            if let c = config.command, !c.isEmpty { Divider(); containerCopyLine("Command", c) }
            if let n = config.network, !n.isEmpty { Divider(); infoLine("Network", n, mono: true) }
            if let p = config.restartPolicy { Divider(); infoLine("Restart policy", p) }
            if let cpu = config.cpuLimit { Divider(); infoLine("CPU limit", cpu) }
            if let mem = config.memoryLimit { Divider(); infoLine("Memory limit", mem) }
            if !config.additionalParams.isEmpty {
                Divider()
                infoLine("Extra flags", config.additionalParams.map { $0.value.isEmpty ? $0.flag : "\($0.flag) \($0.value)" }
                    .joined(separator: " "), mono: true)
            }
            Divider(); infoLine("Max log lines", String(config.maxLogLines ?? 1000))
        }
    }
}

func containerCopyLine(_ label: String, _ value: String) -> some View {
    infoRow(label) {
        Text(value).font(.system(.callout, design: .monospaced)).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
        Button { copyToPasteboard(value) } label: { Image(systemName: "doc.on.doc") }
            .buttonStyle(.plain).foregroundColor(.secondary).pointerStyle(.link).tip("Copy")
    }
}

func containerStatusColor(_ status: ContainerInfo.ContainerStatus) -> Color {
    switch status {
    case .running: return AppTheme.statusRunning
    case .stopped, .created, .paused: return AppTheme.statusStopped
    case .unknown: return Color.secondary.opacity(0.4)
    }
}

func containerChips(status: ContainerInfo.ContainerStatus, action: ContainerAction?,
                    ports: [PortMapping], engine: ContainerEngine) -> [(String, Color)] {
    var c: [(String, Color)] = []
    switch action {
    case .starting: c.append(("Starting", .orange))
    case .stopping: c.append(("Stopping", .orange))
    case .restarting: c.append(("Restarting", .orange))
    case .deleting: c.append(("Deleting", .orange))
    case .creating: c.append(("Creating", .orange))
    case nil:
        switch status {
        case .running: c.append(("Running", .green))
        case .stopped: c.append(("Stopped", .secondary))
        case .created: c.append(("Created", .secondary))
        case .paused: c.append(("Paused", .orange))
        case .unknown: c.append(("Not created", .secondary))
        }
    }
    for p in ports.prefix(3) { c.append((":\(p.hostPort)", .accentColor)) }
    if ports.count > 3 { c.append(("+\(String(ports.count - 3)) ports", .secondary)) }
    c.append((engine.hostName, .secondary))
    return c
}

/// Opens container commands in Terminal.
@MainActor
enum ContainerTerminal {
    static func logs(engine: ContainerEngine, dockerId: String) {
        open("\(engine.cli) logs -f \(ShellCommand.quote(dockerId))")
    }

    static func exec(engine: ContainerEngine, dockerId: String) {
        let id = ShellCommand.quote(dockerId)
        open("\(engine.cli) exec -it \(id) /bin/bash || \(engine.cli) exec -it \(id) /bin/sh")
    }

    private static func open(_ command: String) {
        do {
            try TerminalLauncher.open(command: command)
        } catch {
            DockerManagerState.shared.alertQueue.enqueue(title: "Couldn't Open Terminal", message: error.localizedDescription)
        }
    }
}
