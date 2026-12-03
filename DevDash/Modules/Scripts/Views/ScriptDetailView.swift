//
//  ScriptDetailView.swift
//  DevDash
//
//  Edit, run and configure one library script. Run output shows under the editor.
//

import SwiftUI

struct ScriptDetailView: View {
    let script: LibraryScript
    @ObservedObject private var state = ScriptsState.shared
    @State private var text = ""
    @State private var saved = ""
    @State private var meta = ScriptMeta()
    @State private var savedMeta = ScriptMeta()
    @State private var secretVars: [SecretVar] = []
    @State private var name = ""
    @State private var args = ""
    @State private var showSettings = false
    @State private var replacing: SecretFinding?

    private var library: ScriptLibrary { state.library }
    private var run: ScriptRun? { state.runs[script.name] }
    private var currentMeta: ScriptMeta {
        var m = meta
        m.secretEnv = Dictionary(secretVars.filter { !$0.name.isEmpty && !$0.ref.title.isEmpty }.map { ($0.name, $0.ref) }) { _, b in b }
        return m
    }
    private var dirty: Bool { text != saved || currentMeta != savedMeta }
    private var findings: [SecretFinding] { ScriptLibrary.findSecrets(in: text) }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if showSettings { settings; Divider() }
            if !findings.isEmpty { findingsBar; Divider() }
            VSplitView {
                CodeEditor(text: $text).frame(minHeight: 160)
                if let run { RunOutputPanel(run: run).frame(minHeight: 120) }
            }
        }
        .onAppear(perform: load)
        .sheet(item: $replacing) { f in
            ReplaceSecretSheet(finding: f, script: script, text: $text, secretVars: $secretVars)
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            TextField("Name", text: $name)
                .font(.title3.weight(.semibold))
                .textFieldStyle(.plain)
                .frame(maxWidth: 260)
                .onSubmit(rename)
            if dirty { Text("Edited").font(.caption).foregroundColor(.orange) }
            Spacer()
            TextField("arguments", text: $args)
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))
                .frame(width: 150)
            if run?.isRunning == true {
                VariantButton("Stop", icon: "stop.fill", variant: .danger) { run?.stop() }
            } else {
                VariantButton("Run", icon: "play.fill", variant: .primary) {
                    save()
                    state.run(script, args: splitArgs(args))
                }
            }
            VariantButton(icon: "macwindow", variant: .secondary, tooltip: "Run in Terminal") {
                save()
                state.runInTerminal(script, args: args)
            }
            VariantButton(icon: "square.and.arrow.down", variant: .secondary, tooltip: "Save (⌘S)", action: save)
                .keyboardShortcut("s", modifiers: .command)
                .disabled(!dirty)
            VariantButton(icon: "slider.horizontal.3", variant: .secondary, tooltip: "Description and secret variables") {
                showSettings.toggle()
            }
            VariantButton(icon: "folder", variant: .secondary, tooltip: "Show in Finder") { library.reveal(script) }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var settings: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                FormField(label: "Description") {
                    TextField("What this script does", text: $meta.description).textFieldStyle(.roundedBorder)
                }
                if let from = meta.importedFrom {
                    Text("Imported from \(from). Runs in that folder.").font(.caption).foregroundColor(.secondary)
                }
                FormField(label: "Secret variables") { SecretVarsEditor(vars: $secretVars) }
            }
            .padding(16)
        }
        .frame(maxHeight: 260)
    }

    private var findingsBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("\(findings.count) value\(findings.count == 1 ? "" : "s") look like hard-coded secrets",
                  systemImage: "exclamationmark.shield.fill")
                .font(.callout.weight(.medium))
                .foregroundColor(.orange)
            ForEach(findings) { f in
                HStack(spacing: 8) {
                    Text("Line \(f.line)").font(.caption.monospacedDigit()).foregroundColor(.secondary).frame(width: 52, alignment: .leading)
                    Text(f.text.replacingOccurrences(of: f.value, with: "•••••"))
                        .font(.system(.caption, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Move to Credentials…") { replacing = f }.controlSize(.small)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.08))
    }

    private func load() {
        text = library.text(of: script)
        saved = text
        meta = library.meta(for: script)
        savedMeta = meta
        secretVars = meta.secretEnv.map { SecretVar(name: $0.key, ref: $0.value) }.sorted { $0.name < $1.name }
        name = script.name
    }

    private func save() {
        guard dirty else { return }
        do {
            let m = currentMeta
            try library.save(text, meta: m, name: script.name)
            saved = text
            meta = m
            savedMeta = m
        } catch { state.fail("Save Failed", error) }
    }

    private func rename() {
        save()
        do { state.selected = try library.rename(script, to: name) } catch {
            name = script.name
            state.fail("Rename Failed", error)
        }
    }

    /// Splits on spaces, keeping "quoted words" together.
    private func splitArgs(_ s: String) -> [String] {
        var out: [String] = [], cur = "", quote: Character?
        for ch in s {
            if let q = quote { if ch == q { quote = nil } else { cur.append(ch) } }
            else if ch == "\"" || ch == "'" { quote = ch }
            else if ch == " " { if !cur.isEmpty { out.append(cur); cur = "" } }
            else { cur.append(ch) }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }
}

/// Live output of the last run, with its exit code.
private struct RunOutputPanel: View {
    @ObservedObject var run: ScriptRun

    var body: some View {
        CommandOutputView(dataSource: run.output) {
            HStack(spacing: 6) {
                if run.isRunning {
                    ProgressView().controlSize(.small)
                    Text("Running").font(.caption)
                } else if let code = run.exitCode {
                    Circle().fill(code == 0 ? AppTheme.statusRunning : AppTheme.statusStopped).frame(width: 8, height: 8)
                    Text("Exit \(code)").font(.caption.monospacedDigit())
                }
            }
        }
    }
}

/// Moves a hard-coded value into Credentials and puts a variable in the script.
private struct ReplaceSecretSheet: View {
    @Environment(\.dismiss) private var dismiss
    let finding: SecretFinding
    let script: LibraryScript
    @Binding var text: String
    @Binding var secretVars: [SecretVar]

    @ObservedObject private var credentials = CredentialsManagerState.shared
    @State private var varName = ""
    @State private var useExisting = false
    @State private var existing = SecretVar(name: "", ref: SecretRef(title: ""))
    @State private var title = ""
    @State private var project = ""
    @State private var field = "password"
    @State private var alsoOthers = true
    @State private var error: String?

    /// Other library scripts with the same value written in.
    private var others: [LibraryScript] {
        ScriptLibrary.shared.all.filter { $0 != script && ScriptLibrary.shared.text(of: $0).contains(finding.value) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Move secret to Credentials").font(.headline)
            Text("Line \(finding.line): \(finding.text.replacingOccurrences(of: finding.value, with: "•••••"))")
                .font(.system(.caption, design: .monospaced)).foregroundColor(.secondary)
            FormField(label: "Variable name", hint: "The script reads it as \"$\(varName.isEmpty ? "NAME" : varName)\".") {
                TextField("DB_PASSWORD", text: $varName).textFieldStyle(.roundedBorder)
            }
            Picker("", selection: $useExisting) {
                Text("New credential").tag(false)
                Text("Existing credential").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if useExisting {
                SecretVarsEditorRow(v: $existing)
            } else {
                HStack {
                    FormField(label: "Title") { TextField("SQL Server local", text: $title).textFieldStyle(.roundedBorder) }
                    FormField(label: "Project") { TextField("optional", text: $project).textFieldStyle(.roundedBorder) }
                    FormField(label: "Field") { TextField("password", text: $field).textFieldStyle(.roundedBorder) }
                }
                Text("The value found in the script is saved as this field.").font(.caption).foregroundColor(.secondary)
            }
            if !others.isEmpty {
                Toggle("Also replace it in \(others.count) other script\(others.count == 1 ? "" : "s"): \(others.map(\.name).joined(separator: ", "))",
                       isOn: $alsoOthers)
                    .font(.caption)
            }
            if let error { Text(error).font(.caption).foregroundColor(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Replace", action: apply).keyboardShortcut(.defaultAction)
                    .disabled(varName.isEmpty || (useExisting ? existing.ref.title.isEmpty : title.isEmpty))
            }
        }
        .padding(20)
        .frame(width: 560)
        .onAppear { varName = finding.suggestedName }
    }

    private func apply() {
        do {
            let ref: SecretRef
            if useExisting {
                ref = existing.ref
            } else {
                let p = project.trimmingCharacters(in: .whitespaces)
                ref = SecretRef(title: title, project: p.isEmpty ? nil : p, field: field)
                try CredentialsManagerState.shared.manager.upsert(Credential(
                    title: title, project: ref.project, category: CredentialCategory.databases,
                    fields: [CredentialField(key: field, value: finding.value, isSecret: true)]))
            }
            text = Self.replace(finding.value, with: varName, in: text)
            secretVars.removeAll { $0.name == varName }
            secretVars.append(SecretVar(name: varName, ref: ref))
            if alsoOthers {
                let lib = ScriptLibrary.shared
                for s in others {
                    var m = lib.meta(for: s)
                    m.secretEnv[varName] = ref
                    try lib.save(Self.replace(finding.value, with: varName, in: lib.text(of: s)), meta: m, name: s.name)
                }
            }
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// 'value' and "value" become "$NAME" (single quotes would stop the expansion); a bare value becomes ${NAME}.
    static func replace(_ value: String, with name: String, in text: String) -> String {
        text.replacingOccurrences(of: "'\(value)'", with: "\"$\(name)\"")
            .replacingOccurrences(of: "\"\(value)\"", with: "\"$\(name)\"")
            .replacingOccurrences(of: value, with: "${\(name)}")
    }
}

/// One credential + field picker, reusing SecretVarsEditor's row.
private struct SecretVarsEditorRow: View {
    @Binding var v: SecretVar
    var body: some View {
        SecretVarsEditor(vars: Binding(get: { [v] }, set: { if let first = $0.first { v = first } }), compact: true)
    }
}
