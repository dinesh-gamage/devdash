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

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                FormField(label: "Name") {
                    TextField("My Service", text: $draft.name)
                        .textFieldStyle(.roundedBorder)
                }
                Picker("Type", selection: $draft.isScript) {
                    Text("Command").tag(false)
                    Text("Script").tag(true)
                }
                .pickerStyle(.segmented)

                if draft.isScript {
                    FormField(label: "Script", hint: scriptHint) { scriptChooser }
                    if let importError { Text(importError).font(.caption).foregroundColor(.red) }
                } else {
                    FormField(label: "Command", hint: "sudo works. DevDash shows a password popup.") {
                        TextField("/usr/bin/myservice start", text: $draft.command)
                            .textFieldStyle(.roundedBorder)
                    }
                }

                VStack(spacing: 0) {
                    CollapsibleFormSection("Running status", icon: "circle.dashed", summary: statusSummary,
                                           startExpanded: !draft.isScript && draft.tracking != .process) { statusFields }
                    Divider()
                    CollapsibleFormSection("Folder and logs", icon: "folder", summary: folderSummary) { folderFields }
                    Divider()
                    CollapsibleFormSection("Environment", icon: "key", summary: envSummary) { envFields }
                    Divider()
                    CollapsibleFormSection("Before start", icon: "list.bullet", summary: prereqSummary) { prereqFields }
                    Divider()
                    CollapsibleFormSection("Stop and restart", icon: "stop.circle", summary: stopSummary) { stopFields }
                }
                .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08)))
                .padding(.top, 6)
            }
            .padding(20)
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
        HStack(spacing: 8) {
            Picker("", selection: Binding(
                get: { libraryScript?.url.path ?? (draft.script.path.isEmpty ? "" : "linked") },
                set: { path in if !path.isEmpty, path != "linked" { useScript(path: path) } }
            )) {
                Text("Choose a script").tag("")
                if libraryScript == nil && !draft.script.path.isEmpty {
                    Text("\((draft.script.path as NSString).lastPathComponent) (linked)").tag("linked")
                }
                ForEach(library.all) { Text($0.name).tag($0.url.path) }
            }
            .labelsHidden()
            Button("Import…") { importScript() }
                .buttonStyle(.bordered)
                .help("Copy a script file into the Scripts tab and use it")
            Button("Link File…") { chooseScript() }
                .buttonStyle(.bordered)
                .help("Use a script file where it is, without copying it")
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
            HStack(spacing: 12) {
                FormField(label: "Start args") {
                    TextField("start", text: $draft.script.startArgs).textFieldStyle(.roundedBorder)
                }
                FormField(label: "Status args") {
                    TextField("status", text: $draft.script.statusArgs).textFieldStyle(.roundedBorder)
                }
            }
            FormField(label: "Running when status output contains",
                      hint: "Leave empty to use the status exit code (0 = running).") {
                TextField("RUNNING", text: $draft.script.runningPattern)
                    .textFieldStyle(.roundedBorder)
            }
        } else {
            Picker("Running while", selection: $draft.tracking) {
                ForEach(ServiceTracking.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            switch draft.tracking {
            case .process:
                Text("Running while the process DevDash started is alive.")
                    .font(.caption).foregroundColor(.secondary)
            case .port:
                FormField(label: "Port", hint: "Running while something listens on this port. Also finds it after a restart.") {
                    TextField("8080", text: $draft.port)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 120)
                }
            case .check:
                FormField(label: "Check Command", hint: "Exit code 0 = running.") {
                    TextField("pgrep -f myservice", text: $draft.checkCommand)
                        .textFieldStyle(.roundedBorder)
                }
            }
        }
    }

    @ViewBuilder private var folderFields: some View {
        FormField(label: "Working Directory") {
            HStack(spacing: 8) {
                TextField("/Users/me/project", text: $draft.workingDirectory)
                    .textFieldStyle(.roundedBorder)
                Button("Browse...") {
                    pick(directory: true, title: "Select Working Directory", start: draft.workingDirectory) {
                        draft.workingDirectory = $0
                    }
                }
                .buttonStyle(.bordered)
            }
        }
        FormField(label: "Log File", hint: "For services that write to a file. Shown in the output while it runs.") {
            HStack(spacing: 8) {
                TextField("/path/to/service.log", text: $draft.logFile)
                    .textFieldStyle(.roundedBorder)
                Button("Browse...") {
                    pick(directory: false, title: "Select Log File", start: draft.logFile) { draft.logFile = $0 }
                }
                .buttonStyle(.bordered)
            }
        }
        FormField(label: "Max Log Lines", hint: "Default 1000. Leave empty for unlimited.") {
            TextField("1000", text: $draft.maxLogLines)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 100)
        }
    }

    @ViewBuilder private var envFields: some View {
        FormField(label: "Variables", hint: "Your shell's variables are already there. These add to or override them.") {
            VStack(alignment: .leading, spacing: 6) {
                ForEach($draft.envVars) { $envVar in
                    HStack(spacing: 8) {
                        TextField("KEY", text: $envVar.key)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 160)
                        TextField("value", text: $envVar.value)
                            .textFieldStyle(.roundedBorder)
                        Button(action: { draft.envVars.removeAll { $0.id == envVar.id } }) {
                            Image(systemName: "minus.circle.fill").foregroundColor(.red)
                        }
                        .buttonStyle(.plain)
                    }
                }
                Button(action: { draft.envVars.append(EnvVar(key: "", value: "")) }) {
                    Label("Add Variable", systemImage: "plus.circle").font(.callout)
                }
                .buttonStyle(.plain)
                .foregroundColor(.accentColor)
            }
        }
        FormField(label: "Secret Variables", hint: "Read from Credentials at each start. Never saved with the service.") {
            SecretVarsEditor(vars: $draft.secretVars)
        }
    }

    @ViewBuilder private var prereqFields: some View {
        Text("Commands run before the service starts.").font(.caption).foregroundColor(.secondary)
        ForEach($draft.prerequisites) { $prereq in
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    TextField("Command", text: $prereq.command)
                        .textFieldStyle(.roundedBorder)
                    Button(action: { draft.prerequisites.removeAll { $0.id == prereq.id } }) {
                        Image(systemName: "minus.circle.fill").foregroundColor(.red)
                    }
                    .buttonStyle(.plain)
                }
                HStack(spacing: 16) {
                    HStack(spacing: 6) {
                        Text("Delay (s)").font(.caption).foregroundColor(.secondary)
                        TextField("0", value: $prereq.delay, format: .number)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 56)
                    }
                    Toggle("Required", isOn: $prereq.isRequired)
                        .toggleStyle(.checkbox)
                        .font(.callout)
                }
            }
            .padding(10)
            .background(Color.primary.opacity(0.04))
            .cornerRadius(8)
        }
        Button(action: { draft.prerequisites.append(PrerequisiteCommand(command: "", delay: 0, isRequired: false)) }) {
            Label("Add Command", systemImage: "plus.circle").font(.callout)
        }
        .buttonStyle(.plain)
        .foregroundColor(.accentColor)
    }

    @ViewBuilder private var stopFields: some View {
        if draft.isScript {
            FormField(label: "Stop args") {
                TextField("stop", text: $draft.script.stopArgs).textFieldStyle(.roundedBorder)
            }
        } else {
            FormField(label: "Stop Command", hint: "Defaults to SIGTERM, then SIGKILL, or a kill by port.") {
                TextField("myservice stop", text: $draft.stopCommand)
                    .textFieldStyle(.roundedBorder)
            }
        }
        FormField(label: "Restart Command", hint: "Defaults to stop + start.") {
            TextField("myservice restart", text: $draft.restartCommand)
                .textFieldStyle(.roundedBorder)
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
