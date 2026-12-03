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
        SheetForm(existing == nil ? "Add Connection" : "Edit Connection",
                  subtitle: "A SQL Server connection. The password is kept in this Mac's Keychain.", width: 640) {
            FormField(label: "Name") {
                InputField("e.g. Local iviva", text: $draft.name)
            }
            HStack(alignment: .top, spacing: 12) {
                FormField(label: "Host") {
                    InputField("127.0.0.1", text: $draft.host)
                }
                FormField(label: "Port", width: 110) {
                    InputField("1433", text: $port)
                }
            }
            HStack(alignment: .top, spacing: 12) {
                FormField(label: "User") {
                    InputField("sa", text: $draft.user)
                }
                FormField(label: "Password", hint: existing == nil ? nil : "Leave empty to keep the saved password") {
                    SecureField("Password", text: $password).textFieldStyle(.app)
                }
            }
            FoldBox("More options", summary: optionsSummary, icon: "slider.horizontal.3",
                    startOpen: !draft.database.isEmpty || !draft.trustServerCertificate) {
                Divider()
                FormField(label: "Default database", hint: "The database new query tabs start in. Empty uses the server default.") {
                    InputField("master", text: $draft.database)
                }
                .padding(14)
                Divider()
                CheckRow(on: draft.trustServerCertificate, toggle: { draft.trustServerCertificate.toggle() }) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Trust the server certificate")
                        Text("For local and self-signed servers.").font(.caption).foregroundColor(.secondary)
                    }
                }
            }
            if testing {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Testing the connection").font(.callout) }
            } else if let testResult {
                Notice(testResult.text, color: testResult.ok ? .green : .red,
                       icon: testResult.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                    .textSelection(.enabled)
            }
            if let saveError {
                Notice(saveError, color: .red, icon: "xmark.octagon.fill")
            }
        } footer: {
            Spacer()
            Button { test() } label: { Label("Test Connection", systemImage: "bolt.horizontal") }
                .disabled(testing || !isValid)
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button(existing == nil ? "Add Connection" : "Save") { save() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!isValid)
        }
    }

    private var optionsSummary: String {
        [draft.database.isEmpty ? "Server default database" : draft.database,
         draft.trustServerCertificate ? "trust certificate" : "check certificate"].joined(separator: " · ")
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
