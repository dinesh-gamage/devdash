//
//  AddTunnelView.swift
//  DevDash
//
//  New SSH tunnel sheet.
//

import SwiftUI

struct AddTunnelView: View {
    @Environment(\.dismiss) var dismiss
    @ObservedObject var manager: InstanceGroupManager
    let group: InstanceGroup

    @State private var tunnel: SSHTunnel
    @State private var isValid = false

    init(manager: InstanceGroupManager, group: InstanceGroup) {
        self.manager = manager
        self.group = group

        // Initialize with first instance if available, otherwise use placeholder
        let firstInstanceId = group.instances.first?.id ?? UUID()
        _tunnel = State(initialValue: SSHTunnel(
            name: "",
            localPort: 10000,
            remoteHost: "",
            remotePort: 27017,
            bastionInstanceId: firstInstanceId
        ))
    }

    var body: some View {
        SheetForm("New Tunnel", subtitle: "Forwards a port on this Mac to a host that only \(group.name) can reach.", width: 680) {
            TunnelForm(tunnel: $tunnel, isValid: $isValid, instances: group.instances)
        } footer: {
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Add") { addTunnel() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!isValid)
        }
    }

    private func addTunnel() {
        manager.addTunnel(groupId: group.id, tunnel: tunnel)
        dismiss()
    }
}
