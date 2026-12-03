//
//  EditAWSVaultProfileView.swift
//  DevDash
//
//  Created by Dinesh Gamage on 2026-02-21.
//

import SwiftUI

struct EditAWSVaultProfileView: View {
    let manager: AWSVaultManager
    let profile: AWSVaultProfile

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var alertQueue = AlertQueue()

    @State private var name: String
    @State private var region: String
    @State private var description: String
    @State private var updateCredentials = false
    @State private var accessKeyId = ""
    @State private var secretAccessKey = ""

    init(manager: AWSVaultManager, profile: AWSVaultProfile) {
        self.manager = manager
        self.profile = profile
        // Load values up front so the optional fold opens when they are filled
        _name = State(initialValue: profile.name)
        _region = State(initialValue: profile.region ?? "")
        _description = State(initialValue: profile.description ?? "")
    }

    var body: some View {
        SheetForm("Edit AWS Vault Profile",
                  subtitle: "Change the name, region or notes. Replace the keys only when they have changed.",
                  width: 640) {
            FormField(label: "Profile name") {
                TextField("e.g. lucy-production", text: $name)
                    .textFieldStyle(.app)
            }
            AWSVaultOptionalFields(region: $region, description: $description)
            FoldBox("Replace keys", summary: "Keys stay as they are", icon: "key.horizontal") {
                Divider()
                CheckRow(on: updateCredentials, toggle: { updateCredentials.toggle() }) {
                    Text("Replace the keys stored in aws-vault")
                }
                if updateCredentials {
                    Divider()
                    VStack(alignment: .leading, spacing: 16) {
                        FormField(label: "Access key ID") {
                            TextField("AKIA...", text: $accessKeyId)
                                .textFieldStyle(.app)
                        }
                        FormField(label: "Secret access key") {
                            SecureField("Secret access key", text: $secretAccessKey)
                                .textFieldStyle(.app)
                        }
                    }
                    .padding(14)
                }
            }
        } footer: {
            Spacer()
            Button("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("Save Changes") { saveProfile() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!isValid)
        }
        .alertQueue(alertQueue)
    }

    private var isValid: Bool {
        if updateCredentials {
            return !name.isEmpty && !accessKeyId.isEmpty && !secretAccessKey.isEmpty
        }
        return !name.isEmpty
    }

    private func saveProfile() {
        Task {
            var updatedProfile = profile
            updatedProfile.name = name
            updatedProfile.region = region.isEmpty ? nil : region
            updatedProfile.description = description.isEmpty ? nil : description

            if updateCredentials {
                await manager.updateProfile(updatedProfile, accessKeyId: accessKeyId, secretAccessKey: secretAccessKey)
            } else {
                await manager.updateProfile(updatedProfile, accessKeyId: nil, secretAccessKey: nil)
            }

            dismiss()
        }
    }
}
