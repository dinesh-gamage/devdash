//
//  RepositoryViews.swift
//  DevDash
//
//  Repository detail (notes, branches, folder), the add/edit sheet and the scan folders sheet.
//

import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct RepositoryDetailView: View {
    let repo: Repository
    @ObservedObject private var state = RepositoriesState.shared
    @State private var tab = RepoTab.overview
    @State private var status: GitStatus?
    @State private var confirmTrash = false

    private var manager: RepositoryManager { state.manager }

    enum RepoTab: String, CaseIterable, Identifiable {
        case overview = "Overview", changes = "Changes", branches = "Branches", graph = "Graph", storage = "Storage"
        var id: String { rawValue }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                header
                if repo.isCloned {
                    Picker("", selection: $tab) {
                        ForEach(RepoTab.allCases) { t in
                            let n = (status?.changed ?? 0) + (status?.untracked ?? 0)
                            Text(t == .changes && n > 0 ? "Changes (\(n))" : t.rawValue).tag(t)
                        }
                    }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 20)
            .padding(.bottom, 12)
            Divider()
            switch repo.isCloned ? tab : .overview {
            case .overview: overview
            case .changes: RepoChangesView(repo: repo)
            case .branches: RepoBranchesView(repo: repo)
            case .graph: RepoGraphView(repo: repo)
            case .storage: RepoStorageView(repo: repo)
            }
        }
        .task(id: tab) { if repo.isCloned, let p = repo.path { status = await GitService.status(p) } }
        .alert("Move the folder to the Trash?", isPresented: $confirmTrash) {
            Button("Cancel", role: .cancel) {}
            Button("Move to Trash", role: .destructive) {
                do { try manager.trashFolder(of: repo) } catch {
                    state.alertQueue.enqueue(title: "Couldn't Move to Trash", message: error.localizedDescription)
                }
            }
        } message: {
            Text("\(repo.path ?? "") goes to the Trash, including uncommitted changes and unpushed branches. The entry stays in the list so you can clone it again.")
        }
    }

    private var overview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 8) {
                    infoRow("link", repo.origin.isEmpty ? "No origin" : repo.origin, copyable: !repo.origin.isEmpty)
                    infoRow("folder", repo.path ?? "No local folder", copyable: repo.path != nil)
                    if let status { statusRow(status) }
                    if repo.isCloned { workspaceRow }
                }
                notes
                envSection
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Branch, ahead/behind, uncommitted changes, stashes.
    private func statusRow(_ s: GitStatus) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.triangle.branch").foregroundColor(.secondary).frame(width: 18)
            Text(s.detached ? "Detached HEAD" : s.branch).font(.system(.callout, design: .monospaced))
            if let up = s.upstream {
                Text("→ \(up)").font(.callout).foregroundColor(.secondary)
                if s.ahead > 0 { Badge("↑\(s.ahead) to push", variant: .primary) }
                if s.behind > 0 { Badge("↓\(s.behind) to pull", variant: .warning) }
            } else if !s.detached {
                Badge("no upstream", variant: .secondary)
            }
            if s.changed + s.untracked > 0 {
                Button { tab = .changes } label: {
                    HStack(spacing: 4) {
                        if s.changed > 0 { Badge("\(s.changed) changed", variant: .warning) }
                        if s.untracked > 0 { Badge("\(s.untracked) new", variant: .secondary) }
                        Text("View").font(.caption)
                    }
                }
                .buttonStyle(.link)
                .help("See the changes")
            }
            if s.stashes > 0 { Badge("\(s.stashes) stash\(s.stashes == 1 ? "" : "es")", variant: .secondary) }
            if s.changed == 0 && s.untracked == 0 { Text("clean").font(.caption).foregroundColor(.secondary) }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.triangle.branch").font(.title2).foregroundColor(repo.isCloned ? .cyan : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(repo.name).font(AppTheme.h1)
                Text(repo.isCloned ? "Cloned" : "Not cloned").font(.callout).foregroundColor(.secondary)
            }
            Spacer()
            if repo.isCloned, let path = repo.path {
                VariantButton(icon: "chevron.left.forwardslash.chevron.right", variant: .primary,
                              tooltip: repo.workspace.map { "Open \(($0 as NSString).lastPathComponent) in VS Code" } ?? "Open in VS Code") {
                    openInVSCode([VSCode.target(for: repo) ?? path])
                }
                VariantButton(icon: "terminal", variant: .primary, tooltip: "Open in Terminal") { terminal("cd \(ShellCommand.quote(path))") }
                VariantButton(icon: "folder", variant: .primary, tooltip: "Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                }
            } else if !repo.origin.isEmpty {
                VariantButton("Clone…", icon: "square.and.arrow.down", variant: .primary) { cloneInto() }
            }
            VariantButton(icon: "pencil", variant: .primary, tooltip: "Edit") { state.editing = repo }
            if repo.isCloned {
                VariantButton(icon: "trash", variant: .danger, tooltip: "Move local folder to Trash") { confirmTrash = true }
            }
        }
    }

    /// The linked .code-workspace, or workspaces found for this repo to link.
    private var workspaceRow: some View {
        let found = VSCode.workspaces(for: repo).filter { $0 != repo.workspace }
        return HStack(spacing: 8) {
            Image(systemName: "rectangle.3.group").foregroundColor(.secondary).frame(width: 18)
            if let w = repo.workspace {
                Text(w).font(.system(.callout, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                if !FileManager.default.fileExists(atPath: w) { Badge("missing", variant: .danger) }
            } else {
                Text("No VS Code workspace linked").font(.callout).foregroundColor(.secondary)
            }
            Menu {
                if let w = repo.workspace {
                    Button("Open Workspace") { openInVSCode([w]) }
                    if let p = repo.path { Button("Open Folder Instead") { openInVSCode([p]) } }
                    Divider()
                }
                if !found.isEmpty {
                    Section("Found") {
                        ForEach(found, id: \.self) { f in Button("Link \((f as NSString).lastPathComponent)") { setWorkspace(f) } }
                    }
                }
                Button("Choose Workspace File…") { chooseWorkspace() }
                if repo.workspace != nil { Button("Unlink") { setWorkspace(nil) } }
            } label: {
                Text(repo.workspace == nil ? (found.isEmpty ? "Link…" : "Link (\(found.count) found)") : "Change")
            }
            .menuStyle(.borderlessButton).fixedSize()
        }
    }

    private func setWorkspace(_ path: String?) {
        var r = repo
        r.workspace = path
        manager.upsert(r)
    }

    private func chooseWorkspace() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.init(filenameExtension: "code-workspace") ?? .json]
        panel.directoryURL = repo.path.map { URL(fileURLWithPath: ($0 as NSString).deletingLastPathComponent) }
        panel.message = "Choose the VS Code workspace for \(repo.name)"
        if panel.runModal() == .OK, let url = panel.url { setWorkspace(url.path) }
    }

    private func openInVSCode(_ paths: [String]) {
        if !VSCode.open(paths) { state.alertQueue.enqueue(title: "VS Code Not Found", message: "Install Visual Studio Code to open repositories from here.") }
    }

    private func infoRow(_ icon: String, _ text: String, copyable: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundColor(.secondary).frame(width: 18)
            Text(text).font(.system(.callout, design: .monospaced)).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
            if copyable {
                Button { copyToPasteboard(text) } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.plain).foregroundColor(.secondary).help("Copy")
            }
        }
    }

    // MARK: Notes

    private var notes: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Instructions").font(AppTheme.h3)
            noteBlock("Clone", repo.cloneCommand, run: repo.origin.isEmpty ? nil : { cloneInto() })
            stepBlock("Setup", text: repo.instructions.setup, script: repo.instructions.setupScript)
            stepBlock("Run", text: repo.instructions.run, script: repo.instructions.runScript)
        }
    }

    /// Setup or Run: a linked library script (preferred) or the text notes.
    @ViewBuilder
    private func stepBlock(_ title: String, text: String, script name: String?) -> some View {
        if let name {
            let lib = ScriptLibrary.shared
            if let script = lib.script(named: name) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(title).font(.callout.weight(.medium))
                        Badge(name, icon: "terminal", variant: .secondary)
                        Spacer()
                        Button { openInScripts(script) } label: { Image(systemName: "arrow.up.forward.square") }
                            .buttonStyle(.plain).foregroundColor(.secondary).help("Open in Service Manager › Scripts")
                        if repo.isCloned, let dir = repo.path {
                            Button { runScript(script, in: dir) } label: { Image(systemName: "play.fill") }
                                .buttonStyle(.plain).foregroundColor(.accentColor).help("Run in Terminal, in the repository folder")
                        }
                    }
                    codeBox(lib.text(of: script), placeholder: false, maxLines: 14)
                }
            } else {
                noteBlock(title, "", run: nil, missing: "Linked script '\(name)' is not in Scripts any more. Edit to pick another.")
            }
        } else {
            noteBlock(title, text, run: nil, inRepo: true) {
                Button { makeScript(title: title, text: text) } label: { Image(systemName: "terminal") }
                    .buttonStyle(.plain).foregroundColor(.secondary).help("Save as a script in Scripts and link it")
            }
        }
    }

    @ViewBuilder
    private func noteBlock<Extra: View>(_ title: String, _ text: String, run: (() -> Void)?, inRepo: Bool = false,
                                        missing: String? = nil, @ViewBuilder extra: () -> Extra = { EmptyView() }) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.callout.weight(.medium))
                Spacer()
                if !text.isEmpty {
                    extra()
                    Button { copyToPasteboard(text) } label: { Image(systemName: "doc.on.doc") }
                        .buttonStyle(.plain).foregroundColor(.secondary).help("Copy")
                    if let run {
                        Button(action: run) { Image(systemName: "play.fill") }.buttonStyle(.plain).foregroundColor(.accentColor)
                            .help("Run in Terminal")
                    } else if inRepo, repo.isCloned, let dir = repo.path {
                        Button { terminalInRepo("cd \(ShellCommand.quote(dir))\n\(text)") } label: { Image(systemName: "play.fill") }
                            .buttonStyle(.plain).foregroundColor(.accentColor).help("Run in Terminal, in the repository folder")
                    }
                }
            }
            codeBox(text.isEmpty ? (missing ?? "Not set. Add it with Edit.") : text, placeholder: text.isEmpty)
        }
    }

    /// Read-only code. `maxLines` cuts long scripts; the full text is in Scripts.
    private func codeBox(_ text: String, placeholder: Bool, maxLines: Int? = nil) -> some View {
        Text(text)
            .font(.system(.callout, design: .monospaced))
            .foregroundColor(placeholder ? .secondary : .primary)
            .lineLimit(maxLines)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
    }

    private func runScript(_ s: LibraryScript, in dir: String) {
        terminalInRepo("cd \(ShellCommand.quote(dir)) && DEVDASH_SCRIPTS=\(ShellCommand.quote(ScriptLibrary.folderURL.path)) bash \(ShellCommand.quote(s.url.path))")
    }

    private func openInScripts(_ s: LibraryScript) {
        ServiceManagerState.shared.sidebarTab = .scripts
        ScriptsState.shared.selected = s
        HotKeys.open(module: "service-manager")
    }

    /// Turns the text notes into a library script named <repo>-<step> and links it.
    private func makeScript(title: String, text: String) {
        do {
            let s = try ScriptLibrary.shared.create(name: "\(repo.name)-\(title.lowercased())", text: text,
                                                    description: "\(title) for \(repo.name). Runs in the repository folder.")
            var r = repo
            if title == "Setup" { r.instructions.setupScript = s.name } else { r.instructions.runScript = s.name }
            manager.upsert(r)
            state.toastQueue.enqueue(message: "Saved as script '\(s.name)'")
        } catch {
            state.alertQueue.enqueue(title: "Couldn't Create Script", message: error.localizedDescription)
        }
    }

    // MARK: Environment

    @State private var showingEnv = false

    private var envSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Environment").font(AppTheme.h3)
                Spacer()
                if !repo.env.isEmpty || !repo.secretEnv.isEmpty {
                    VariantButton(icon: "doc.plaintext", variant: .secondary, tooltip: "View as .env, or save a .env file") { showingEnv = true }
                }
            }
            if repo.env.isEmpty && repo.secretEnv.isEmpty {
                Text("No variables. Add them with Edit. Setup and Run get them in Terminal.")
                    .font(.callout).foregroundColor(.secondary)
            }
            ForEach(repo.env.keys.sorted(), id: \.self) { k in
                HStack(spacing: 8) {
                    Text(k).font(.system(.callout, design: .monospaced))
                    Text(repo.env[k]!).font(.system(.callout, design: .monospaced)).foregroundColor(.secondary)
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
            }
            ForEach(repo.secretEnv.keys.sorted(), id: \.self) { k in
                HStack(spacing: 8) {
                    Text(k).font(.system(.callout, design: .monospaced))
                    Label(repo.secretEnv[k]!.label, systemImage: "key.fill").font(.callout).foregroundColor(.secondary)
                }
            }
        }
        .sheet(isPresented: $showingEnv) { EnvFileSheet(repo: repo) }
    }

    // MARK: Terminal

    /// Setup / run: loads the repository's variables first. Missing secrets are reported, the rest still runs.
    private func terminalInRepo(_ cmd: String) {
        let missing = manager.environment(for: repo).missing
        if !missing.isEmpty {
            state.alertQueue.enqueue(title: "Some Secrets Are Missing", message: "Not found in Credentials: \(missing.joined(separator: ", ")). Running without them.")
        }
        do { terminal(try manager.terminalCommand(cmd, for: repo)) } catch {
            state.alertQueue.enqueue(title: "Couldn't Run", message: error.localizedDescription)
        }
    }

    private func terminal(_ cmd: String) {
        do { try TerminalLauncher.open(command: cmd) } catch {
            state.alertQueue.enqueue(title: "Couldn't Open Terminal", message: error.localizedDescription)
        }
    }

    /// Asks for the parent folder, then runs the clone command there in Terminal. A later scan picks up the new folder.
    private func cloneInto() {
        let panel = NSOpenPanel()
        panel.title = "Clone \(repo.name) into"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: manager.roots.first ?? NSHomeDirectory())
        guard panel.runModal() == .OK, let dir = panel.url?.path else { return }
        var r = repo
        r.path = (dir as NSString).appendingPathComponent(Repository.originKey(repo.origin).components(separatedBy: "/").last ?? repo.name)
        manager.upsert(r)
        terminal("cd \(ShellCommand.quote(dir)) && \(repo.cloneCommand)")
    }
}

