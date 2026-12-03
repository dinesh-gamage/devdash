//
//  InstanceGroupDetailView.swift
//  DevDash
//
//  One instance group: summary with chips on the left, action tiles on the right,
//  then the instances and tunnels as roomy lists. A row opens its details in a side panel.
//

import SwiftUI

struct InstanceGroupDetailView: View {
    @ObservedObject var manager: InstanceGroupManager
    @ObservedObject var state = EC2ManagerState.shared
    let groupId: UUID

    enum Panel: Equatable { case instance(UUID), tunnel(UUID) }

    @State private var panel: Panel?
    @State private var outputInstanceID: UUID?
    @State private var confirmDeleteGroup = false
    @State private var instanceToDelete: EC2Instance?
    @State private var instanceToRestart: EC2Instance?
    @State private var tunnelToDelete: SSHTunnel?
    @State private var confirmDeleteInstance = false
    @State private var confirmRestart = false
    @State private var confirmDeleteTunnel = false

    var group: InstanceGroup? {
        manager.groups.first(where: { $0.id == groupId })
    }

    var body: some View {
        if let group {
            content(group)
                .task {
                    // Pick up tunnels left running by an earlier DevDash session
                    await manager.adoptRunningTunnels()
                }
                .sheet(isPresented: $state.showingAddInstance) {
                    if let selectedGroup = state.selectedGroupForInstance {
                        AddInstanceView(manager: manager, group: selectedGroup)
                    }
                }
                .sheet(isPresented: $state.showingEditInstance) {
                    if let selectedGroup = state.selectedGroupForInstance, let instance = state.instanceToEdit {
                        EditInstanceView(manager: manager, group: selectedGroup, instance: instance)
                    }
                }
                .sheet(isPresented: $state.showingHealthCheckResults) {
                    if let instance = state.healthCheckInstance {
                        HealthCheckResultsView(instance: instance, healthData: state.healthCheckData,
                                               diagnostics: manager.instanceDiagnostics[instance.id])
                    }
                }
                .sheet(isPresented: $state.showingAddTunnel) {
                    if let selectedGroup = state.selectedGroupForTunnel {
                        AddTunnelView(manager: manager, group: selectedGroup)
                    }
                }
                .sheet(isPresented: $state.showingEditTunnel) {
                    if let selectedGroup = state.selectedGroupForTunnel, let tunnel = state.tunnelToEdit {
                        EditTunnelView(manager: manager, group: selectedGroup, tunnel: tunnel)
                    }
                }
                .confirmAlert("Delete \(instanceToDelete?.name ?? "instance")?", isPresented: $confirmDeleteInstance,
                              message: "Removes \(instanceToDelete?.instanceId ?? "it") from this group in DevDash. The EC2 instance itself is not touched.",
                              word: "delete", action: "Delete") {
                    if let instance = instanceToDelete {
                        if panel == .instance(instance.id) { panel = nil }
                        manager.deleteInstance(groupId: group.id, instanceId: instance.id)
                    }
                    instanceToDelete = nil
                }
                .confirmAlert("Restart \(instanceToRestart?.name ?? "instance")?", isPresented: $confirmRestart,
                              message: "Stops and starts \(instanceToRestart?.instanceId ?? "the instance") on AWS. It is unavailable until it is back up.",
                              word: "restart", action: "Restart") {
                    if let instance = instanceToRestart {
                        manager.restartInstance(group: group, instance: instance)
                    }
                    instanceToRestart = nil
                }
                .confirmAlert("Delete \(tunnelToDelete?.name ?? "tunnel")?", isPresented: $confirmDeleteTunnel,
                              message: "Removes the tunnel from this group. A running tunnel is stopped first.",
                              word: "delete", action: "Delete") {
                    if let tunnel = tunnelToDelete {
                        if panel == .tunnel(tunnel.id) { panel = nil }
                        manager.deleteTunnel(groupId: group.id, tunnelId: tunnel.id)
                    }
                    tunnelToDelete = nil
                }
                .confirmAlert("Delete \(group.name)?", isPresented: $confirmDeleteGroup,
                              message: "Deletes the group and its \(group.instances.count) instance\(group.instances.count == 1 ? "" : "s") from DevDash. Nothing changes on AWS.",
                              word: "delete", action: "Delete") {
                    deleteGroup(group)
                }
        } else {
            Text("Group not found").foregroundColor(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: Layout

    @ViewBuilder
    private func content(_ group: InstanceGroup) -> some View {
        if let id = outputInstanceID, let instance = group.instances.first(where: { $0.id == id }),
           let output = manager.instanceOutputs[id] {
            CommandOutputView(dataSource: output) {
                Button { outputInstanceID = nil } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.left").font(.caption)
                        Text("\(instance.name) Output").font(.headline)
                    }
                }
                .buttonStyle(.plain).pointerStyle(.link).tip("Back to the group")
            }
        } else {
            HStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .top, spacing: 24) {
                                summary(group).fixedSize()
                                Spacer(minLength: 16)
                                HStack(spacing: 10) { tiles(group) }
                            }
                            VStack(alignment: .leading, spacing: 18) {
                                summary(group)
                                FlowLayout(spacing: 10) { tiles(group) }
                            }
                        }
                        if let problem = group.sshProblem {
                            Notice(problem + " SSH and tunnels stay off until it is fixed.", color: .red)
                        }
                        instancesSection(group)
                        tunnelsSection(group)
                    }
                    .padding(.horizontal, 24).padding(.vertical, 20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let panel {
                    Divider()
                    sidePanel(panel, group)
                        .frame(width: 460)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.15), value: panel)
        }
    }

    // MARK: Summary and tiles

    private func summary(_ group: InstanceGroup) -> some View {
        let withIP = group.instances.filter { $0.lastKnownIP != nil && $0.fetchError == nil }.count
        let errors = group.instances.filter { $0.fetchError != nil }.count
        let up = group.tunnels.filter { manager.getTunnelRuntime(tunnelId: $0.id)?.isConnected == true }.count
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "cloud.fill").foregroundColor(.orange)
                Text(group.name).font(.title2.weight(.semibold)).lineLimit(1)
            }
            ChipRow(chips: [
                (group.region, .secondary),
                (group.awsProfile, .secondary),
                ("\(group.instances.count) instance\(group.instances.count == 1 ? "" : "s")", .secondary),
                withIP > 0 ? ("\(withIP) with IP", .green) : nil,
                errors > 0 ? ("\(errors) failed", .red) : nil,
                up > 0 ? ("\(up) tunnel\(up == 1 ? "" : "s") up", .green) : nil,
            ].compactMap { $0 })
            Group {
                if let ssh = group.sshConfig {
                    Text("SSH as \(ssh.username)" + (ssh.keyPath.isEmpty ? "" : " with \(ssh.keyPath)"))
                } else {
                    Text("No SSH settings for this group")
                }
            }
            .font(.callout).foregroundColor(.secondary).lineLimit(1).truncationMode(.middle)
        }
    }

    @ViewBuilder
    private func tiles(_ group: InstanceGroup) -> some View {
        tile("Add Instance", "plus") {
            state.selectedGroupForInstance = group
            state.showingAddInstance = true
        }
        tile("Add Tunnel", "point.3.connected.trianglepath.dotted") {
            state.selectedGroupForTunnel = group
            state.showingAddTunnel = true
        }
        tile("Edit", "pencil") {
            state.groupToEdit = group
            state.showingEditGroup = true
        }
        tile("Delete", "trash", tint: .red) { confirmDeleteGroup = true }
    }

    private func tile(_ title: String, _ icon: String, tint: Color? = nil, disabled: Bool = false, _ action: @escaping () -> Void) -> some View {
        ActionTile(title, icon, tint: tint, disabled: disabled, action: action).frame(width: 88)
    }

    // MARK: Instances

    private func instancesSection(_ group: InstanceGroup) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader("Instances", count: group.instances.count)
            InfoBox {
                if group.instances.isEmpty {
                    emptyRow("No instances yet. Add one with its instance ID.", button: "Add Instance") {
                        state.selectedGroupForInstance = group
                        state.showingAddInstance = true
                    }
                }
                ForEach(Array(group.instances.enumerated()), id: \.element.id) { i, instance in
                    if i > 0 { Divider().padding(.leading, 40) }
                    instanceRow(instance, group)
                }
            }
        }
    }

    private func instanceRow(_ instance: EC2Instance, _ group: InstanceGroup) -> some View {
        let fetching = manager.isFetching[instance.id] == true
        let selected = panel == .instance(instance.id)
        return HStack(spacing: 12) {
            Circle().fill(instanceColor(instance)).frame(width: 9, height: 9).frame(width: 14)
            VStack(alignment: .leading, spacing: 2) {
                Text(instance.name).font(.callout.weight(.medium)).lineLimit(1)
                Text(instance.instanceId).font(.system(.caption, design: .monospaced)).foregroundColor(.secondary).lineLimit(1)
            }
            Spacer(minLength: 12)
            busyChip(instance)
            if fetching {
                ProgressView().controlSize(.small)
            } else if instance.fetchError != nil {
                ChipRow(chips: [("Fetch failed", .red)])
            } else if let ip = instance.lastKnownIP {
                Text(ip).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                Button { copyToPasteboard(ip) } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.plain).foregroundColor(.secondary).pointerStyle(.link).tip("Copy IP")
            } else {
                Text("No IP yet").font(.callout).foregroundColor(.secondary)
            }
            Group {
                if let date = instance.lastFetched, !fetching {
                    RelativeTimeText(date: date)
                } else {
                    Text(fetching ? "" : "Never")
                }
            }
            .font(.caption).foregroundColor(.secondary).frame(width: 70, alignment: .trailing)
            Image(systemName: "chevron.right").font(.caption).foregroundColor(.secondary)
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
        .frame(minHeight: 48)
        .background(selected ? Color.accentColor.opacity(0.1) : .clear)
        .contentShape(Rectangle())
        .pointerStyle(.link)
        .onTapGesture { panel = selected ? nil : .instance(instance.id) }
    }

    @ViewBuilder
    private func busyChip(_ instance: EC2Instance) -> some View {
        if manager.isRestarting[instance.id] == true {
            ChipRow(chips: [("Restarting", .orange)])
        } else if manager.isCheckingHealth[instance.id] == true {
            ChipRow(chips: [("Checking", .orange)])
        }
    }

    private func instanceColor(_ instance: EC2Instance) -> Color {
        if instance.fetchError != nil { return AppTheme.statusStopped }
        if instance.lastKnownIP != nil { return AppTheme.statusRunning }
        return Color.secondary.opacity(0.4)
    }

    // MARK: Tunnels

    private func tunnelsSection(_ group: InstanceGroup) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader("SSH Tunnels", count: group.tunnels.count)
            InfoBox {
                if group.tunnels.isEmpty {
                    emptyRow("No tunnels yet. A tunnel forwards a local port through an instance.", button: "Add Tunnel") {
                        state.selectedGroupForTunnel = group
                        state.showingAddTunnel = true
                    }
                }
                ForEach(Array(group.tunnels.enumerated()), id: \.element.id) { i, tunnel in
                    if i > 0 { Divider().padding(.leading, 40) }
                    TunnelRow(tunnel: tunnel, group: group, manager: manager, selected: panel == .tunnel(tunnel.id)) {
                        panel = panel == .tunnel(tunnel.id) ? nil : .tunnel(tunnel.id)
                    }
                }
            }
        }
    }

    // MARK: Side panel

    @ViewBuilder
    private func sidePanel(_ p: Panel, _ group: InstanceGroup) -> some View {
        switch p {
        case .instance(let id):
            if let instance = group.instances.first(where: { $0.id == id }) {
                instancePanel(instance, group)
            } else {
                Color.clear.onAppear { panel = nil }
            }
        case .tunnel(let id):
            if let tunnel = group.tunnels.first(where: { $0.id == id }) {
                TunnelPanel(tunnel: tunnel, group: group, manager: manager, close: { panel = nil },
                            edit: {
                                state.selectedGroupForTunnel = group
                                state.tunnelToEdit = tunnel
                                state.showingEditTunnel = true
                            },
                            delete: { tunnelToDelete = tunnel; confirmDeleteTunnel = true })
            } else {
                Color.clear.onAppear { panel = nil }
            }
        }
    }

    private func instancePanel(_ instance: EC2Instance, _ group: InstanceGroup) -> some View {
        let fetching = manager.isFetching[instance.id] == true
        let restarting = manager.isRestarting[instance.id] == true
        let checking = manager.isCheckingHealth[instance.id] == true
        let ssh = instance.sshConfig ?? group.sshConfig
        let canSSH = instance.lastKnownIP != nil && ssh != nil && ssh?.problem == nil
        return SidePanel(icon: "server.rack", color: .orange, title: instance.name, subtitle: instance.instanceId,
                         close: { panel = nil }) {
            ChipRow(chips: [
                instance.fetchError != nil ? ("Fetch failed", .red)
                    : instance.lastKnownIP != nil ? ("Has IP", .green) : ("No IP yet", .secondary),
                restarting ? ("Restarting", .orange) : nil,
                checking ? ("Checking health", .orange) : nil,
                instance.sshConfig != nil ? ("Own SSH", .secondary) : nil,
            ].compactMap { $0 })
            ActionTiles {
                ActionTile("Fetch IP", "arrow.down.circle", tint: .accentColor, disabled: fetching) {
                    manager.fetchInstanceIP(group: group, instance: instance)
                }
                ActionTile("SSH", "terminal.fill", disabled: !canSSH) {
                    manager.openSSHTerminal(instance: instance, group: group)
                }
                if checking {
                    ActionTile("Stop Check", "stop.circle", tint: .red) { manager.stopHealthCheck(instance.id) }
                } else {
                    ActionTile("Health", "stethoscope") {
                        state.healthCheckInstance = instance
                        manager.checkInstanceHealth(group: group, instance: instance) { healthData in
                            state.healthCheckData = healthData
                            state.showingHealthCheckResults = true
                        }
                    }
                }
                if manager.instanceHealthData[instance.id] != nil {
                    ActionTile("Last Health", "chart.bar.doc.horizontal") {
                        state.healthCheckInstance = instance
                        state.healthCheckData = manager.instanceHealthData[instance.id]
                        state.showingHealthCheckResults = true
                    }
                }
                if manager.instanceOutputs[instance.id] != nil {
                    ActionTile("Output", "terminal") { outputInstanceID = instance.id }
                }
                ActionTile("Edit", "pencil") {
                    state.selectedGroupForInstance = group
                    state.instanceToEdit = instance
                    state.showingEditInstance = true
                }
                ActionTile("Restart", "power", tint: .red, disabled: restarting) { instanceToRestart = instance; confirmRestart = true }
                ActionTile("Delete", "trash", tint: .red) { instanceToDelete = instance; confirmDeleteInstance = true }
            }
            if fetching { TaskStatusView(state: .running("Fetching the public IP")) }
            if restarting { TaskStatusView(state: .running("Restarting the instance")) }
            if checking { TaskStatusView(state: .running("Running the health check")) }
            if let error = instance.fetchError, !fetching { TaskStatusView(state: .failed(error)) }
            InfoBox {
                copyLine("Instance ID", instance.instanceId)
                Divider()
                if let ip = instance.lastKnownIP { copyLine("Public IP", ip) } else { infoLine("Public IP", "None yet", color: .secondary) }
                Divider()
                infoRow("Last fetched") {
                    if let date = instance.lastFetched { RelativeTimeText(date: date).font(.callout) }
                    else { Text("Never").font(.callout).foregroundColor(.secondary) }
                }
            }
            InfoBox {
                if let ssh {
                    infoLine("SSH user", ssh.username, mono: true)
                    Divider()
                    infoLine("Key", ssh.keyPath.isEmpty ? "Default" : ssh.keyPath, mono: true)
                    if !ssh.customOptions.isEmpty { Divider(); infoLine("Options", ssh.customOptions, mono: true) }
                    Divider()
                    infoLine("From", instance.sshConfig != nil ? "This instance" : "The group", color: .secondary)
                } else {
                    infoLine("SSH", "Not set. Add it in Edit.", color: .secondary)
                }
            }
            if let problem = ssh?.problem { Notice(problem, color: .red) }
        }
    }

    // MARK: Helpers

    private func sectionHeader(_ title: String, count: Int) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.callout.weight(.semibold))
            Text("\(count)").font(.callout).foregroundColor(.secondary)
        }
    }

    private func emptyRow(_ text: String, button: String, _ action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Text(text).font(.callout).foregroundColor(.secondary)
            Spacer(minLength: 12)
            Button(action: action) { Label(button, systemImage: "plus") }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .frame(minHeight: 48)
    }

    private func copyLine(_ label: String, _ value: String) -> some View {
        infoRow(label) {
            Text(value).font(.system(.callout, design: .monospaced)).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
            Button { copyToPasteboard(value) } label: { Image(systemName: "doc.on.doc") }
                .buttonStyle(.plain).foregroundColor(.secondary).pointerStyle(.link).tip("Copy")
        }
    }

    private func deleteGroup(_ group: InstanceGroup) {
        guard let index = manager.groups.firstIndex(where: { $0.id == group.id }) else { return }
        let name = group.name
        if state.selectedGroup?.id == group.id { state.selectedGroup = nil }
        manager.deleteGroup(at: IndexSet(integer: index))
        state.toastQueue.enqueue(message: "'\(name)' deleted")
    }
}
