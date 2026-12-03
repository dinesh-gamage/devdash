//
//  EditInstanceGroupView.swift
//  DevDash
//
//  Edit an instance group: same form as New.
//

import SwiftUI

struct EditInstanceGroupView: View {
    @Environment(\.dismiss) var dismiss
    @ObservedObject var manager: InstanceGroupManager
    let group: InstanceGroup

    @State private var name: String
    @State private var region: String
    @State private var awsProfile: String
    @State private var sshConfig: SSHConfig?

    init(manager: InstanceGroupManager, group: InstanceGroup) {
        self.manager = manager
        self.group = group
        _name = State(initialValue: group.name)
        _region = State(initialValue: group.region)
        _awsProfile = State(initialValue: group.awsProfile)
        _sshConfig = State(initialValue: group.sshConfig)
    }

    var body: some View {
        SheetForm("Edit \(group.name)",
                  subtitle: "\(group.instances.count) instance\(group.instances.count == 1 ? "" : "s") and \(group.tunnels.count) tunnel\(group.tunnels.count == 1 ? "" : "s") stay as they are.",
                  width: 640, scrolls: true) {
            InstanceGroupForm(name: $name, region: $region, awsProfile: $awsProfile, sshConfig: $sshConfig)
        } footer: {
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Save") { saveGroup() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!InstanceGroupForm.isValid(name: name, region: region, awsProfile: awsProfile))
        }
        .frame(minHeight: 380, idealHeight: 520)
    }

    private func saveGroup() {
        // Start from the live group so IPs fetched while the sheet was open are kept
        var updatedGroup = manager.groups.first(where: { $0.id == group.id }) ?? group
        updatedGroup.name = name
        updatedGroup.region = region
        updatedGroup.awsProfile = awsProfile
        updatedGroup.sshConfig = sshConfig
        manager.updateGroup(groupId: group.id, newGroup: updatedGroup)
        dismiss()
    }
}
