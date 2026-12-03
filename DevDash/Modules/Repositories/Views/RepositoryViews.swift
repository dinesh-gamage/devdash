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
    @State private var last: GitService.LastCommit?
    @State private var remotes: [GitRemote] = []
    @State private var fetching: String?
    @State private var showAddRemote = false
    @State private var removeRemote: GitRemote?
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
        .task(id: tab) { await refresh() }
        .onChange(of: state.openTab) { _, t in
            if let t, let next = RepoTab(rawValue: t) { tab = next; state.openTab = nil }
        }
        .sheet(isPresented: $showAddRemote) { AddRemoteSheet(path: repo.path ?? "") { Task { await refresh() } } }
        .alert(item: $removeRemote) { r in
            Alert(title: Text("Remove remote '\(r.name)'?"), message: Text("Only this clone forgets it. Nothing changes on the server."),
                  primaryButton: .destructive(Text("Remove")) {
                      Task {
                          do { _ = try await GitService.check(repo.path ?? "", ["remote", "remove", r.name]) } catch {
                              state.alertQueue.enqueue(title: "Couldn't Remove Remote", message: error.localizedDescription)
                          }
                          await refresh()
                      }
                  }, secondaryButton: .cancel())
        }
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

    private func refresh() async {
        guard repo.isCloned, let p = repo.path else { return }
        status = await GitService.status(p)
        last = await GitService.lastCommit(p)
        remotes = await GitService.remotes(p)
    }

    private var overview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if repo.isCloned { actionBar }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 380), spacing: 16, alignment: .top)], alignment: .leading, spacing: 16) {
                    if repo.isCloned, let status { statusCard(status) }
                    if repo.isCloned { remotesCard }
                    locationCard
                    if repo.isCloned { workspaceCard }
                }
                notes
                envSection
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Cards

    private func card<Content: View, Trailing: View>(_ title: String, _ icon: String, @ViewBuilder trailing: () -> Trailing,
                                                      @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: icon).foregroundColor(.secondary)
                Text(title).font(.callout.weight(.semibold))
                Spacer()
                trailing()
            }
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
    }

    private func card<Content: View>(_ title: String, _ icon: String, @ViewBuilder _ content: () -> Content) -> some View {
        card(title, icon, trailing: { EmptyView() }, content)
    }

    /// Open in VS Code / Finder / Terminal, and copy.
    private var actionBar: some View {
        let path = repo.path ?? ""
        return HStack(spacing: 8) {
            Button { openInVSCode([VSCode.target(for: repo) ?? path]) } label: {
                Label(repo.workspace.map { "VS Code (\((($0 as NSString).lastPathComponent as NSString).deletingPathExtension))" } ?? "VS Code",
                      systemImage: "chevron.left.forwardslash.chevron.right")
            }
            .help(repo.workspace == nil ? "Open the folder in VS Code" : "Open the linked workspace in VS Code")
            Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) } label: { Label("Finder", systemImage: "folder") }
            Button { terminal("cd \(ShellCommand.quote(path))") } label: { Label("Terminal", systemImage: "terminal") }
            Menu {
                Button("Folder Path") { copyToPasteboard(path) }
                Button("cd Command") { copyToPasteboard("cd \(ShellCommand.quote(path))") }
                if !repo.origin.isEmpty {
                    Button("Origin URL") { copyToPasteboard(repo.origin) }
                    Button("Clone Command") { copyToPasteboard(repo.cloneCommand) }
                }
                if let b = status?.branch, !b.isEmpty { Button("Branch Name (\(b))") { copyToPasteboard(b) } }
                if let h = last?.hash { Button("Last Commit Hash (\(h))") { copyToPasteboard(h) } }
            } label: { Label("Copy", systemImage: "doc.on.doc") }
            .fixedSize()
        }
        .controlSize(.large)
    }

    private func statusCard(_ s: GitStatus) -> some View {
        card("Status", "arrow.triangle.branch") {
            HStack(spacing: 6) {
                Text(s.detached ? "Detached HEAD" : s.branch).font(.system(.body, design: .monospaced).weight(.medium)).lineLimit(1)
                SmallAction("Copy", "doc.on.doc") { copyToPasteboard(s.branch) }
            }
            if !s.detached && !remotes.isEmpty {
                HStack(spacing: 8) {
                    Button { Task { await sync("Pulling…") { _ = try await GitService.pull(repo.path ?? "") } } } label: { Label("Pull", systemImage: "arrow.down") }
                        .help("Fast-forward only, never a merge commit")
                    Button { Task { await sync("Pushing…") { try await GitService.push(repo.path ?? "") } } } label: { Label("Push", systemImage: "arrow.up") }
                        .help(s.upstream == nil ? "Push to origin and set the upstream" : "Push to \(s.upstream!)")
                    if let fetching { ProgressView().controlSize(.small); Text(fetching).font(.caption).foregroundColor(.secondary) }
                }
                .disabled(fetching != nil)
            }
            if let up = s.upstream {
                HStack(spacing: 6) {
                    Text("Follows \(up)").font(.callout).foregroundColor(.secondary)
                    if s.ahead == 0 && s.behind == 0 { Text("· in sync").font(.callout).foregroundColor(.secondary) }
                    if s.ahead > 0 { Badge("\(s.ahead) to push", variant: .primary) }
                    if s.behind > 0 { Badge("\(s.behind) to pull", variant: .warning) }
                }
            } else if !s.detached {
                Text("Not pushed to a remote yet").font(.callout).foregroundColor(.secondary)
            }
            HStack(spacing: 6) {
                if s.changed + s.untracked == 0 {
                    Label("No uncommitted changes", systemImage: "checkmark.circle").font(.callout).foregroundColor(.secondary)
                } else {
                    if s.changed > 0 { Badge("\(s.changed) changed", variant: .warning) }
                    if s.untracked > 0 { Badge("\(s.untracked) new", variant: .secondary) }
                    Button("View Changes") { tab = .changes }.buttonStyle(.link)
                }
                if s.stashes > 0 { Badge("\(s.stashes) stash\(s.stashes == 1 ? "" : "es")", variant: .secondary) }
            }
            if let last {
                Divider()
                VStack(alignment: .leading, spacing: 2) {
                    Text(last.subject).font(.callout).lineLimit(2)
                    Text("\(last.author) · \(last.date.formatted(.relative(presentation: .named))) · \(last.hash)")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
        }
    }

    private var remotesCard: some View {
        card("Remotes", "network", trailing: {
            if let fetching { ProgressView().controlSize(.small); Text(fetching).font(.caption).foregroundColor(.secondary) }
            SmallAction("Add Remote", "plus") { showAddRemote = true }
        }) {
            if remotes.isEmpty { Text("None. This repository is local only.").font(.callout).foregroundColor(.secondary) }
            ForEach(remotes) { r in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 2) {
                        Text(r.name).font(.callout.weight(.semibold))
                        if VPN.needsVPN(r.fetchURL) {
                            Badge("VPN", icon: "lock.shield", variant: .secondary).padding(.leading, 6)
                                .help("Behind the VPN. DevDash starts \(VPN.service?.name ?? "the VPN service") before fetch, pull and push.")
                        }
                        Spacer()
                    }
                    Text(r.fetchURL).font(.system(.caption, design: .monospaced)).foregroundColor(.secondary)
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    if r.pushURL != r.fetchURL {
                        Text("push: \(r.pushURL)").font(.system(.caption, design: .monospaced)).foregroundColor(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    HStack(spacing: 6) {
                        SmallAction("Fetch", "arrow.down.circle", disabled: fetching != nil) { Task { await fetch(r.name) } }
                        SmallAction("Copy URL", "doc.on.doc") { copyToPasteboard(r.fetchURL) }
                        if let web = r.webURL { SmallAction("Open in Browser", "safari") { NSWorkspace.shared.open(web) } }
                        SmallAction("Remove", "trash", role: .destructive) { removeRemote = r }
                    }
                    .padding(.top, 4)
                }
            }
        }
    }

    private var locationCard: some View {
        card("Location", "mappin.and.ellipse") {
            copyRow("Folder", repo.path ?? "Not cloned", copy: repo.path)
            copyRow("Origin", repo.origin.isEmpty ? "None" : repo.origin, copy: repo.origin.isEmpty ? nil : repo.origin)
            if !repo.isCloned && !repo.origin.isEmpty {
                VariantButton("Clone…", icon: "square.and.arrow.down", variant: .primary) { cloneInto() }
            }
        }
    }

    private func copyRow(_ label: String, _ text: String, copy: String?) -> some View {
        HStack(spacing: 8) {
            Text(label).font(.caption).foregroundColor(.secondary).frame(width: 48, alignment: .leading)
            Text(text).font(.system(.callout, design: .monospaced)).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            if let copy { SmallAction("Copy", "doc.on.doc") { copyToPasteboard(copy) } }
        }
    }

    private func sync(_ label: String, _ job: () async throws -> Void) async {
        fetching = label
        do { try await job(); state.toastQueue.enqueue(message: label.replacingOccurrences(of: "ing…", with: "ed")) }
        catch { state.alertQueue.enqueue(title: "git", message: error.localizedDescription) }
        fetching = nil
        await refresh()
    }

    private func fetch(_ remote: String) async {
        fetching = "Fetching \(remote)…"
        let errs = await GitService.fetch(repo.path ?? "", remotes: [remote])
        fetching = nil
        if errs.isEmpty { state.toastQueue.enqueue(message: "Fetched \(remote)") }
        else { state.alertQueue.enqueue(title: "Fetch Failed", message: errs.joined(separator: "\n")) }
        await refresh()
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.triangle.branch").font(.title2).foregroundColor(repo.isCloned ? .cyan : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(repo.name).font(AppTheme.h1)
                Text(repo.isCloned ? (status.map { $0.detached ? "Detached HEAD" : "On \($0.branch)" } ?? "Cloned") : "Not cloned")
                    .font(.callout).foregroundColor(.secondary)
            }
            Spacer()
            if !repo.isCloned && !repo.origin.isEmpty {
                VariantButton("Clone…", icon: "square.and.arrow.down", variant: .primary) { cloneInto() }
            }
            VariantButton(icon: "pencil", variant: .primary, tooltip: "Edit") { state.editing = repo }
            if repo.isCloned {
                VariantButton(icon: "trash", variant: .danger, tooltip: "Move local folder to Trash") { confirmTrash = true }
            }
        }
    }

    /// The linked .code-workspace, or workspaces found for this repo to link.
    private var workspaceCard: some View {
        let found = VSCode.workspaces(for: repo).filter { $0 != repo.workspace }
        return card("VS Code workspace", "rectangle.3.group") {
            if let w = repo.workspace {
                HStack(spacing: 6) {
                    Text(w).font(.system(.callout, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                    if !FileManager.default.fileExists(atPath: w) { Badge("missing", variant: .danger) }
                    Spacer(minLength: 0)
                }
                HStack(spacing: 6) {
                    SmallAction("Open", "arrow.up.forward.app") { openInVSCode([w]) }
                    SmallAction("Change…", "link.badge.plus") { chooseWorkspace() }
                    SmallAction("Unlink", "xmark.circle") { setWorkspace(nil) }
                }
            } else {
                Text("None linked. VS Code opens the folder.").font(.callout).foregroundColor(.secondary)
            }
            ForEach(found, id: \.self) { f in
                HStack(spacing: 6) {
                    Text("Found").font(.caption).foregroundColor(.secondary)
                    Text((f as NSString).lastPathComponent).font(.system(.callout, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                        .help(f)
                    Spacer(minLength: 0)
                    Button("Link") { setWorkspace(f) }.buttonStyle(.link)
                }
            }
            if repo.workspace == nil {
                Button("Choose Workspace File…") { chooseWorkspace() }.buttonStyle(.link)
            }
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
        Task {
            if let e = await VPN.ensure(url: repo.origin) {
                state.alertQueue.enqueue(title: "VPN Not Running", message: e)
                return
            }
            clone(into: dir)
        }
    }

    private func clone(into dir: String) {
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
