//
//  FormComponents.swift
//  DevDash
//
//  Created by Dinesh Gamage on 2026-02-20.
//

import SwiftUI
import AppKit

// MARK: - Environment Variable Model

struct EnvVar: Identifiable {
    let id = UUID()
    var key: String
    var value: String
}

// MARK: - Service Form Content

struct ServiceFormContent: View {
    @Binding var draft: ServiceDraft
    @ObservedObject private var library = ScriptLibrary.shared
    @State private var importError: String?

    /// The library script the service runs, if any.
    private var libraryScript: LibraryScript? { library.script(at: draft.script.path) }

    /// Name, type and what to run up top. Everything else folds, with a summary while closed.
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            FormField(label: "Name") {
                TextField("My Service", text: $draft.name).textFieldStyle(.app)
            }
            FormField(label: "Type") {
                HStack {
                    Picker(selection: $draft.isScript) {
                        Text("Command").tag(false)
                        Text("Script").tag(true)
                    } label: { EmptyView() }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                    Spacer(minLength: 0)
                }
            }
            if draft.isScript {
                FormField(label: "Script", hint: scriptHint) { scriptChooser }
                if let importError { Notice(importError, color: .red) }
            } else {
                FormField(label: "Command", hint: "sudo works. DevDash shows a password popup.") {
                    TextField("/usr/bin/myservice start", text: $draft.command)
                        .textFieldStyle(.app).font(.system(.body, design: .monospaced))
                }
            }
            VStack(spacing: 12) {
                section("Running status", "circle.dashed", statusSummary, open: !draft.isScript && draft.tracking != .process) { statusFields }
                section("Folder and logs", "folder", folderSummary) { folderFields }
                section("Environment", "key", envSummary, open: !draft.envVars.isEmpty || !draft.secretVars.isEmpty) { envFields }
                section("Before start", "list.bullet", prereqSummary, open: !draft.prerequisites.isEmpty) { prereqFields }
                section("Stop and restart", "stop.circle", stopSummary) { stopFields }
            }
            .padding(.top, 4)
        }
    }

    private func section<C: View>(_ title: String, _ icon: String, _ summary: String, open: Bool = false,
                                  @ViewBuilder _ content: @escaping () -> C) -> some View {
        FoldBox(title, summary: summary, icon: icon, startOpen: open) {
            Divider()
            VStack(alignment: .leading, spacing: 16) { content() }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
        }
    }

    // MARK: Script

    private var scriptHint: String {
        if libraryScript != nil { return "From the Scripts tab. Edit it there." }
        if draft.script.path.isEmpty { return "Pick one from the Scripts tab, import a file into it, or link a file where it is." }
        return "Linked file, not in the Scripts tab: \(draft.script.path)"
    }

    /// Library scripts in a list. Import copies a file into the library; Link uses the file where it is.
    private var scriptChooser: some View {
        HStack(spacing: 10) {
            Picker(selection: Binding(
                get: { libraryScript?.url.path ?? (draft.script.path.isEmpty ? "" : "linked") },
                set: { path in if !path.isEmpty, path != "linked" { useScript(path: path) } }
            )) {
                Text("Choose a script").tag("")
                if libraryScript == nil && !draft.script.path.isEmpty {
                    Text("\((draft.script.path as NSString).lastPathComponent) (linked)").tag("linked")
                }
                ForEach(library.all) { Text($0.name).tag($0.url.path) }
            } label: { EmptyView() }
            .labelsHidden().fixedSize()
            Spacer(minLength: 0)
            Button("Import") { importScript() }
                .tip("Copy a script file into the Scripts tab and use it")
            Button("Link File") { chooseScript() }
                .tip("Use a script file where it is, without copying it")
        }
    }

    private func importScript() {
        pick(directory: false, title: "Import Script", start: "") { path in
            do {
                let names = try library.importScripts([URL(fileURLWithPath: path)])
                if let name = names.first, let s = library.script(named: name) {
                    importError = nil
                    useScript(path: s.url.path)
                }
            } catch { importError = "Import failed: \(error.localizedDescription)" }
        }
    }

    // MARK: Summaries (shown on collapsed sections)

    private var statusSummary: String {
        if draft.isScript { return draft.script.runningPattern.isEmpty ? "status exit code" : "status says \(draft.script.runningPattern)" }
        switch draft.tracking {
        case .process: return "while its process runs"
        case .port: return draft.port.isEmpty ? "port not set" : "port \(draft.port)"
        case .check: return "check command"
        }
    }

    private var folderSummary: String {
        let dir = (draft.workingDirectory as NSString).abbreviatingWithTildeInPath
        return draft.logFile.isEmpty ? dir : dir + " · log file"
    }

    private var envSummary: String {
        let e = draft.envVars.filter { !$0.key.isEmpty }.count, sv = draft.secretVars.count
        if e == 0 && sv == 0 { return "none" }
        return [e > 0 ? "\(e) variable\(e == 1 ? "" : "s")" : nil, sv > 0 ? "\(sv) secret\(sv == 1 ? "" : "s")" : nil]
            .compactMap { $0 }.joined(separator: ", ")
    }

    private var prereqSummary: String {
        draft.prerequisites.isEmpty ? "none" : "\(draft.prerequisites.count) command\(draft.prerequisites.count == 1 ? "" : "s")"
    }

    private var stopSummary: String {
        if draft.isScript { return "script \(draft.script.stopArgs)" }
        return draft.stopCommand.isEmpty && draft.restartCommand.isEmpty ? "default" : "custom"
    }

    // MARK: Sections

    @ViewBuilder private var statusFields: some View {
        if draft.isScript {
            HStack(spacing: 14) {
                FormField(label: "Start args") {
                    TextField("start", text: $draft.script.startArgs).textFieldStyle(.app)
                }
                FormField(label: "Status args") {
                    TextField("status", text: $draft.script.statusArgs).textFieldStyle(.app)
                }
            }
            FormField(label: "Running when status output contains",
                      hint: "Leave empty to use the status exit code (0 = running).") {
                TextField("RUNNING", text: $draft.script.runningPattern)
                    .textFieldStyle(.app)
            }
        } else {
            FormField(label: "Running while") {
                HStack {
                    Picker(selection: $draft.tracking) {
                        ForEach(ServiceTracking.allCases) { Text($0.rawValue).tag($0) }
                    } label: { EmptyView() }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                    Spacer(minLength: 0)
                }
            }
            switch draft.tracking {
            case .process:
                Text("Running while the process DevDash started is alive.")
                    .font(.caption).foregroundColor(.secondary)
            case .port:
                FormField(label: "Port", hint: "Running while something listens on this port. Also finds it after a restart.") {
                    TextField("8080", text: $draft.port)
                        .textFieldStyle(.app)
                        .frame(maxWidth: 120)
                }
            case .check:
                FormField(label: "Check Command", hint: "Exit code 0 = running.") {
                    TextField("pgrep -f myservice", text: $draft.checkCommand)
                        .textFieldStyle(.app)
                }
            }
        }
    }

    @ViewBuilder private var folderFields: some View {
        FormField(label: "Working Directory") {
            HStack(spacing: 8) {
                TextField("/Users/me/project", text: $draft.workingDirectory)
                    .textFieldStyle(.app)
                Button("Browse") {
                    pick(directory: true, title: "Select Working Directory", start: draft.workingDirectory) {
                        draft.workingDirectory = $0
                    }
                }
            }
        }
        FormField(label: "Log File", hint: "For services that write to a file. Shown in the output while it runs.") {
            HStack(spacing: 8) {
                TextField("/path/to/service.log", text: $draft.logFile)
                    .textFieldStyle(.app)
                Button("Browse") {
                    pick(directory: false, title: "Select Log File", start: draft.logFile) { draft.logFile = $0 }
                }
            }
        }
        FormField(label: "Max Log Lines", hint: "Default 1000. Leave empty for unlimited.") {
            TextField("1000", text: $draft.maxLogLines)
                .textFieldStyle(.app)
                .frame(maxWidth: 100)
        }
    }

    @ViewBuilder private var envFields: some View {
        FormField(label: "Variables", hint: "Your shell's variables are already there. These add to or override them.") {
            VStack(alignment: .leading, spacing: 10) {
                ForEach($draft.envVars) { $envVar in
                    HStack(spacing: 8) {
                        TextField("KEY", text: $envVar.key)
                            .textFieldStyle(.app).font(.system(.body, design: .monospaced))
                            .frame(maxWidth: 200)
                        TextField("value", text: $envVar.value)
                            .textFieldStyle(.app)
                        RemoveRowButton { draft.envVars.removeAll { $0.id == envVar.id } }
                    }
                }
                Button(action: { draft.envVars.append(EnvVar(key: "", value: "")) }) {
                    Label("Add Variable", systemImage: "plus")
                }
                .padding(.top, 2)
            }
        }
        FormField(label: "Secret Variables", hint: "Read from Credentials at each start. Never saved with the service.") {
            SecretVarsEditor(vars: $draft.secretVars)
        }
    }

    @ViewBuilder private var prereqFields: some View {
        Text("Commands run before the service starts, in order.").font(.callout).foregroundColor(.secondary)
        ForEach($draft.prerequisites) { $prereq in
            HStack(spacing: 10) {
                TextField("Command", text: $prereq.command)
                    .textFieldStyle(.app).font(.system(.body, design: .monospaced))
                TextField("0", value: $prereq.delay, format: .number)
                    .textFieldStyle(.app)
                    .frame(width: 64)
                    .tip("Wait this many seconds after it")
                Text("s").foregroundColor(.secondary)
                HStack(spacing: 6) {
                    CheckBox(on: prereq.isRequired, size: 16)
                    Text("Required")
                }
                .contentShape(Rectangle())
                .pointerStyle(.link).onTapGesture { prereq.isRequired.toggle() }
                .tip("Stop the start if this command fails")
                RemoveRowButton { draft.prerequisites.removeAll { $0.id == prereq.id } }
            }
        }
        Button(action: { draft.prerequisites.append(PrerequisiteCommand(command: "", delay: 0, isRequired: false)) }) {
            Label("Add Command", systemImage: "plus")
        }
    }

    @ViewBuilder private var stopFields: some View {
        if draft.isScript {
            FormField(label: "Stop args") {
                TextField("stop", text: $draft.script.stopArgs).textFieldStyle(.app)
            }
        } else {
            FormField(label: "Stop Command", hint: "Defaults to SIGTERM, then SIGKILL, or a kill by port.") {
                TextField("myservice stop", text: $draft.stopCommand)
                    .textFieldStyle(.app)
            }
        }
        FormField(label: "Restart Command", hint: "Defaults to stop + start.") {
            TextField("myservice restart", text: $draft.restartCommand)
                .textFieldStyle(.app)
        }
    }

    /// Pick a script and fill name, folder and (for svc-lib scripts) the log file
    private func chooseScript() {
        pick(directory: false, title: "Select Script", start: draft.script.path) { useScript(path: $0) }
    }

    private func useScript(path: String) {
        let found = ScriptConfig.detect(path: path)
        draft.script = found.script
        // Library scripts run from the folder they were imported from.
        draft.workingDirectory = ScriptLibrary.shared.script(at: path).map { ScriptLibrary.shared.workingDirectory(for: $0) }
            ?? (path as NSString).deletingLastPathComponent
        if draft.name.isEmpty {
            draft.name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        }
        if let log = found.logFile { draft.logFile = log }
    }

    private func pick(directory: Bool, title: String, start: String, onPick: @escaping (String) -> Void) {
        let panel = NSOpenPanel()
        panel.title = title
        panel.canChooseFiles = !directory
        panel.canChooseDirectories = directory
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = directory
        let startPath = start.isEmpty ? NSHomeDirectory() : (directory ? start : (start as NSString).deletingLastPathComponent)
        panel.directoryURL = URL(fileURLWithPath: startPath)
        panel.begin { response in
            if response == .OK, let url = panel.url { onPick(url.path) }
        }
    }
}

