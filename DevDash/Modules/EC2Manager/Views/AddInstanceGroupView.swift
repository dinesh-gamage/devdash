//
//  AddInstanceGroupView.swift
//  DevDash
//
//  New instance group sheet, and the form it shares with Edit.
//

import SwiftUI

/// Name, region and profile up top. SSH folded below.
struct InstanceGroupForm: View {
    @Binding var name: String
    @Binding var region: String
    @Binding var awsProfile: String
    @Binding var sshConfig: SSHConfig?
    @ObservedObject private var awsVaultState = AWSVaultManagerState.shared

    var body: some View {
        let profiles = awsVaultState.manager.getProfileNames()
        FormField(label: "Name") {
            TextField("Production", text: $name).textFieldStyle(.app)
        }
        HStack(alignment: .top, spacing: 16) {
            FormField(label: "AWS region") {
                TextField("ap-southeast-1", text: $region)
                    .textFieldStyle(.app)
                    .font(.system(.body, design: .monospaced))
            }
            FormField(label: "AWS profile", hint: profiles.isEmpty ? "No profiles yet. Add them in AWS Vault Manager." : nil) {
                HStack {
                    Picker(selection: $awsProfile) {
                        Text("Select a profile").tag("")
                        ForEach(profiles, id: \.self) { Text($0).tag($0) }
                        if !awsProfile.isEmpty && !profiles.contains(awsProfile) { Text(awsProfile).tag(awsProfile) }
                    } label: { EmptyView() }
                    .labelsHidden().fixedSize()
                    Spacer(minLength: 0)
                }
            }
        }
        FoldBox("SSH", summary: SSHConfigForm.summary(sshConfig), icon: "terminal", startOpen: sshConfig != nil) {
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                Text("Instances in this group use these settings unless they set their own.")
                    .font(.callout).foregroundColor(.secondary)
                SSHConfigForm(config: $sshConfig)
            }
            .padding(14)
        }
    }

    static func isValid(name: String, region: String, awsProfile: String) -> Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty && !region.trimmingCharacters(in: .whitespaces).isEmpty && !awsProfile.isEmpty
    }
}

struct AddInstanceGroupView: View {
    @Environment(\.dismiss) var dismiss
    @ObservedObject var manager: InstanceGroupManager

    @State private var name = ""
    @State private var region = ""
    @State private var awsProfile = ""
    @State private var sshConfig: SSHConfig?

    var body: some View {
        SheetForm("New Instance Group", subtitle: "EC2 instances in one AWS account and region. Add the instances after you create it.",
                  width: 640, scrolls: true) {
            InstanceGroupForm(name: $name, region: $region, awsProfile: $awsProfile, sshConfig: $sshConfig)
        } footer: {
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Create") { addGroup() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!InstanceGroupForm.isValid(name: name, region: region, awsProfile: awsProfile))
        }
        .frame(minHeight: 380, idealHeight: 460)
    }

    private func addGroup() {
        let group = InstanceGroup(
            name: name.trimmingCharacters(in: .whitespaces),
            region: region.trimmingCharacters(in: .whitespaces),
            awsProfile: awsProfile,
            instances: [],
            sshConfig: sshConfig
        )
        manager.addGroup(group)
        dismiss()
    }
}