// MARK: - Editor

struct RepositoryEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var repo: Repository
    @State private var path = ""
    @State private var envVars: [EnvVar] = []
    @State private var secretVars: [SecretVar] = []

    var body: some View {
        ScrollView { form }.frame(width: 600).frame(minHeight: 520, idealHeight: 720)
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(RepositoriesState.shared.manager.repo(repo.id) == nil ? "Add Repository" : "Edit Repository").font(.headline)
            FormField(label: "Name") { TextField("my-service", text: $repo.name).textFieldStyle(.roundedBorder) }
            FormField(label: "Origin") { TextField("git@github.com:org/repo.git", text: $repo.origin).textFieldStyle(.roundedBorder) }
            FormField(label: "Local folder", hint: "Empty if not cloned. A scan fills it in.") {
                HStack {
                    TextField("~/eutech/repos/repo", text: $path).textFieldStyle(.roundedBorder)
                    Button("Browse…") {
                        let p = NSOpenPanel()
                        p.canChooseFiles = false
                        p.canChooseDirectories = true
                        if p.runModal() == .OK, let u = p.url { path = u.path }
                    }
                }
            }
            FormField(label: "Clone", hint: "Empty = git clone <origin>.") { codeField($repo.instructions.clone, height: 40) }
            stepField("Setup", text: $repo.instructions.setup, script: $repo.instructions.setupScript)
            stepField("Run", text: $repo.instructions.run, script: $repo.instructions.runScript)
            FormField(label: "Variables", hint: "Plain values for setup and run.") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach($envVars) { $v in
                        HStack(spacing: 8) {
                            TextField("KEY", text: $v.key).textFieldStyle(.roundedBorder).frame(maxWidth: 160)
                            TextField("value", text: $v.value).textFieldStyle(.roundedBorder)
                            Button { envVars.removeAll { $0.id == v.id } } label: { Image(systemName: "minus.circle.fill").foregroundColor(.red) }
                                .buttonStyle(.plain)
                        }
                    }
                    Button { envVars.append(EnvVar(key: "", value: "")) } label: { Label("Add Variable", systemImage: "plus.circle").font(.callout) }
                        .buttonStyle(.plain).foregroundColor(.accentColor)
                }
            }
            FormField(label: "Secret Variables", hint: "Passwords and tokens stay in Credentials. Read when used.") {
                SecretVarsEditor(vars: $secretVars)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    let p = (path.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath
                    repo.path = p.isEmpty ? nil : p
                    repo.name = repo.name.trimmingCharacters(in: .whitespaces)
                    repo.env = Dictionary(envVars.filter { !$0.key.isEmpty }.map { ($0.key, $0.value) }) { _, b in b }
                    repo.secretEnv = Dictionary(secretVars.filter { !$0.name.isEmpty && !$0.ref.title.isEmpty }.map { ($0.name, $0.ref) }) { _, b in b }
                    RepositoriesState.shared.manager.upsert(repo)
                    RepositoriesState.shared.selectedID = repo.id
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(repo.name.trimmingCharacters(in: .whitespaces).isEmpty || (repo.origin.isEmpty && path.isEmpty))
            }
        }
        .padding(20)
        .frame(width: 600)
        .onAppear {
            path = repo.path ?? ""
            envVars = repo.env.keys.sorted().map { EnvVar(key: $0, value: repo.env[$0]!) }
            secretVars = repo.secretEnv.keys.sorted().map { SecretVar(name: $0, ref: repo.secretEnv[$0]!) }
        }
    }

    /// Text, or a script from Service Manager › Scripts. Both run in the local folder.
    private func stepField(_ title: String, text: Binding<String>, script: Binding<String?>) -> some View {
        FormField(label: title, hint: "Runs in the local folder.") {
            VStack(alignment: .leading, spacing: 6) {
                Picker("", selection: script) {
                    Text("Text below").tag(String?.none)
                    ForEach(ScriptLibrary.shared.all) { Text("Script: \($0.name)").tag(Optional($0.name)) }
                }
                .labelsHidden()
                .frame(maxWidth: 320)
                if script.wrappedValue == nil { codeField(text, height: 80) }
            }
        }
    }

    private func codeField(_ text: Binding<String>, height: CGFloat) -> some View {
        CodeEditor(text: text)
            .frame(height: height)
            .background(Color(NSColor.textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.15)))
    }
}

