//
//  CredentialFormView.swift
//  DevDash
//
//  Add or edit a credential. Every value is a field; secret fields are masked and can be generated.
//

import SwiftUI

struct CredentialFormView: View {
    @ObservedObject var manager: CredentialsManager
    @Environment(\.dismiss) private var dismiss
    @State private var draft: Credential
    @State private var errorMessage: String?
    private let isNew: Bool

    /// `credential` nil = new one (in `project`, if given).
    init(manager: CredentialsManager, credential: Credential? = nil, project: String? = nil) {
        self.manager = manager
        isNew = credential == nil
        _draft = State(initialValue: credential ?? Credential(
            title: "", project: project, category: CredentialCategory.other,
            fields: [CredentialField(key: "Password", value: "", isSecret: true)]))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(isNew ? "Add Credential" : "Edit Credential").font(AppTheme.h2)
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark").foregroundColor(.secondary) }
                    .buttonStyle(.plain)
            }
            .padding(20)
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    FormField(label: "Title") {
                        TextField("e.g., Production Database", text: $draft.title).textFieldStyle(.roundedBorder)
                    }
                    HStack(alignment: .top, spacing: 16) {
                        FormField(label: "Project") {
                            HStack(spacing: 4) {
                                TextField("None", text: optional($draft.project)).textFieldStyle(.roundedBorder)
                                Menu {
                                    Button("None") { draft.project = nil }
                                    ForEach(manager.projects, id: \.self) { p in Button(p) { draft.project = p } }
                                } label: { Image(systemName: "chevron.down") }
                                .menuStyle(.borderlessButton)
                                .fixedSize()
                                .disabled(manager.projects.isEmpty)
                            }
                        }
                        FormField(label: "Category") {
                            Picker("Category", selection: $draft.category) {
                                ForEach(CredentialCategory.all, id: \.self) { Text($0).tag($0) }
                            }
                            .labelsHidden()
                        }
                    }
                    FormField(label: "URL / Server") {
                        TextField("https://example.com", text: optional($draft.url)).textFieldStyle(.roundedBorder)
                    }
                    FormField(label: "Username") {
                        TextField("user@example.com", text: optional($draft.username)).textFieldStyle(.roundedBorder)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Fields").font(AppTheme.h3)
                            Spacer()
                            Button { draft.fields.append(CredentialField(key: "", value: "", isSecret: true)) } label: {
                                Label("Add Field", systemImage: "plus.circle").font(.caption)
                            }
                            .buttonStyle(.borderless)
                        }
                        ForEach($draft.fields) { $field in
                            FieldRow(field: $field) { draft.fields.removeAll { $0.id == field.id } }
                        }
                    }

                    FormField(label: "Notes") {
                        TextEditor(text: optional($draft.notes))
                            .frame(height: 70)
                            .padding(4)
                            .background(Color(NSColor.textBackgroundColor))
                            .cornerRadius(4)
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color(NSColor.separatorColor), lineWidth: 1))
                    }
                }
                .padding(20)
            }

            Divider()
            HStack(spacing: 12) {
                if let errorMessage { Text(errorMessage).font(.caption).foregroundColor(.red).lineLimit(2) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? "Add" : "Save") { save() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft.title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(20)
        }
        .frame(width: 620, height: 680)
    }

    private func save() {
        do {
            try manager.upsert(draft)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Edits an optional string; empty means nil.
    private func optional(_ binding: Binding<String?>) -> Binding<String> {
        Binding(get: { binding.wrappedValue ?? "" }, set: { binding.wrappedValue = $0.isEmpty ? nil : $0 })
    }
}

private struct FieldRow: View {
    @Binding var field: CredentialField
    let onDelete: () -> Void
    @State private var revealed = false

    var body: some View {
        HStack(spacing: 8) {
            TextField("Name", text: $field.key).textFieldStyle(.roundedBorder).frame(width: 150)
            Group {
                if field.isSecret && !revealed {
                    SecureField("Value", text: $field.value)
                } else {
                    TextField("Value", text: $field.value)
                }
            }
            .textFieldStyle(.roundedBorder)
            .font(.system(.body, design: .monospaced))
            if field.isSecret {
                Button { revealed.toggle() } label: { Image(systemName: revealed ? "eye.slash" : "eye") }
                    .buttonStyle(.borderless).help(revealed ? "Hide" : "Show")
                Button { field.value = PasswordGenerator.make(); revealed = true } label: { Image(systemName: "dice") }
                    .buttonStyle(.borderless).help("Generate a 24-character password")
            }
            Toggle("Secret", isOn: $field.isSecret).toggleStyle(.switch).controlSize(.mini)
            Button(action: onDelete) { Image(systemName: "trash").foregroundColor(.red) }
                .buttonStyle(.plain).help("Remove field")
        }
    }
}
