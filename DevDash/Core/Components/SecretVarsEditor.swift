//
//  SecretVarsEditor.swift
//  DevDash
//
//  Rows of "ENV_NAME ← credential › field". Shows names only, never values.
//  Used by the service form and the Scripts page.
//

import SwiftUI

struct SecretVarsEditor: View {
    @Binding var vars: [SecretVar]
    /// Just the credential and field pickers for one row (no name, add or remove).
    var compact = false
    @ObservedObject private var credentials = CredentialsManagerState.shared

    private var all: [Credential] {
        credentials.manager.credentials.sorted { ($0.project ?? "", $0.title) < ($1.project ?? "", $1.title) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !compact { HStack(spacing: 4) {
                Image(systemName: "lock.fill").foregroundColor(.secondary).font(.caption)
                Text("Filled from Credentials each time it runs. The value is never saved here.")
                    .font(.caption).foregroundColor(.secondary)
            } }
            ForEach($vars) { $v in
                HStack(spacing: 8) {
                    if !compact {
                        TextField("ENV_NAME", text: $v.name)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(.body, design: .monospaced))
                            .frame(maxWidth: 170)
                        Image(systemName: "arrow.left").foregroundColor(.secondary)
                    }
                    Picker("", selection: credentialBinding($v)) {
                        Text("Choose credential…").tag(String?.none)
                        ForEach(all) { c in
                            Text(c.project.map { "\($0) › \(c.title)" } ?? c.title).tag(Optional(c.id.uuidString))
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 240)
                    Picker("", selection: $v.ref.field) {
                        ForEach(fields(for: v.ref), id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 140)
                    if !compact {
                        Button { vars.removeAll { $0.id == v.id } } label: {
                            Image(systemName: "minus.circle.fill").foregroundColor(.red)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            if !compact {
                Button { vars.append(SecretVar(name: "", ref: SecretRef(title: ""))) } label: {
                    Label("Add Secret Variable", systemImage: "plus.circle").font(.callout)
                }
                .buttonStyle(.plain)
                .foregroundColor(.accentColor)
            }
        }
    }

    private func credential(for ref: SecretRef) -> Credential? {
        all.first { $0.title.caseInsensitiveCompare(ref.title) == .orderedSame
            && ($0.project ?? "").caseInsensitiveCompare(ref.project ?? "") == .orderedSame }
    }

    private func credentialBinding(_ v: Binding<SecretVar>) -> Binding<String?> {
        Binding(
            get: { credential(for: v.wrappedValue.ref)?.id.uuidString },
            set: { id in
                guard let c = all.first(where: { $0.id.uuidString == id }) else { return }
                let keys = fields(for: SecretRef(title: c.title, project: c.project))
                let field = keys.contains(v.wrappedValue.ref.field) ? v.wrappedValue.ref.field : (keys.first ?? "password")
                v.wrappedValue.ref = SecretRef(title: c.title, project: c.project, field: field)
            }
        )
    }

    /// Field keys of the chosen credential, plus "username" when it has one. Keeps the current field listed.
    private func fields(for ref: SecretRef) -> [String] {
        var keys = credential(for: ref).map { c in (c.username?.isEmpty == false ? ["username"] : []) + c.fields.map(\.key) } ?? []
        if !keys.contains(ref.field) { keys.append(ref.field) }
        return keys
    }
}