// MARK: - Form Helpers

/// A form group that opens on click. Shows a short summary of its values while closed.
struct CollapsibleFormSection<Content: View>: View {
    let title: String
    let icon: String
    let summary: String
    @ViewBuilder let content: () -> Content
    @State private var expanded: Bool

    init(_ title: String, icon: String, summary: String, startExpanded: Bool = false, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.icon = icon
        self.summary = summary
        self.content = content
        _expanded = State(initialValue: startExpanded)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(.easeInOut(duration: 0.15)) { expanded.toggle() } } label: {
                HStack(spacing: 10) {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .foregroundColor(.secondary)
                        .frame(width: 12)
                    Image(systemName: icon).foregroundColor(.secondary).frame(width: 18)
                    Text(title).font(.callout.weight(.medium))
                    Spacer()
                    if !expanded {
                        Text(summary).font(.caption).foregroundColor(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if expanded {
                VStack(alignment: .leading, spacing: 14) { content() }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 14)
                    .padding(.leading, 22)
            }
        }
    }
}

struct FormSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline)
            Divider()
            content()
        }
    }
}

struct FormField<Content: View>: View {
    let label: String
    var hint: String? = nil
    var width: CGFloat? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.callout)
                .foregroundColor(.secondary)
            content()
            if let hint {
                Text(hint)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .frame(maxWidth: width ?? .infinity, alignment: .leading)
    }
}
