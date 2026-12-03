//
//  AddInstanceView.swift
//  DevDash
//
//  Add an EC2 instance to a group, and the fields it shares with Edit.
//

import SwiftUI

/// Name and instance ID.
struct InstanceFields: View {
    @Binding var name: String
    @Binding var instanceId: String

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            FormField(label: "Name") {
                TextField("web-1", text: $name).textFieldStyle(.app)
            }
            FormField(label: "Instance ID") {
                TextField("i-0123456789abcdef0", text: $instanceId)
                    .textFieldStyle(.app)
                    .font(.system(.body, design: .monospaced))
            }
        }
    }

    static func isValid(name: String, instanceId: String) -> Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty && !instanceId.trimmingCharacters(in: .whitespaces).isEmpty
    }
}

struct AddInstanceView: View {
    @Environment(\.dismiss) var dismiss
    @ObservedObject var manager: InstanceGroupManager
    let group: InstanceGroup

    @State private var name = ""
    @State private var instanceId = ""

    var body: some View {
        SheetForm("Add Instance", subtitle: "Adds it to \(group.name) (\(group.region)). Fetch its IP after adding.", width: 620) {
            InstanceFields(name: $name, instanceId: $instanceId)
        } footer: {
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Add") { addInstance() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!InstanceFields.isValid(name: name, instanceId: instanceId))
        }
    }

    private func addInstance() {
        let instance = EC2Instance(
            name: name.trimmingCharacters(in: .whitespaces),
            instanceId: instanceId.trimmingCharacters(in: .whitespaces)
        )
        manager.addInstance(groupId: group.id, instance: instance)
        dismiss()
    }
}