// MARK: - Scan folders

struct ScanRootsEditor: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var state = RepositoriesState.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Folders to scan").font(.headline)
            Text("Scan looks for git folders inside these, up to 20 levels deep. It skips hidden folders, node_modules and links.")
                .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(Array(state.manager.roots.enumerated()), id: \.offset) { i, root in
                HStack {
                    Text(root).font(.system(.callout, design: .monospaced))
                    Spacer()
                    Button { state.manager.roots.remove(at: i) } label: { Image(systemName: "minus.circle.fill").foregroundColor(.red) }
                        .buttonStyle(.plain)
                }
            }
            Button {
                let p = NSOpenPanel()
                p.canChooseFiles = false
                p.canChooseDirectories = true
                p.allowsMultipleSelection = true
                if p.runModal() == .OK { state.manager.roots += p.urls.map(\.path).filter { !state.manager.roots.contains($0) } }
            } label: { Label("Add Folder", systemImage: "plus.circle") }
            .buttonStyle(.plain).foregroundColor(.accentColor)
            HStack {
                Spacer()
                Button("Scan Now") { dismiss(); state.scan() }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}

// MARK: - .env view / save

/// The repository's variables as a .env file. Secrets stay hidden until Reveal.
struct EnvFileSheet: View {
    @Environment(\.dismiss) private var dismiss
    let repo: Repository
    @State private var reveal = false
    @State private var note: String?

