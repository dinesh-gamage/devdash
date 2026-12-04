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

    private var hasLogin: Bool { draft.username?.isEmpty == false || draft.url?.isEmpty == false }
    private var hasNotes: Bool { draft.notes?.isEmpty == false }

    var body: some View {
        SheetForm(isNew ? "Add Credential" : "Edit Credential",
                  subtitle: "Secret fields are sealed in the vault and stay masked until revealed.",
                  width: 720, scrolls: true) {
            FormField(label: "Title") {
                TextField("e.g., Production Database", text: $draft.title).textFieldStyle(.app)
            }
            HStack(alignment: .top, spacing: 18) {
                FormField(label: "Project") {
                    HStack(spacing: 8) {
                        TextField("None", text: optional($draft.project)).textFieldStyle(.app)
                        Menu {
                            Button("None") { draft.project = nil }
                            ForEach(manager.projects, id: \.self) { p in Button(p) { draft.project = p } }
                        } label: { Image(systemName: "chevron.down") }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .disabled(manager.projects.isEmpty)
                        .pointerStyle(.link)
                        .tip("Pick a project")
                    }
                }
                FormField(label: "Category", width: 220) {
                    Picker(selection: $draft.category) {
                        ForEach(CredentialCategory.all, id: \.self) { Text($0).tag($0) }
                    } label: { EmptyView() }
                    .labelsHidden()
                    .fixedSize()
                }
            }

            fields

            FoldBox("Login", summary: draft.username ?? draft.url, icon: "person", startOpen: hasLogin) {
                Divider()
                VStack(alignment: .leading, spacing: 14) {
                    FormField(label: "Username") {
                        TextField("user@example.com", text: optional($draft.username)).textFieldStyle(.app)
                    }
                    FormField(label: "URL / Server") {
                        TextField("https://example.com", text: optional($draft.url)).textFieldStyle(.app)
                    }
                }
                .padding(14)
            }

            FoldBox("Notes", summary: draft.notes?.components(separatedBy: .newlines).first, icon: "note.text", startOpen: hasNotes) {
                Divider()
                TextEditor(text: optional($draft.notes))
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .frame(height: 90)
                    .padding(6)
                    .background(Color(NSColor.textBackgroundColor).opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.18)))
                    .padding(14)
            }
        } footer: {
            if let errorMessage {
                Text(errorMessage).font(.callout).foregroundColor(.red).lineLimit(2)
            }
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button(isNew ? "Add" : "Save") { save() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(draft.title.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .frame(minHeight: 480, idealHeight: 680)
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Fields").font(.callout.weight(.medium))
                Text("Passwords, tokens and other values. Tick Secret to mask a value.").font(.caption).foregroundColor(.secondary)
            }
            ForEach($draft.fields) { $field in
                FieldRow(field: $field) { draft.fields.removeAll { $0.id == field.id } }
            }
            Button { draft.fields.append(CredentialField(key: "", value: "", isSecret: true)) } label: {
                Label("Add Field", systemImage: "plus")
            }
            .pointerStyle(.link)
            .padding(.top, 2)
        }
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

/// One field: name, value (masked when secret), reveal and generate for secrets, Secret check box, remove.
private struct FieldRow: View {
    @Binding var field: CredentialField
    let onDelete: () -> Void
    @State private var revealed = false
    @State private var nameOpen = false

    var body: some View {
        HStack(spacing: 10) {
            ComboField(placeholder: "Name", text: $field.key, sections: [
                ComboSection(title: "Common", items: FieldNames.common.map { ComboItem(title: $0.name, icon: $0.secret ? "lock" : "textformat") }),
                ComboSection(title: "Used before", items: FieldNames.usedBefore.map { ComboItem(title: $0) }),
            ], onPick: { item in
                if let hit = FieldNames.common.first(where: { $0.name == item.title }) { field.isSecret = hit.secret }
            }, onOpenChange: { nameOpen = $0 })
            .onChange(of: field.key) { _, k in
                // Typed a known name: set Secret to match it.
                if let hit = FieldNames.common.first(where: { $0.name.caseInsensitiveCompare(k) == .orderedSame }) {
                    field.isSecret = hit.secret
                }
            }
            .frame(maxWidth: 200)
            Group {
                if field.isSecret && !revealed {
                    SecureField("Value", text: $field.value)
                } else {
                    TextField("Value", text: $field.value)
                }
            }
            .textFieldStyle(.app)
            .font(.system(.body, design: .monospaced))
            if field.isSecret {
                iconButton(revealed ? "eye.slash" : "eye", tip: revealed ? "Hide" : "Show") { revealed.toggle() }
                iconButton("dice", tip: "Generate a 24-character password") {
                    field.value = PasswordGenerator.make()
                    revealed = true
                }
            }
            HStack(spacing: 6) {
                CheckBox(on: field.isSecret, size: 18)
                Text("Secret").font(.callout)
            }
            .contentShape(Rectangle())
            .pointerStyle(.link)
            .onTapGesture { field.isSecret.toggle() }
            .tip("Mask this value")
            RemoveRowButton(help: "Remove field", action: onDelete)
        }
        .zIndex(nameOpen ? 10 : 0)
    }

    private func iconButton(_ icon: String, tip: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).foregroundColor(.secondary).frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .tip(tip)
    }
}

/// Field names developers use most, and whether the value is a secret.
@MainActor
enum FieldNames {
    static let common: [(name: String, secret: Bool)] = [
        ("Username", false), ("Password", true), ("Email", false),
        ("API Key", true), ("Access Token", true), ("Refresh Token", true), ("Secret", true),
        ("Client ID", false), ("Client Secret", true),
        ("Access Key ID", false), ("Secret Access Key", true), ("Region", false),
        ("Host", false), ("Port", false), ("Database", false), ("Connection String", true),
        ("Private Key", true), ("Passphrase", true), ("PIN", true), ("Recovery Codes", true),
        ("Webhook URL", true), ("Account ID", false),
    ]

    /// Other names already used in the vault, most used first.
    static var usedBefore: [String] {
        let known = Set(common.map { $0.name.lowercased() })
        var counts: [String: Int] = [:]
        for c in CredentialsManagerState.shared.manager.credentials {
            for f in c.fields {
                let k = f.key.trimmingCharacters(in: .whitespaces)
                if !k.isEmpty, !known.contains(k.lowercased()) { counts[k, default: 0] += 1 }
            }
        }
        return counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(12).map(\.key)
    }
}
