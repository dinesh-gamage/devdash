//
//  DBConnectionFormView.swift
//  DevDash
//
//  Add or edit a connection. "Test" runs `select @@version` with the values in the form.
//

import SwiftUI

struct DBConnectionFormView: View {
    let manager: DBManager
    let existing: DBConnection?
    @Environment(\.dismiss) private var dismiss

    @State private var draft: DBConnection
    @State private var port: String
    @State private var password = ""
    @State private var testing = false
    @State private var testResult: (ok: Bool, text: String)?
    @State private var saveError: String?

    init(manager: DBManager, existing: DBConnection?) {
        self.manager = manager
        self.existing = existing
        let start = existing ?? DBConnection(name: "")
        _draft = State(initialValue: start)
        _port = State(initialValue: String(start.port))
    }

    private var isValid: Bool {
        !draft.name.trimmingCharacters(in: .whitespaces).isEmpty && !draft.host.isEmpty && !draft.user.isEmpty
            && Int(port) != nil && (existing != nil || !password.isEmpty)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(existing == nil ? "Add Connection" : "Edit Connection").font(AppTheme.h2)
                Spacer()
                Button(action: { dismiss() }) { Image(systemName: "xmark").foregroundColor(.secondary) }
                    .buttonStyle(.plain)
            }
            .padding(20)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    FormField(label: "Name") {
                        TextField("e.g., Local iviva", text: $draft.name).textFieldStyle(.roundedBorder)
                    }
                    HStack(spacing: 12) {
                        FormField(label: "Host") {
                            TextField("127.0.0.1", text: $draft.host).textFieldStyle(.roundedBorder)
                        }
                        FormField(label: "Port", width: 100) {
                            TextField("1433", text: $port).textFieldStyle(.roundedBorder)
                        }
                    }
                    FormField(label: "User") {
                        TextField("sa", text: $draft.user).textFieldStyle(.roundedBorder)
                    }
                    FormField(label: "Password", hint: existing == nil ? "Stored in the Keychain" : "Leave empty to keep the saved password") {
                        SecureField("Password", text: $password).textFieldStyle(.roundedBorder)
                    }
                    FormField(label: "Default Database", hint: "Optional") {
                        TextField("master", text: $draft.database).textFieldStyle(.roundedBorder)
                    }
                    Toggle("Trust server certificate (local and self-signed servers)", isOn: $draft.trustServerCertificate)

                    if let testResult {
                        Label(testResult.text, systemImage: testResult.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                            .foregroundColor(testResult.ok ? .green : .red)
                            .font(.callout)
                            .textSelection(.enabled)
                    }
                    if let saveError {
                        Label(saveError, systemImage: "xmark.octagon.fill").foregroundColor(.red).font(.callout)
                    }
                }
                .padding(20)
            }

            Divider()

            HStack(spacing: 12) {
                Button("Cancel") { dismiss() }.buttonStyle(.bordered)
                Button(testing ? "Testing…" : "Test") { test() }
                    .buttonStyle(.bordered)
                    .disabled(testing || !isValid)
                Spacer()
                Button(existing == nil ? "Add Connection" : "Save") { save() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!isValid)
            }
            .padding(20)
        }
        .frame(width: 560, height: 600)
    }

    private func current() -> DBConnection {
        var c = draft
        c.name = c.name.trimmingCharacters(in: .whitespaces)
        c.port = Int(port) ?? 1433
        return c
    }

    private func test() {
        testing = true
        testResult = nil
        Task {
            let result = await manager.run("select @@version as version", on: current(), database: nil,
                                           password: password.isEmpty ? nil : password)
            if result.ok, let version = result.resultSets.first?.rows.first?.first ?? nil {
                testResult = (true, version.components(separatedBy: "\n").first ?? version)
            } else {
                testResult = (false, result.errorText ?? "No answer from the server.")
            }
            testing = false
        }
    }

    private func save() {
        do {
            try manager.save(current(), password: password)
            dismiss()
        } catch {
            saveError = "Could not save the password to the Keychain: \(error.localizedDescription)"
        }
    }
}
