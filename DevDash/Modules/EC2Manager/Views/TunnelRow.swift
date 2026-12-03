//
//  TunnelRow.swift
//  DevDash
//
//  One SSH tunnel as a list row, and its side panel with actions, details and logs.
//

import SwiftUI

/// Shared facts about a tunnel, read from the manager.
private struct TunnelFacts {
    let bastion: EC2Instance?
    let runtime: TunnelRuntime?
    let fetchingIP: Bool

    @MainActor
    init(_ tunnel: SSHTunnel, _ group: InstanceGroup, _ manager: InstanceGroupManager) {
        bastion = group.instances.first(where: { $0.id == tunnel.bastionInstanceId })
        runtime = manager.getTunnelRuntime(tunnelId: tunnel.id)
        fetchingIP = bastion.map { manager.isFetching[$0.id] == true } ?? false
    }

    @MainActor var connected: Bool { runtime?.isConnected ?? false }
    var hasIP: Bool { bastion?.lastKnownIP != nil }

    @MainActor var status: (String, Color) {
        if connected { return ("Connected", .green) }
        if runtime?.connectionError != nil { return ("Failed", .red) }
        return ("Stopped", .secondary)
    }

    @MainActor var dot: Color {
        if connected { return AppTheme.statusRunning }
        if runtime?.connectionError != nil { return AppTheme.statusStopped }
        return Color.secondary.opacity(0.4)
    }
}

struct TunnelRow: View {
    let tunnel: SSHTunnel
    let group: InstanceGroup
    @ObservedObject var manager: InstanceGroupManager
    var selected = false
    let open: () -> Void

    var body: some View {
        let f = TunnelFacts(tunnel, group, manager)
        HStack(spacing: 12) {
            Circle().fill(f.dot).frame(width: 9, height: 9).frame(width: 14)
            VStack(alignment: .leading, spacing: 2) {
                Text(tunnel.name).font(.callout.weight(.medium)).lineLimit(1)
                HStack(spacing: 6) {
                    Text(verbatim: "localhost:\(tunnel.localPort)")
                    Image(systemName: "arrow.right").font(.caption2)
                    Text(verbatim: "\(tunnel.remoteHost):\(tunnel.remotePort)").lineLimit(1).truncationMode(.middle)
                    if let b = f.bastion { Text("via \(b.name)") }
                }
                .font(.system(.caption, design: .monospaced)).foregroundColor(.secondary)
            }
            Spacer(minLength: 12)
            if f.bastion == nil {
                ChipRow(chips: [("Bastion missing", .orange)])
            } else if f.connected {
                Button { copyToPasteboard("localhost:\(tunnel.localPort)") } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.plain).foregroundColor(.secondary).pointerStyle(.link).tip("Copy localhost:\(tunnel.localPort)")
                Button { manager.stopTunnel(tunnelId: tunnel.id) } label: { Label("Stop", systemImage: "stop.fill") }
                    .tint(.red)
            } else if f.fetchingIP {
                ProgressView().controlSize(.small)
            } else if f.hasIP {
                Button { manager.startTunnel(tunnel: tunnel, group: group) } label: { Label("Start", systemImage: "play.fill") }
            } else if let b = f.bastion {
                Button { manager.fetchInstanceIP(group: group, instance: b) } label: { Label("Fetch IP", systemImage: "arrow.down.circle") }
            }
            Image(systemName: "chevron.right").font(.caption).foregroundColor(.secondary)
        }
        .controlSize(.regular)   // inline row buttons stay small
        .padding(.horizontal, 14).padding(.vertical, 6)
        .frame(minHeight: 48)
        .background(selected ? Color.accentColor.opacity(0.1) : .clear)
        .contentShape(Rectangle())
        .pointerStyle(.link)
        .onTapGesture(perform: open)
    }
}

// MARK: - Side panel

struct TunnelPanel: View {
    let tunnel: SSHTunnel
    let group: InstanceGroup
    @ObservedObject var manager: InstanceGroupManager
    let close: () -> Void
    let edit: () -> Void
    let delete: () -> Void

    var body: some View {
        let f = TunnelFacts(tunnel, group, manager)
        SidePanel(icon: "point.3.connected.trianglepath.dotted", color: .orange, title: tunnel.name,
                  subtitle: "localhost:\(tunnel.localPort) to \(tunnel.remoteHost):\(tunnel.remotePort)", close: close) {
            ChipRow(chips: [
                f.status,
                (":\(tunnel.localPort)", .secondary),
                f.bastion == nil ? ("Bastion missing", .orange) : nil,
            ].compactMap { $0 })
            ActionTiles {
                if f.connected {
                    ActionTile("Stop", "stop.fill", tint: .red) { manager.stopTunnel(tunnelId: tunnel.id) }
                    ActionTile("Copy", "doc.on.doc") { copyToPasteboard("localhost:\(tunnel.localPort)") }
                } else {
                    ActionTile("Start", "play.fill", tint: .accentColor, disabled: !f.hasIP || f.fetchingIP) {
                        manager.startTunnel(tunnel: tunnel, group: group)
                    }
                }
                if let b = f.bastion {
                    ActionTile("Fetch IP", "arrow.down.circle", disabled: f.fetchingIP) {
                        manager.fetchInstanceIP(group: group, instance: b)
                    }
                }
                ActionTile("Edit", "pencil", action: edit)
                ActionTile("Delete", "trash", tint: .red, action: delete)
            }
            if f.fetchingIP { TaskStatusView(state: .running("Fetching the bastion IP")) }
            if f.bastion == nil {
                Notice("The bastion instance is no longer in this group. Pick another one in Edit.")
            } else if !f.hasIP && !f.connected {
                Notice("The bastion has no IP yet. Fetch it first, then Start.", color: .secondary, icon: "info.circle")
            }
            InfoBox {
                infoLine("Local", "localhost:\(tunnel.localPort)", mono: true)
                Divider()
                infoLine("Remote", "\(tunnel.remoteHost):\(tunnel.remotePort)", mono: true)
                Divider()
                infoLine("Bastion", f.bastion?.name ?? "Missing", color: f.bastion == nil ? .orange : .primary)
                if let ip = f.bastion?.lastKnownIP { Divider(); infoLine("Bastion IP", ip, mono: true) }
            }
            if let runtime = f.runtime { TunnelLog(runtime: runtime) }
        }
    }
}

/// Error and log lines of a running or failed tunnel.
private struct TunnelLog: View {
    @ObservedObject var runtime: TunnelRuntime

    var body: some View {
        if let error = runtime.connectionError { TaskStatusView(state: .failed(error)) }
        OutputLog(text: runtime.logs)
    }
}
