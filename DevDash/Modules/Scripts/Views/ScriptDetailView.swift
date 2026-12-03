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
            VStack(alignment: .leading, spacing: 16) {
                if editing { editHeader } else { viewHeader }
                if editing { argsRow; settings }
                if let syntaxError { syntaxBar(syntaxError) }
                if !findings.isEmpty { findingsBar }
            }
            .padding(.horizontal, 24).padding(.vertical, 18)
            Divider()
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
        .confirmAlert("The script has a syntax error", isPresented: $confirmSaveWithError,
                      message: syntaxError ?? "", action: "Save Anyway") { save(force: true) }
        .alert("Discard changes?", isPresented: $confirmDiscard) {
            Button("Keep Editing", role: .cancel) {}
            Button("Discard", role: .destructive) { discard() }
        } message: {
            Text("Your changes to \(script.name) are not saved.")
        }
    }

    // MARK: Headers

    /// Name with chips and a grey line on the left, labelled tiles on the right, arguments under them.
    private var viewHeader: some View {
        VStack(alignment: .leading, spacing: 16) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 24) {
                    summary.fixedSize()
                    Spacer(minLength: 16)
                    HStack(spacing: 10) { viewTiles }
                }
                VStack(alignment: .leading, spacing: 16) {
                    summary
                    FlowLayout(spacing: 10) { viewTiles }
                }
            }
            argsRow
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "terminal").foregroundColor(.secondary)
                Text(script.name).font(.title2.weight(.semibold)).lineLimit(1)
            }
            ChipRow(chips: chips)
            if let line = summaryLine {
                Text(line).font(.callout).foregroundColor(.secondary).lineLimit(2)
            }
        }
    }

    private var summaryLine: String? {
        if !meta.description.isEmpty { return meta.description }
        if let from = meta.importedFrom { return "Imported from \((from as NSString).abbreviatingWithTildeInPath). Runs in that folder." }
        return nil
    }

    private var chips: [(String, Color)] {
        var c: [(String, Color)] = []
        if run?.isRunning == true { c.append(("Running", .orange)) }
        else if let code = run?.exitCode { c.append((code == 0 ? "Last run OK" : "Last run failed (exit \(code))", code == 0 ? .green : .red)) }
        else { c.append(("Not run yet", .secondary)) }
        if !meta.secretEnv.isEmpty { c.append(("\(meta.secretEnv.count) secret\(meta.secretEnv.count == 1 ? "" : "s")", .secondary)) }
        if meta.importedFrom != nil { c.append(("Imported", .secondary)) }
        if !findings.isEmpty { c.append(("\(findings.count) hard-coded secret\(findings.count == 1 ? "" : "s")", .orange)) }
        return c
    }

    @ViewBuilder private var viewTiles: some View {
        if run?.isRunning == true {
            tile("Stop", "stop.fill", tint: .red) { run?.stop() }
        } else {
            tile("Run", "play.fill", tint: .accentColor) { _ = state.run(script, args: splitArgs(args)) }
        }
        tile("Terminal", "macwindow") { state.runInTerminal(script, args: args) }
        tile("Edit", "pencil") { editing = true }
        tile("Finder", "folder") { library.reveal(script) }
        tile("Delete", "trash", tint: .red) { state.scriptToDelete = script }
    }

    private func tile(_ title: String, _ icon: String, tint: Color? = nil, _ action: @escaping () -> Void) -> some View {
        ActionTile(title, icon, tint: tint, action: action).frame(width: 88)
    }

    private var argsRow: some View {
        HStack(spacing: 12) {
            Text("Arguments").foregroundColor(.secondary)
            InputField("passed to Run, Test and Terminal, e.g. start --verbose", text: $args, mono: true)
                .frame(maxWidth: 480)
            Spacer(minLength: 0)
        }
    }

    private var editHeader: some View {
        HStack(spacing: 12) {
            InputField("Name", text: $name, mono: true).frame(maxWidth: 320)
            ChipRow(chips: [dirty ? ("Edited", .orange) : ("Editing", .secondary)])
            Spacer()
            if run?.isRunning == true {
                Button { run?.stop() } label: { Label("Stop", systemImage: "stop.fill") }.tint(.red)
            } else {
                Button(action: test) { Label("Test", systemImage: "checkmark.seal") }
                    .tip("Check the syntax, then run the unsaved version. Nothing is saved.")
            }
            Button("Cancel") { if dirty { confirmDiscard = true } else { discard() } }
            Button("Save") { save(force: false) }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut("s", modifiers: .command)
                .disabled(!dirty)
        }
    }

    // MARK: Bars

    private func syntaxBar(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "xmark.octagon.fill").foregroundColor(.red)
            VStack(alignment: .leading, spacing: 4) {
                Text("Syntax error").font(.callout.weight(.medium))
                Text(message).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
            }
            Spacer()
            Button { syntaxError = nil } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain).foregroundColor(.secondary).pointerStyle(.link).tip("Dismiss")
        }
        .padding(14)
        .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
    }

    /// Description and secret variables, folded while editing.
    private var settings: some View {
        let n = secretVars.count
        return FoldBox("Description and secret variables",
                       summary: [meta.description.isEmpty ? nil : meta.description, n > 0 ? "\(n) secret\(n == 1 ? "" : "s")" : nil]
                           .compactMap { $0 }.joined(separator: " · "),
                       startOpen: false) {
            Divider()
            VStack(alignment: .leading, spacing: 18) {
                FormField(label: "Description") {
                    TextField("What this script does", text: $meta.description).textFieldStyle(.app)
                }
                if let from = meta.importedFrom {
                    Text("Imported from \(from). Runs in that folder.").font(.callout).foregroundColor(.secondary)
                }
                VStack(alignment: .leading, spacing: 10) {
                    Text("Secret variables").font(.callout.weight(.medium))
                    SecretVarsEditor(vars: $secretVars)
                }
            }
            .padding(16)
        }
    }

    private var findingsBar: some View {
        FoldBox("\(findings.count) value\(findings.count == 1 ? "" : "s") look like hard-coded secrets",
                summary: editing ? "Move them to Credentials" : "Edit to move them to Credentials",
                icon: "exclamationmark.shield", startOpen: editing) {
            ForEach(findings) { f in
                Divider()
                HStack(spacing: 10) {
                    Text("Line \(f.line)").font(.callout.monospacedDigit()).foregroundColor(.secondary).frame(width: 64, alignment: .leading)
                    Text(f.text.replacingOccurrences(of: f.value, with: "•••••"))
                        .font(.system(.callout, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if editing { Button("Move to Credentials") { replacing = f } }
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
            }
        }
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
        SheetForm("Move Secret to Credentials", subtitle: "The value leaves the script. The script reads it from a variable instead.", width: 700) {
            Text("Line \(finding.line): \(finding.text.replacingOccurrences(of: finding.value, with: "•••••"))")
                .font(.system(.callout, design: .monospaced)).foregroundColor(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
            FormField(label: "Variable name", hint: "The script reads it as \"$\(varName.isEmpty ? "NAME" : varName)\".") {
                InputField("DB_PASSWORD", text: $varName, mono: true)
            }
            FormField(label: "Store it in") {
                HStack {
                    Picker(selection: $useExisting) {
                        Text("New credential").tag(false)
                        Text("Existing credential").tag(true)
                    } label: { EmptyView() }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                    Spacer(minLength: 0)
                }
            }
            if useExisting {
                SecretVarsEditorRow(v: $existing)
            } else {
                HStack(spacing: 12) {
                    FormField(label: "Title") { TextField("SQL Server local", text: $title).textFieldStyle(.app) }
                    FormField(label: "Project") { TextField("optional", text: $project).textFieldStyle(.app) }
                    FormField(label: "Field") { TextField("password", text: $field).textFieldStyle(.app) }
                }
                Text("The value found in the script is saved as this field.").font(.callout).foregroundColor(.secondary)
            }
            if !others.isEmpty {
                InfoBox {
                    CheckRow(on: alsoOthers, toggle: { alsoOthers.toggle() }) {
                        Text("Also replace it in \(others.count) other script\(others.count == 1 ? "" : "s"): \(others.map(\.name).joined(separator: ", "))")
                            .lineLimit(2)
                        Spacer(minLength: 0)
                    }
                }
            }
            if let error { Notice(error, color: .red) }
        } footer: {
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Replace", action: apply)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(varName.isEmpty || (useExisting ? existing.ref.title.isEmpty : title.isEmpty))
        }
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
