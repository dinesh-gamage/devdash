//
//  AddAWSVaultProfileView.swift
//  DevDash
//
//  Created by Dinesh Gamage on 2026-02-21.
//

import SwiftUI

struct AddAWSVaultProfileView: View {
    let manager: AWSVaultManager

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var alertQueue = AlertQueue()

    @State private var name = ""
    @State private var region = ""
    @State private var description = ""
    @State private var accessKeyId = ""
    @State private var secretAccessKey = ""

    var body: some View {
        SheetForm("Add AWS Vault Profile",
                  subtitle: "The keys are stored in aws-vault, not in DevDash.",
                  width: 640) {
            FormField(label: "Profile name") {
                TextField("e.g. lucy-production", text: $name)
                    .textFieldStyle(.app)
            }
            FormField(label: "Access key ID") {
                TextField("AKIA...", text: $accessKeyId)
                    .textFieldStyle(.app)
            }
            FormField(label: "Secret access key") {
                SecureField("Secret access key", text: $secretAccessKey)
                    .textFieldStyle(.app)
            }
            AWSVaultOptionalFields(region: $region, description: $description)
        } footer: {
            Spacer()
            Button("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("Add Profile") { saveProfile() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!isValid)
        }
        .alertQueue(alertQueue)
    }

    private var isValid: Bool {
        !name.isEmpty && !accessKeyId.isEmpty && !secretAccessKey.isEmpty
    }

    private func saveProfile() {
        Task {
            let profile = AWSVaultProfile(
                name: name,
                region: region.isEmpty ? nil : region,
                description: description.isEmpty ? nil : description
            )

            await manager.addProfile(profile, accessKeyId: accessKeyId, secretAccessKey: secretAccessKey)
            dismiss()
        }
    }
}

/// Region and notes, folded. Opens on its own when either already has a value.
struct AWSVaultOptionalFields: View {
    @Binding var region: String
    @Binding var description: String

    private var filled: Int { [region, description].filter { !$0.isEmpty }.count }

    var body: some View {
        FoldBox("Optional", count: filled > 0 ? filled : nil, summary: "Region, notes", icon: "slider.horizontal.3",
                startOpen: filled > 0) {
            Divider()
            VStack(alignment: .leading, spacing: 16) {
                FormField(label: "Default region") {
                    TextField("e.g. ap-southeast-1", text: $region)
                        .textFieldStyle(.app)
                }
                FormField(label: "Notes") {
                    TextField("Anything worth remembering about this profile", text: $description)
                        .textFieldStyle(.app)
                }
            }
            .padding(14)
        }
    }
}
