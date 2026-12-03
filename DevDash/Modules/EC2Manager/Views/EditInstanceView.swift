//
//  EditInstanceView.swift
//  DevDash
//
//  Edit an EC2 instance: name and ID up top, SSH and the last fetch folded.
//

import SwiftUI

struct EditInstanceView: View {
    @Environment(\.dismiss) var dismiss
    @ObservedObject var manager: InstanceGroupManager
    let group: InstanceGroup
    let instance: EC2Instance

    @State private var name: String
    @State private var instanceId: String
    @State private var sshConfig: SSHConfig?

    init(manager: InstanceGroupManager, group: InstanceGroup, instance: EC2Instance) {
        self.manager = manager
        self.group = group
        self.instance = instance
        _name = State(initialValue: instance.name)
        _instanceId = State(initialValue: instance.instanceId)
        _sshConfig = State(initialValue: instance.sshConfig)
    }

    var body: some View {
        SheetForm("Edit \(instance.name)", subtitle: "An instance in \(group.name) (\(group.region)).", width: 640, scrolls: true) {
            InstanceFields(name: $name, instanceId: $instanceId)
            FoldBox("SSH", summary: SSHConfigForm.summary(sshConfig, inherited: group.sshConfig), icon: "terminal",
                    startOpen: sshConfig != nil) {
                Divider()
                SSHConfigForm(config: $sshConfig, showInheritedHint: true, inheritedConfig: group.sshConfig)
                    .padding(14)
            }
            if instance.lastKnownIP != nil || instance.lastFetched != nil {
                FoldBox("Last fetch", summary: instance.lastKnownIP, icon: "clock") {
                    if let ip = instance.lastKnownIP { Divider(); infoLine("Public IP", ip, mono: true) }
                    if let date = instance.lastFetched {
                        Divider()
                        infoRow("Fetched") { Text(date, style: .relative).font(.callout) }
                    }
                }
            }
        } footer: {
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Save") { saveInstance() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!InstanceFields.isValid(name: name, instanceId: instanceId))
        }
        .frame(minHeight: 300, idealHeight: 420)
    }

    private func saveInstance() {
        let updatedInstance = EC2Instance(
            id: instance.id,
            name: name,
            instanceId: instanceId,
            lastKnownIP: instance.lastKnownIP,
            lastFetched: instance.lastFetched,
            fetchError: instance.fetchError,
            sshConfig: sshConfig
        )
        manager.updateInstanceData(groupId: group.id, instanceId: instance.id, newInstance: updatedInstance)
        dismiss()
    }
}