    private var manager: RepositoryManager { RepositoriesState.shared.manager }

    var body: some View {
        let env = manager.environment(for: repo)
        let text = RepositoryManager.dotenv(env.values, mask: reveal ? [] : Set(repo.secretEnv.keys))
        VStack(alignment: .leading, spacing: 12) {
            Text(".env for \(repo.name)").font(.headline)
            Text(text)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
            if !env.missing.isEmpty {
                Text("Not found in Credentials: \(env.missing.joined(separator: ", "))").font(.caption).foregroundColor(.orange)
            }
            if let note { Text(note).font(.caption).foregroundColor(.secondary) }
            HStack {
                Toggle("Reveal secrets", isOn: $reveal).toggleStyle(.checkbox).disabled(repo.secretEnv.isEmpty)
                Spacer()
                Button("Copy") { copyToPasteboard(RepositoryManager.dotenv(env.values, mask: reveal ? [] : Set(repo.secretEnv.keys))) }
                Button("Save .env…") { Task { await save(env.values) } }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560)
    }

    /// Writes the real values (0600). Warns when the file would not be ignored by git.
    private func save(_ values: [String: String]) async {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = ".env"
        panel.showsHiddenFiles = true
        if let p = repo.path { panel.directoryURL = URL(fileURLWithPath: p) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if let p = repo.path, url.path.hasPrefix(p + "/") {
            let rel = String(url.path.dropFirst(p.count + 1))
            if await manager.isEnvIgnored(repo, file: rel) == false {
                let a = NSAlert()
                a.messageText = "\(rel) is not in .gitignore"
                a.informativeText = "git could commit it, secrets included. Save anyway?"
                a.addButton(withTitle: "Cancel")
                a.addButton(withTitle: "Save Anyway")
                guard a.runModal() == .alertSecondButtonReturn else { return }
            }
        }
        FileManager.default.createFile(atPath: url.path, contents: Data(RepositoryManager.dotenv(values).utf8), attributes: [.posixPermissions: 0o600])
        note = "Saved \(url.path) (only you can read it)."
    }
}
