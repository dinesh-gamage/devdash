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
    /// Read-only until the user presses Edit, so a stray key press can't change a script.
    @State private var editing = false
    @State private var showSettings = false
    @State private var replacing: SecretFinding?
    /// bash -n result of the last test or save. nil = no problem found.
    @State private var syntaxError: String?
    @State private var confirmSaveWithError = false
    @State private var confirmDiscard = false

    private var library: ScriptLibrary { state.library }
    private var run: ScriptRun? { state.runs[script.name] }
    private var currentMeta: ScriptMeta {
        var m = meta
        m.secretEnv = Dictionary(secretVars.filter { !$0.name.isEmpty && !$0.ref.title.isEmpty }.map { ($0.name, $0.ref) }) { _, b in b }
        return m
    }
    private var dirty: Bool { text != saved || currentMeta != savedMeta || name != script.name }
    private var findings: [SecretFinding] { ScriptLibrary.findSecrets(in: text) }

    var body: some View {
        VStack(spacing: 0) {
            if editing { editHeader } else { viewHeader }
            Divider()
            if editing && showSettings { settings; Divider() }
            if !editing { infoBar }
            if let syntaxError { syntaxBar(syntaxError); Divider() }
            if !findings.isEmpty { findingsBar; Divider() }
            VSplitView {
                CodeEditor(text: $text, editable: editing)
                    .frame(minHeight: 160)
                    .overlay(alignment: .topTrailing) {
                        if !editing {
                            Text("Read only").font(.caption2).foregroundColor(.secondary)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(.quaternary, in: Capsule())
                                .padding(8)
                        }
                    }
                if let run { RunOutputPanel(run: run).frame(minHeight: 120) }
            }
        }
        .onAppear(perform: load)
        .sheet(item: $replacing) { f in
            ReplaceSecretSheet(finding: f, script: script, text: $text, secretVars: $secretVars)
        }
        .alert("The script has a syntax error", isPresented: $confirmSaveWithError) {
            Button("Keep Editing", role: .cancel) {}
            Button("Save Anyway", role: .destructive) { save(force: true) }
        } message: {
            Text(syntaxError ?? "")
        }
        .alert("Discard changes?", isPresented: $confirmDiscard) {
            Button("Keep Editing", role: .cancel) {}
            Button("Discard", role: .destructive) { discard() }
        } message: {
            Text("Your changes to \(script.name) are not saved.")
        }
    }

    // MARK: Headers

    private var viewHeader: some View {
        HStack(spacing: 10) {
            Text(script.name).font(.title3.weight(.semibold))
            Spacer()
            argsField
            runButton
            VariantButton(icon: "macwindow", variant: .secondary, tooltip: "Run in Terminal") {
                state.runInTerminal(script, args: args)
            }
            VariantButton(icon: "pencil", variant: .primary, tooltip: "Edit") { editing = true }
            VariantButton(icon: "folder", variant: .secondary, tooltip: "Show in Finder") { library.reveal(script) }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var editHeader: some View {
        HStack(spacing: 10) {
            TextField("Name", text: $name)
                .font(.title3.weight(.semibold))
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 240)
            Text(dirty ? "Edited" : "Editing").font(.caption).foregroundColor(dirty ? .orange : .secondary)
            Spacer()
            argsField
            if run?.isRunning == true {
                VariantButton("Stop", icon: "stop.fill", variant: .danger) { run?.stop() }
            } else {
                VariantButton("Test", icon: "checkmark.seal", variant: .secondary, action: test)
                    .help("Check the syntax, then run the unsaved version. Nothing is saved.")
            }
            VariantButton(icon: "slider.horizontal.3", variant: .secondary, tooltip: "Description and secret variables") {
                showSettings.toggle()
            }
            VariantButton("Cancel", variant: .secondary) { if dirty { confirmDiscard = true } else { discard() } }
            VariantButton("Save", icon: "square.and.arrow.down", variant: .primary) { save(force: false) }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(!dirty)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var argsField: some View {
        TextField("arguments", text: $args)
            .textFieldStyle(.roundedBorder)
            .font(.system(.body, design: .monospaced))
            .frame(width: 150)
    }

    @ViewBuilder private var runButton: some View {
        if run?.isRunning == true {
            VariantButton("Stop", icon: "stop.fill", variant: .danger) { run?.stop() }
        } else {
            VariantButton("Run", icon: "play.fill", variant: .primary) { _ = state.run(script, args: splitArgs(args)) }
        }
    }

    // MARK: Bars

    /// Description, origin and secret variable names, shown in read-only mode.
    @ViewBuilder private var infoBar: some View {
        let lines = [
            meta.description.isEmpty ? nil : meta.description,
            meta.importedFrom.map { "Imported from \($0). Runs in that folder." },
            meta.secretEnv.isEmpty ? nil : "Secret variables: " + meta.secretEnv.keys.sorted().joined(separator: ", "),
        ].compactMap { $0 }
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(lines, id: \.self) { Text($0).font(.callout).foregroundColor(.secondary).textSelection(.enabled) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            Divider()
        }
    }

    private func syntaxBar(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "xmark.octagon.fill").foregroundColor(.red)
            VStack(alignment: .leading, spacing: 2) {
                Text("Syntax error").font(.callout.weight(.medium))
                Text(message).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
            }
            Spacer()
            Button { syntaxError = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.red.opacity(0.08))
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
                    if editing {
                        Button("Move to Credentials…") { replacing = f }.controlSize(.small)
                    }
                }
            }
            if !editing {
                Text("Edit the script to move them into Credentials.").font(.caption).foregroundColor(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.08))
    }

    // MARK: Actions

    private func load() {
        text = library.text(of: script)
        saved = text
        meta = library.meta(for: script)
        savedMeta = meta
        secretVars = meta.secretEnv.map { SecretVar(name: $0.key, ref: $0.value) }.sorted { $0.name < $1.name }
        name = script.name
    }

    /// Syntax check, then a run of the unsaved text from a temporary copy.
    private func test() {
        syntaxError = ScriptLibrary.syntaxErrors(in: text)
        guard syntaxError == nil else { return }
        _ = state.test(script, text: text, meta: currentMeta, args: splitArgs(args))
    }

    private func save(force: Bool) {
        guard dirty else { editing = false; return }
        if !force {
            syntaxError = ScriptLibrary.syntaxErrors(in: text)
            if syntaxError != nil { confirmSaveWithError = true; return }
        }
        do {
            let m = currentMeta
            try library.save(text, meta: m, name: script.name)
            saved = text
            meta = m
            savedMeta = m
            editing = false
            showSettings = false
            if name != script.name {
                do { state.selected = try library.rename(script, to: name) } catch {
                    name = script.name
                    state.fail("Rename Failed", error)
                }
            }
        } catch { state.fail("Save Failed", error) }
    }

    private func discard() {
        load()
        syntaxError = nil
        editing = false
        showSettings = false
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
