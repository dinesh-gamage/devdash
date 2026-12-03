//
//  EditTunnelView.swift
//  DevDash
//
//  Edit an SSH tunnel.
//

import SwiftUI

struct EditTunnelView: View {
    @Environment(\.dismiss) var dismiss
    @ObservedObject var manager: InstanceGroupManager
    let group: InstanceGroup
    let tunnel: SSHTunnel

    @State private var editedTunnel: SSHTunnel
    @State private var isValid = true

    init(manager: InstanceGroupManager, group: InstanceGroup, tunnel: SSHTunnel) {
        self.manager = manager
        self.group = group
        self.tunnel = tunnel
        _editedTunnel = State(initialValue: tunnel)
    }

    var body: some View {
        SheetForm("Edit \(tunnel.name)", subtitle: "Saving stops the tunnel if it is running. Start it again after.", width: 680) {
            TunnelForm(tunnel: $editedTunnel, isValid: $isValid, instances: group.instances)
        } footer: {
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Save") { saveTunnel() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!isValid)
        }
    }

    private func saveTunnel() {
        manager.updateTunnel(groupId: group.id, tunnelId: tunnel.id, newTunnel: editedTunnel)
        dismiss()
    }
}
