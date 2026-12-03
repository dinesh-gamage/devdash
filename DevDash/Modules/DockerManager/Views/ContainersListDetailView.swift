//
//  ContainersListDetailView.swift
//  DevDash
//
//  Created by Dinesh Gamage on 2026-02-25.
//
//  Containers of one engine: summary and tiles on top, then a full-width list.
//  A row opens its details and actions in a side panel. Output opens the container page.
//

import SwiftUI

struct ContainersListDetailView: View {
    @ObservedObject var state = DockerManagerState.shared
    let engine: ContainerEngine

    @State private var panel: UUID?
    @State private var outputID: UUID?
    @State private var search = ""

    private var containers: [ContainerInfo] { state.manager.containers(for: engine) }
    private var discovered: [ContainerConfig] { state.manager.discovered[engine] ?? [] }
    private var isScanning: Bool { state.manager.scanning.contains(engine) }
    private var engineRunning: Bool { state.isRunning(engine) }

    private var filtered: [ContainerInfo] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return containers }
        return containers.filter {
            $0.name.lowercased().contains(q) || $0.image.lowercased().contains(q)
                || $0.ports.contains { $0.hostPort.contains(q) }
        }
    }

    var body: some View {
        Group {
            if let id = outputID, let runtime = state.manager.getRuntime(id: id) {
                ContainerDetailView(container: runtime, back: { outputID = nil })
                    .id(ObjectIdentifier(runtime))
            } else {
                HStack(spacing: 0) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 24) {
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
                            if !engineRunning {
                                EngineStoppedView(host: state.engineRuntime(engine))
                            }
                            if !discovered.isEmpty {
                                discoveredSection
                            }
                            containersSection
                        }
                        .padding(.horizontal, 24).padding(.vertical, 20)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if let panel {
                        Divider()
                        sidePanel(panel)
                            .frame(width: 460)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                .animation(.easeInOut(duration: 0.15), value: panel)
            }
        }
        .task {
            await refresh()
        }
        .onChange(of: engineRunning) { _, running in
            if running { Task { await refresh() } }
        }
    }

    private func refresh() async {
        await state.manager.refreshContainersList()
        await state.manager.scan(engine)
    }

    // MARK: Summary and tiles

    private var summary: some View {
        let running = containers.filter { $0.status == .running }.count
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "shippingbox.fill").foregroundColor(.accentColor)
                Text("Containers").font(.title2.weight(.semibold)).lineLimit(1)
            }
            ChipRow(chips: [
                (engine.hostName, .secondary),
                ("\(String(containers.count)) in DevDash", .secondary),
                running > 0 ? ("\(String(running)) running", .green) : nil,
                !discovered.isEmpty ? ("\(String(discovered.count)) found outside", .orange) : nil,
                engineRunning ? nil : ("\(engine.hostName) stopped", .red),
            ].compactMap { $0 })
            Text("Containers DevDash starts and stops on \(engine.hostName).")
                .font(.callout).foregroundColor(.secondary).lineLimit(1)
        }
    }

    @ViewBuilder
    private var tiles: some View {
        tile("Add", "plus", tint: .accentColor) { state.showingAddContainer = true }
        tile(isScanning ? "Scanning" : "Scan", "magnifyingglass", disabled: isScanning || !engineRunning) {
            Task { await state.manager.scan(engine) }
        }
        tile("Refresh", "arrow.clockwise", disabled: !engineRunning) { Task { await refresh() } }
        tile("Engine", engine == .docker ? "server.rack" : "apple.logo") { state.selectedSection = .host(engine) }
    }

    private func tile(_ title: String, _ icon: String, tint: Color? = nil, disabled: Bool = false, _ action: @escaping () -> Void) -> some View {
        ActionTile(title, icon, tint: tint, disabled: disabled, action: action).frame(width: 88)
    }

    // MARK: Found outside DevDash

    private var discoveredSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("Found outside DevDash").font(.callout.weight(.semibold))
                Text(String(discovered.count)).font(.callout).foregroundColor(.secondary)
                Spacer(minLength: 12)
                if discovered.count > 1 {
                    Button { state.manager.adopt(discovered) } label: { Label("Add All", systemImage: "plus") }
                        .controlSize(.regular)
                }
            }
            InfoBox {
                ForEach(Array(discovered.enumerated()), id: \.element.id) { i, config in
                    if i > 0 { Divider().padding(.leading, 40) }
                    HStack(spacing: 12) {
                        Image(systemName: "shippingbox").foregroundColor(.orange).frame(width: 14)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(config.name).font(.callout.weight(.medium)).lineLimit(1)
                            Text(config.image).font(.system(.caption, design: .monospaced)).foregroundColor(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 12)
                        if !config.ports.isEmpty {
                            Text(verbatim: config.ports.map(\.dockerFormat).joined(separator: ", "))
                                .font(.system(.caption, design: .monospaced)).foregroundColor(.secondary).lineLimit(1)
                        }
                        Button { state.manager.adopt([config]) } label: { Label("Add", systemImage: "plus") }
                    }
                    .controlSize(.regular)
                    .padding(.horizontal, 14).padding(.vertical, 6)
                    .frame(minHeight: 48)
                }
            }
            Text("Adding copies the image, ports, mounts, variables and limits. The container is not recreated.")
                .font(.caption).foregroundColor(.secondary)
        }
    }

    // MARK: Containers

    private var containersSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    Text("In DevDash").font(.callout.weight(.semibold))
                    Text(String(containers.count)).font(.callout).foregroundColor(.secondary)
                }
                Spacer(minLength: 12)
                if containers.count > 1 {
                    SearchBox(text: $search, prompt: "Search by name, image or port", shortcut: true,
                              onMove: move, onSubmit: openFirst, onEscape: { panel = nil })
                        .frame(maxWidth: 320)
                }
            }
            InfoBox {
                if containers.isEmpty {
                    HStack(spacing: 12) {
                        Text("No containers yet. Add one, or press Scan to find ones made outside DevDash.")
                            .font(.callout).foregroundColor(.secondary)
                        Spacer(minLength: 12)
                        Button { state.showingAddContainer = true } label: { Label("Add Container", systemImage: "plus") }
                    }
                    .controlSize(.regular)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .frame(minHeight: 48)
                } else if filtered.isEmpty {
                    Text("No container matches '\(search)'.").font(.callout).foregroundColor(.secondary)
                        .padding(.horizontal, 14).frame(minHeight: 48)
                }
                ForEach(Array(filtered.enumerated()), id: \.element.id) { i, info in
                    if i > 0 { Divider().padding(.leading, 40) }
                    containerRow(info)
                }
            }
            .listKeys(move: move, enter: nil, escape: { panel = nil })
        }
    }

    private func containerRow(_ info: ContainerInfo) -> some View {
        let selected = panel == info.id
        return HStack(spacing: 12) {
            Circle().fill(containerStatusColor(info.status)).frame(width: 9, height: 9).frame(width: 14)
            VStack(alignment: .leading, spacing: 2) {
                Text(info.name).font(.callout.weight(.medium)).lineLimit(1)
                Text(info.image).font(.system(.caption, design: .monospaced)).foregroundColor(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 12)
            if !info.ports.isEmpty {
                Text(verbatim: info.ports.map { ":\($0.hostPort)" }.joined(separator: " "))
                    .font(.system(.callout, design: .monospaced)).foregroundColor(.secondary).lineLimit(1)
            }
            if info.processingAction != nil {
                ProgressView().controlSize(.small)
            }
            ChipRow(chips: [containerChips(status: info.status, action: info.processingAction, ports: [], engine: engine)[0]])
                .frame(width: 96, alignment: .trailing)
            Image(systemName: "chevron.right").font(.caption).foregroundColor(.secondary)
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
        .frame(minHeight: 48)
        .background(selected ? Color.accentColor.opacity(0.1) : .clear)
        .contentShape(Rectangle())
        .pointerStyle(.link)
        .onTapGesture { panel = selected ? nil : info.id }
    }

    private func move(_ by: Int) {
        let ids = filtered.map(\.id)
        if let next = stepIndex(panel.flatMap { ids.firstIndex(of: $0) }, by: by, count: ids.count) {
            panel = ids[next]
        }
    }

    private func openFirst() {
        if panel == nil, let first = filtered.first { panel = first.id }
    }

    // MARK: Side panel

    @ViewBuilder
    private func sidePanel(_ id: UUID) -> some View {
        if let runtime = state.manager.getRuntime(id: id) {
            ContainerPanel(container: runtime, close: { panel = nil }, openOutput: { outputID = id })
                .id(ObjectIdentifier(runtime))
        } else {
            Color.clear.onAppear { panel = nil }
        }
    }
}

/// Details and actions of one container, shown beside the list.
struct ContainerPanel: View {
    @ObservedObject var container: ContainerRuntime
    let close: () -> Void
    let openOutput: () -> Void

    private var state: DockerManagerState { .shared }
    private var busy: Bool { container.processingAction != nil }
    private var engine: ContainerEngine { container.config.resolvedEngine }

    var body: some View {
        SidePanel(icon: "shippingbox.fill", color: container.isRunning ? .green : .secondary,
                  title: container.config.name, subtitle: container.config.image, close: close) {
            ChipRow(chips: containerChips(status: container.status, action: container.processingAction,
                                          ports: container.config.ports, engine: engine))
            ActionTiles {
                if container.isRunning {
                    ActionTile("Stop", "stop.fill", tint: .red, disabled: busy) { container.stop() }
                    ActionTile("Restart", "arrow.clockwise", disabled: busy) { container.restart() }
                } else {
                    ActionTile("Start", "play.fill", tint: .accentColor, disabled: busy) { container.start() }
                }
                ActionTile("Output", "doc.text", action: openOutput)
                if container.isRunning, let id = container.dockerId {
                    ActionTile("Logs", "terminal") { ContainerTerminal.logs(engine: engine, dockerId: id) }
                    ActionTile("Shell", "apple.terminal") { ContainerTerminal.exec(engine: engine, dockerId: id) }
                }
                ActionTile("Check", "checkmark.circle", disabled: busy) { Task { await container.checkStatus() } }
                ActionTile("Edit", "pencil", disabled: busy) {
                    state.containerToEdit = container
                    state.showingEditContainer = true
                }
                ActionTile("Remove", "minus.circle", disabled: busy) {
                    state.containerToDelete = container
                    state.showingRemoveContainerConfirmation = true
                }
                ActionTile("Delete", "trash", tint: .red, disabled: busy) {
                    state.containerToDelete = container
                    state.showingDeleteContainerConfirmation = true
                }
            }
            if let action = container.processingAction {
                TaskStatusView(state: .running(actionText(action)))
            }
            if container.status == .unknown && !busy {
                Notice("Not created in \(engine.hostName) yet. Start creates it from these settings.", color: .secondary, icon: "info.circle")
            }
            InfoBox {
                infoLine("Status", statusText, color: container.isRunning ? .green : .secondary)
                if let id = container.dockerId { Divider(); containerCopyLine("Container ID", id) }
                Divider(); containerCopyLine("Image", container.config.image)
                if !container.config.ports.isEmpty {
                    Divider(); infoLine("Ports", container.config.ports.map(\.dockerFormat).joined(separator: ", "), mono: true)
                }
            }
            ContainerDetailsBox(config: container.config, dockerId: nil, basics: false)
            Text("Remove keeps the container in \(engine.hostName). Delete also deletes it there.")
                .font(.caption).foregroundColor(.secondary)
        }
        .task { await container.checkStatus() }
    }

    private var statusText: String {
        switch container.status {
        case .running: return "Running"
        case .stopped: return "Stopped"
        case .created: return "Created, not started"
        case .paused: return "Paused"
        case .unknown: return "Not created"
        }
    }

    private func actionText(_ action: ContainerAction) -> String {
        switch action {
        case .starting: return "Starting the container"
        case .stopping: return "Stopping the container"
        case .restarting: return "Restarting the container"
        case .deleting: return "Deleting the container"
        case .creating: return "Creating the container"
        }
    }
}
