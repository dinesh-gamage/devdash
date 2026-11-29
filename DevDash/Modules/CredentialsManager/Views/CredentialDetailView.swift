//
//  CredentialDetailView.swift
//  DevDash
//
//  Created by Dinesh Gamage on 2026-02-21.
//

import SwiftUI

struct CredentialDetailView: View {
    let credential: Credential
    @ObservedObject private var state = CredentialsManagerState.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ModuleDetailHeader(
                    title: credential.title,
                    metadata: [
                        MetadataRow(icon: "square.stack.3d.up", label: "Project", value: credential.project ?? "None"),
                        MetadataRow(icon: "folder.fill", label: "Category", value: credential.category),
                        MetadataRow(icon: "clock", label: "Modified", value: credential.lastModified.formatted(date: .abbreviated, time: .shortened))
                    ],
                    actionButtons: {
                        VariantButton("Edit", icon: "pencil", variant: .primary) {
                            state.credentialToEdit = credential
                        }
                    }
                )
                Divider()
                VStack(alignment: .leading, spacing: 16) {
                    if let v = credential.username { row("Username", "person.fill", v, secret: false) }
                    if let v = credential.url { row("URL / Server", "link", v, secret: false) }
                    ForEach(credential.fields) { f in
                        row(f.key, f.isSecret ? "lock.fill" : "text.alignleft", f.value, secret: f.isSecret)
                    }
                    if let notes = credential.notes, !notes.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("Notes", systemImage: "note.text").font(AppTheme.h3).foregroundColor(.secondary)
                            Text(notes)
                                .textSelection(.enabled)
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color(NSColor.controlBackgroundColor))
                                .cornerRadius(8)
                        }
                    }
                }
                .padding(.horizontal)
            }
        }
    }

    private func row(_ label: String, _ icon: String, _ value: String, secret: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(label, systemImage: icon).font(AppTheme.h3).foregroundColor(.secondary)
            CopyableField(value, isSecret: secret, monospaced: secret)
                .padding(8)
                .background(Color(NSColor.controlBackgroundColor))
                .cornerRadius(8)
        }
    }
}
