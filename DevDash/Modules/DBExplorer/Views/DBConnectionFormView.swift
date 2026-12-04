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
        !draft.name.trimmingCharacters(in: .whitespaces).isEmpty && !draft.host.isEmpty && Int(port) != nil
            && (draft.kind.optionalLogin || (!draft.user.isEmpty && (existing != nil || !password.isEmpty)))
    }

    /// "none", or the picked dependency's option id.
    private var depSelection: Binding<String> {
        Binding(get: {
            guard let d = draft.dependsOn else { return "none" }
            return DBDependencies.options().first { $0.dep == d }?.id ?? "none"
        }, set: { id in
            draft.dependsOn = DBDependencies.options().first { $0.id == id }?.dep
        })
    }

    var body: some View {
        SheetForm(existing == nil ? "Add Connection" : "Edit Connection",
                  subtitle: "A SQL Server, MongoDB or Redis server. Passwords are kept in this Mac's Keychain.", width: 640) {
            FormField(label: "Type") {
                Picker(selection: Binding(get: { draft.kind }, set: { kind in
                    // Moving to another type: take its usual port and user unless they were changed.
                    if Int(port) == draft.kind.defaultPort { port = String(kind.defaultPort) }
                    if draft.user == draft.kind.defaultUser { draft.user = kind.defaultUser }
                    draft.kind = kind
                })) {
                    ForEach(DBKind.allCases) { Label($0.label, systemImage: $0.icon).tag($0) }
                } label: { EmptyView() }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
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
                FormField(label: "User", hint: draft.kind.optionalLogin ? "Optional" : nil) {
                    InputField(draft.kind.defaultUser.isEmpty ? "none" : draft.kind.defaultUser, text: $draft.user)
                }
                FormField(label: "Password", hint: existing == nil ? (draft.kind.optionalLogin ? "Optional" : nil) : "Leave empty to keep the saved password") {
                    SecureField("Password", text: $password).textFieldStyle(.app)
                }
            }
            FormField(label: "Depends on", hint: "Started when you connect and it is not running, like the VPN in Repositories.") {
                SearchPicker(items: [PickItem(id: "none", title: "Nothing")] +
                             DBDependencies.options().map { PickItem(id: $0.id, title: $0.title, detail: $0.detail, group: $0.detail + "s") },
                             selection: depSelection, placeholder: "Nothing", icon: "link", minWidth: 320)
            }
            FoldBox("More options", summary: optionsSummary, icon: "slider.horizontal.3",
                    startOpen: !draft.database.isEmpty || (draft.kind == .mssql && !draft.trustServerCertificate)) {
                Divider()
                FormField(label: "Default database", hint: "The database new query tabs start in. Empty uses the server default.") {
                    InputField("master", text: $draft.database)
                }
                .padding(14)
                if draft.kind == .mssql {
                Divider()
                CheckRow(on: draft.trustServerCertificate, toggle: { draft.trustServerCertificate.toggle() }) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Trust the server certificate")
                        Text("For local and self-signed servers.").font(.caption).foregroundColor(.secondary)
                    }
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
        c.port = Int(port) ?? c.kind.defaultPort
        return c
    }

    private func test() {
        testing = true
        testResult = nil
        Task {
            let c = current()
            let pw = password.isEmpty ? nil : password
            switch c.kind {
            case .mssql:
                let result = await manager.run("select @@version as version", on: c, database: nil, password: pw)
                if result.ok, let version = result.resultSets.first?.rows.first?.first ?? nil {
                    testResult = (true, version.components(separatedBy: "\n").first ?? version)
                } else {
                    testResult = (false, result.errorText ?? "No answer from the server.")
                }
            case .redis, .mongodb:
                let result = await manager.engine(["op": "databases"], on: c, password: pw)
                testResult = result.ok ? (true, result.serverVersion ?? "Connected.") : (false, result.errorText ?? "No answer from the server.")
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
