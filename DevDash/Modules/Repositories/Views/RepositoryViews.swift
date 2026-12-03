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
    @State private var showAddRemote = false
    @State private var removeRemote: GitRemote?
    @State private var confirmTrash = false
    @State private var ovPanel: OverviewPanel?
    @State private var ovTask = TaskState.idle
    @State private var history: [GitCommit] = []
    @State private var historyOpen = false

    enum OverviewPanel { case remotes, location, workspace, instructions, environment, pull, push, fetch }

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
                        .background {
                            // Cmd-1 … Cmd-5 switch tabs.
                            ForEach(Array(RepoTab.allCases.enumerated()), id: \.offset) { i, t in
                                Button("") { tab = t }.keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
                                    .opacity(0).allowsHitTesting(false).accessibilityHidden(true)
                            }
                        }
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
        history = historyOpen ? await GitService.log(p, refs: ["HEAD"], localOnly: true, limit: 30) : []
    }

    // MARK: Overview

    private var overview: some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 30) {
                    if repo.isCloned {
                        // Side by side when there is room; else the tiles go below and wrap.
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .top, spacing: 24) {
                                if let status { summary(status).fixedSize() }
                                Spacer(minLength: 16)
                                HStack(spacing: 10) { quickActions }
                            }
                            VStack(alignment: .leading, spacing: 18) {
                                if let status { summary(status) }
                                FlowLayout(spacing: 10) { quickActions }
                            }
                        }
                    } else if !repo.origin.isEmpty {
                        Button { cloneInto() } label: { Label("Clone", systemImage: "square.and.arrow.down") }
                            .buttonStyle(.borderedProminent)
                    }
                    if ovTask != .idle { TaskStatusView(state: ovTask) }
                    detailsList
                    if repo.isCloned, let last { historySection(last) }
                }
                .padding(28)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let p = ovPanel {
                Divider()
                overviewPanel(p)
                    .frame(width: 460)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
    }

    private func openPanel(_ p: OverviewPanel?) {
        withAnimation(.easeInOut(duration: 0.18)) { ovPanel = ovPanel == p ? nil : p }
    }

    /// Branch, its state as chips, and the last commit.
    private func summary(_ s: GitStatus) -> some View {
        let sync: (String, Color) = s.detached ? ("Detached", .orange)
            : s.upstream == nil ? ("Not pushed", .orange)
            : s.ahead > 0 && s.behind > 0 ? ("\(s.ahead) to push, \(s.behind) to pull", .orange)
            : s.ahead > 0 ? ("\(s.ahead) to push", .accentColor)
            : s.behind > 0 ? ("\(s.behind) to pull", .orange)
            : ("In sync", .green)
        return VStack(alignment: .leading, spacing: 10) {
            Text(s.detached ? "Detached HEAD" : s.branch).font(.system(.title3, design: .monospaced).weight(.semibold))
                .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            ChipRow(chips: [
                sync,
                s.changed + s.untracked > 0 ? ("\(s.changed + s.untracked) changes", .orange) : ("Clean", .secondary),
                s.stashes > 0 ? ("\(s.stashes) stash\(s.stashes == 1 ? "" : "es")", .secondary) : nil,
            ].compactMap { $0 })
        }
        .frame(minHeight: 64, alignment: .top)
    }

    @ViewBuilder
    private var quickActions: some View {
        let path = repo.path ?? ""
                tile("VS Code", "chevron.left.forwardslash.chevron.right") { openInVSCode([VSCode.target(for: repo) ?? path]) }
                tile("Finder", "folder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
                tile("Terminal", "terminal") { terminal("cd \(ShellCommand.quote(path))") }
                if !remotes.isEmpty && status?.detached == false {
                    tile("Pull", "arrow.down", on: ovPanel == .pull) { openPanel(.pull) }
                    tile("Push", "arrow.up", on: ovPanel == .push) { openPanel(.push) }
                    tile("Fetch", "arrow.down.circle", on: ovPanel == .fetch) { openPanel(.fetch) }
                }
    }

    private func tile(_ title: String, _ icon: String, on: Bool = false, _ action: @escaping () -> Void) -> some View {
        ActionTile(title, icon, tint: on ? .accentColor : nil, action: action).frame(width: 88)
            .background(on ? Color.accentColor.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 10))
    }

    /// One line per topic. Click opens its panel.
    private var detailsList: some View {
        let s = status
        let changes = (s?.changed ?? 0) + (s?.untracked ?? 0)
        let instr = [("Clone", !repo.origin.isEmpty), ("Setup", !repo.instructions.setup.isEmpty || repo.instructions.setupScript != nil),
                     ("Run", !repo.instructions.run.isEmpty || repo.instructions.runScript != nil)].filter(\.1).map(\.0)
        let vars = repo.env.count + repo.secretEnv.count
        return VStack(spacing: 0) {
            if repo.isCloned {
                listRow("doc.badge.ellipsis", "Changes", changes == 0 ? "None" : "\(s!.changed) changed, \(s!.untracked) new", selected: false) { tab = .changes }
                Divider().padding(.leading, 44)
                listRow("network", "Remotes", remotes.isEmpty ? "None" : remotes.map(\.name).joined(separator: ", "), selected: ovPanel == .remotes) { openPanel(.remotes) }
                Divider().padding(.leading, 44)
            }
            listRow("folder", "Location", repo.path.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "Not cloned", selected: ovPanel == .location) { openPanel(.location) }
            if repo.isCloned {
                Divider().padding(.leading, 44)
                listRow("rectangle.3.group", "VS Code workspace", repo.workspace.map { ($0 as NSString).lastPathComponent } ?? "None linked",
                        selected: ovPanel == .workspace) { openPanel(.workspace) }
            }
            Divider().padding(.leading, 44)
            listRow("list.bullet.rectangle", "Instructions", instr.isEmpty ? "None" : instr.joined(separator: ", "), selected: ovPanel == .instructions) { openPanel(.instructions) }
            Divider().padding(.leading, 44)
            listRow("key", "Environment", vars == 0 ? "None" : "\(repo.env.count) variable\(repo.env.count == 1 ? "" : "s"), \(repo.secretEnv.count) secret\(repo.secretEnv.count == 1 ? "" : "s")",
                    selected: ovPanel == .environment) { openPanel(.environment) }
        }
        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))
    }

    private func listRow(_ icon: String, _ title: String, _ value: String, selected: Bool, _ action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).foregroundColor(.secondary).frame(width: 20)
            Text(title).font(.callout.weight(.medium)).frame(width: 150, alignment: .leading)
            Text(value).font(.callout).foregroundColor(.secondary).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            Image(systemName: "chevron.right").font(.caption).foregroundColor(.secondary.opacity(0.6))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .background(selected ? Color.accentColor.opacity(0.15) : .clear)
        .contentShape(Rectangle())
        .pointerStyle(.link).onTapGesture(perform: action)
    }

    /// The last commit; expands to the recent commits on this branch.
    private func historySection(_ last: GitService.LastCommit) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "clock.arrow.circlepath").foregroundColor(.secondary).frame(width: 20)
                VStack(alignment: .leading, spacing: 3) {
                    Text(last.subject).font(.callout.weight(.medium)).lineLimit(1)
                    Text("Last commit · \(last.author) · \(last.date.formatted(.relative(presentation: .named)))")
                        .font(.caption).foregroundColor(.secondary)
                }
                Spacer(minLength: 8)
                Button { state.openTab = RepoTab.branches.rawValue } label: { Label("Branches", systemImage: "arrow.triangle.branch") }
                Button { state.openTab = RepoTab.graph.rawValue } label: { Label("Graph", systemImage: "point.3.connected.trianglepath.dotted") }
                Image(systemName: "chevron.right").font(.caption).foregroundColor(.secondary.opacity(0.6))
                    .rotationEffect(.degrees(historyOpen ? 90 : 0))
            }
            .controlSize(.small)
            .padding(.horizontal, 14).padding(.vertical, 13)
            .contentShape(Rectangle())
            .pointerStyle(.link).onTapGesture { toggleHistory() }
            if historyOpen {
                Divider()
                if history.isEmpty { ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(12) }
                ForEach(history) { c in
                    HStack(spacing: 12) {
                        Circle().fill(Color.accentColor.opacity(0.7)).frame(width: 6, height: 6).frame(width: 20)
                        Text(c.subject).font(.callout).lineLimit(1)
                        Spacer(minLength: 8)
                        Text(c.author).font(.caption).foregroundColor(.secondary).lineLimit(1).frame(maxWidth: 160, alignment: .trailing)
                        Text(c.date.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated)))
                            .font(.caption.monospacedDigit()).foregroundColor(.secondary).frame(width: 80, alignment: .trailing)
                        Text(c.hash.prefix(8)).font(.caption.monospaced()).foregroundColor(.secondary)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .contentShape(Rectangle())
                    .pointerStyle(.link).onTapGesture { state.graphCommit = c.hash; state.openTab = RepoTab.graph.rawValue }
                }
                if history.count == 30 {
                    Button("Show More in Graph") { state.openTab = RepoTab.graph.rawValue }
                        .buttonStyle(.link).padding(14)
                }
            }
        }
        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))
    }

    private func toggleHistory() {
        withAnimation(.easeInOut(duration: 0.15)) { historyOpen.toggle() }
        if historyOpen && history.isEmpty {
            Task { history = await GitService.log(repo.path ?? "", refs: ["HEAD"], localOnly: true, limit: 30) }
        }
    }

    // MARK: Overview panels

    @ViewBuilder
    private func overviewPanel(_ p: OverviewPanel) -> some View {
        let close = { openPanel(nil) }
        switch p {
        case .remotes:
            SidePanel(icon: "network", title: "Remotes", subtitle: "Where this repository fetches from and pushes to.", close: close) {
                ForEach(remotes) { r in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Text(r.name).font(.callout.weight(.semibold))
                            if VPN.needsVPN(r.fetchURL) { ChipRow(chips: [("VPN", .secondary)]) }
                        }
                        Text(r.fetchURL).font(.system(.caption, design: .monospaced)).foregroundColor(.secondary).textSelection(.enabled)
                        if r.pushURL != r.fetchURL {
                            Text("push: \(r.pushURL)").font(.system(.caption, design: .monospaced)).foregroundColor(.secondary)
                        }
                        ActionTiles {
                            ActionTile("Fetch", "arrow.down.circle", disabled: ovTask.isRunning) { Task { await fetch(r.name) } }
                            ActionTile("Copy URL", "doc.on.doc") { copyToPasteboard(r.fetchURL); ovTask = .done("Copied \(r.name) URL") }
                            if let web = r.webURL { ActionTile("Open", "safari") { NSWorkspace.shared.open(web) } }
                            ActionTile("Remove", "trash", tint: .red) { removeRemote = r }
                        }
                    }
                    Divider()
                }
                if remotes.isEmpty { Text("None. This repository is local only.").foregroundColor(.secondary) }
                TaskStatusView(state: ovTask)
                Button { showAddRemote = true } label: { Label("Add Remote", systemImage: "plus") }
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        case .location:
            SidePanel(icon: "folder", title: "Location", subtitle: repo.path ?? "Not cloned", close: close) {
                if let path = repo.path {
                    ActionTiles {
                        ActionTile("Copy Path", "doc.on.doc") { copyToPasteboard(path); ovTask = .done("Copied the path") }
                        ActionTile("Copy cd", "terminal") { copyToPasteboard("cd \(ShellCommand.quote(path))"); ovTask = .done("Copied the cd command") }
                        ActionTile("Finder", "folder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
                        if repo.isCloned { ActionTile("Move to Trash", "trash", tint: .red) { confirmTrash = true } }
                    }
                }
                if !repo.origin.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Origin").font(.caption.weight(.semibold)).foregroundColor(.secondary)
                        Text(repo.origin).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    }
                    ActionTiles {
                        ActionTile("Copy Origin", "link") { copyToPasteboard(repo.origin); ovTask = .done("Copied the origin") }
                        ActionTile("Copy Clone", "square.and.arrow.down") { copyToPasteboard(repo.cloneCommand); ovTask = .done("Copied the clone command") }
                        if !repo.isCloned { ActionTile("Clone", "arrow.down.to.line") { cloneInto() } }
                    }
                }
                TaskStatusView(state: ovTask)
            }
        case .workspace:
            workspacePanel(close)
        case .pull:
            PullPanel(repo: repo, branch: status?.branch, upstream: status?.upstream, stateText: syncText,
                      close: close, reload: { Task { await refresh() } })
        case .push:
            PushPanel(repo: repo, branch: status?.branch, upstream: status?.upstream, stateText: syncText,
                      remotes: remotes.map(\.name), close: close, reload: { Task { await refresh() } })
        case .fetch:
            FetchPanel(repo: repo, remotes: remotes, close: close, reload: { Task { await refresh() } })
        case .instructions:
            SidePanel(icon: "list.bullet.rectangle", title: "Instructions", subtitle: "How to clone, set up and run it. Change them with Edit.", close: close) { notes }
        case .environment:
            SidePanel(icon: "key", title: "Environment", subtitle: "Variables Setup and Run get in Terminal. Change them with Edit.", close: close) { envSection }
        }
    }

    private var syncText: String? {
        guard let s = status else { return nil }
        if s.upstream == nil { return "Not pushed yet" }
        if s.ahead == 0 && s.behind == 0 { return "In sync" }
        return [s.ahead > 0 ? "\(s.ahead) to push" : nil, s.behind > 0 ? "\(s.behind) to pull" : nil].compactMap { $0 }.joined(separator: ", ")
    }

    private func fetch(_ remote: String) async {
        await runTask($ovTask, "Fetching \(remote)…") {
            let errs = await GitService.fetch(repo.path ?? "", remotes: [remote])
            await refresh()
            if !errs.isEmpty { throw GitService.err(errs.joined(separator: "\n")) }
            return "Fetched \(remote)"
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "arrow.triangle.branch").font(.title2).foregroundColor(repo.isCloned ? .cyan : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(repo.name).font(AppTheme.h1)
                Text(repo.isCloned ? (status.map { $0.detached ? "Detached HEAD" : "On \($0.branch)" } ?? "Cloned") : "Not cloned")
                    .font(.callout).foregroundColor(.secondary)
            }
            Spacer()
            HStack(spacing: 10) {
                if !repo.isCloned && !repo.origin.isEmpty {
                    ActionTile("Clone", "square.and.arrow.down") { cloneInto() }.frame(width: 88)
                }
                ActionTile("Edit", "pencil") { state.editing = repo }.frame(width: 88)
                if repo.isCloned {
                    ActionTile("Trash", "trash", tint: .red) { confirmTrash = true }.frame(width: 88)
                        .tip("Move the local folder to the Trash")
                }
            }
        }
    }

    /// The linked .code-workspace, and workspaces found for this repo.
    private func workspacePanel(_ close: @escaping () -> Void) -> some View {
        let found = VSCode.workspaces(for: repo).filter { $0 != repo.workspace }
        return SidePanel(icon: "rectangle.3.group", title: "VS Code workspace",
                         subtitle: "VS Code opens the linked workspace, else the folder.", close: close) {
            if let w = repo.workspace {
                VStack(alignment: .leading, spacing: 6) {
                    Text((w as NSString).lastPathComponent).font(.callout.weight(.semibold))
                    Text(w).font(.system(.caption, design: .monospaced)).foregroundColor(.secondary).textSelection(.enabled)
                    if !FileManager.default.fileExists(atPath: w) { ChipRow(chips: [("File missing", .red)]) }
                }
                ActionTiles {
                    ActionTile("Open", "arrow.up.forward.app") { openInVSCode([w]) }
                    ActionTile("Change", "link.badge.plus") { chooseWorkspace() }
                    ActionTile("Unlink", "xmark.circle", tint: .red) { setWorkspace(nil) }
                }
            } else {
                Text("None linked.").foregroundColor(.secondary)
            }
            if !found.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Found").font(.caption.weight(.semibold)).foregroundColor(.secondary)
                    ForEach(found, id: \.self) { f in
                        HStack {
                            Text((f as NSString).lastPathComponent).font(.system(.callout, design: .monospaced)).tip(f)
                            Spacer()
                            Button("Link") { setWorkspace(f) }
                        }
                    }
                }
            }
            if repo.workspace == nil {
                Button { chooseWorkspace() } label: { Label("Choose Workspace File", systemImage: "folder") }
                    .frame(maxWidth: .infinity, alignment: .trailing)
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
        VStack(alignment: .leading, spacing: 16) {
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
                            .buttonStyle(.plain).foregroundColor(.secondary).tip("Open in Service Manager › Scripts")
                        if repo.isCloned, let dir = repo.path {
                            Button { runScript(script, in: dir) } label: { Image(systemName: "play.fill") }
                                .buttonStyle(.plain).foregroundColor(.accentColor).tip("Run in Terminal, in the repository folder")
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
                    .buttonStyle(.plain).foregroundColor(.secondary).tip("Save as a script in Scripts and link it")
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
                        .buttonStyle(.plain).foregroundColor(.secondary).tip("Copy")
                    if let run {
                        Button(action: run) { Image(systemName: "play.fill") }.buttonStyle(.plain).foregroundColor(.accentColor)
                            .tip("Run in Terminal")
                    } else if inRepo, repo.isCloned, let dir = repo.path {
                        Button { terminalInRepo("cd \(ShellCommand.quote(dir))\n\(text)") } label: { Image(systemName: "play.fill") }
                            .buttonStyle(.plain).foregroundColor(.accentColor).tip("Run in Terminal, in the repository folder")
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
    @State private var groupID: UUID?

    var body: some View {
        VStack(spacing: 0) {
            Text(RepositoriesState.shared.manager.repo(repo.id) == nil ? "Add Repository" : "Edit Repository")
                .font(.title3.weight(.semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 28).padding(.vertical, 16)
            Divider()
            ScrollView { form }
            Divider()
            footer
        }
        .frame(width: 760).frame(minHeight: 460, idealHeight: 760)
        .controlSize(.extraLarge)
    }

    private var hasSteps: Bool {
        !repo.instructions.clone.isEmpty || !repo.instructions.setup.isEmpty || !repo.instructions.run.isEmpty
            || repo.instructions.setupScript != nil || repo.instructions.runScript != nil
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 18) {
            FormField(label: "Name") { TextField("my-service", text: $repo.name).textFieldStyle(.app) }
            FormField(label: "Origin") { TextField("git@github.com:org/repo.git", text: $repo.origin).textFieldStyle(.app) }
            FormField(label: "Local folder", hint: "Empty if not cloned. A scan fills it in.") {
                HStack(spacing: 10) {
                    TextField("~/eutech/repos/repo", text: $path).textFieldStyle(.app)
                    Button("Browse") {
                        let p = NSOpenPanel()
                        p.canChooseFiles = false
                        p.canChooseDirectories = true
                        if p.runModal() == .OK, let u = p.url { path = u.path }
                    }
                }
            }
            let groups = RepositoriesState.shared.manager.groups
            if !groups.isEmpty {
                FormField(label: "Group", hint: "Where it shows in the sidebar.") {
                    HStack(spacing: 0) {
                        SearchPicker(items: [PickItem(id: UUID?.none, title: "Ungrouped")]
                                        + groups.map { PickItem(id: Optional($0.id), title: $0.name, detail: "\($0.repoIDs.count) repos") },
                                     selection: $groupID, icon: "folder")
                        Spacer(minLength: 0)
                    }
                }
            }
            FoldBox("Clone, setup and run", startOpen: hasSteps) {
                Divider()
                VStack(alignment: .leading, spacing: 18) {
                    FormField(label: "Clone", hint: "Empty = git clone <origin>.") { codeField($repo.instructions.clone, height: 44) }
                    stepField("Setup", text: $repo.instructions.setup, script: $repo.instructions.setupScript)
                    stepField("Run", text: $repo.instructions.run, script: $repo.instructions.runScript)
                }
                .padding(14)
            }
            FoldBox("Variables", count: envVars.count + secretVars.count, startOpen: !envVars.isEmpty || !secretVars.isEmpty) {
                Divider()
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 10) {
                        varHeader("Plain values", "Used by setup and run.")
                        ForEach($envVars) { $v in
                            HStack(spacing: 10) {
                                TextField("KEY", text: $v.key).textFieldStyle(.app).font(.system(.body, design: .monospaced)).frame(maxWidth: 200)
                                TextField("value", text: $v.value).textFieldStyle(.app)
                                RemoveRowButton { envVars.removeAll { $0.id == v.id } }
                            }
                        }
                        Button { envVars.append(EnvVar(key: "", value: "")) } label: { Label("Add Variable", systemImage: "plus") }
                            .padding(.top, 2)
                    }
                    Divider()
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Secret values").font(.callout.weight(.medium))
                        SecretVarsEditor(vars: $secretVars)
                    }
                }
                .padding(18)
            }
        }
        .padding(.horizontal, 28).padding(.vertical, 22)
        .frame(width: 760)
        .onAppear {
            path = repo.path ?? ""
            groupID = RepositoriesState.shared.manager.groupID(of: repo.id)
            envVars = repo.env.keys.sorted().map { EnvVar(key: $0, value: repo.env[$0]!) }
            secretVars = repo.secretEnv.keys.sorted().map { SecretVar(name: $0, ref: repo.secretEnv[$0]!) }
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Save") {
                let p = (path.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath
                repo.path = p.isEmpty ? nil : p
                repo.name = repo.name.trimmingCharacters(in: .whitespaces)
                repo.env = Dictionary(envVars.filter { !$0.key.isEmpty }.map { ($0.key, $0.value) }) { _, b in b }
                repo.secretEnv = Dictionary(secretVars.filter { !$0.name.isEmpty && !$0.ref.title.isEmpty }.map { ($0.name, $0.ref) }) { _, b in b }
                RepositoriesState.shared.manager.upsert(repo)
                RepositoriesState.shared.manager.setGroup(repo.id, groupID)
                RepositoriesState.shared.selectedID = repo.id
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(repo.name.trimmingCharacters(in: .whitespaces).isEmpty || (repo.origin.isEmpty && path.isEmpty))
        }
        .padding(.horizontal, 28).padding(.vertical, 14)
    }

    private func varHeader(_ title: String, _ hint: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.callout.weight(.medium))
            Text(hint).font(.caption).foregroundColor(.secondary)
        }
    }

    /// Text, or a script from Service Manager › Scripts. Both run in the local folder.
    private func stepField(_ title: String, text: Binding<String>, script: Binding<String?>) -> some View {
        FormField(label: title, hint: "Runs in the local folder.") {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 0) {
                    SearchPicker(items: [PickItem(id: String?.none, title: "Commands below")]
                                    + ScriptLibrary.shared.all.map { PickItem(id: Optional($0.name), title: "Script: \($0.name)") },
                                 selection: script, icon: "scroll")
                    Spacer(minLength: 0)
                }
                if script.wrappedValue == nil { codeField(text, height: 84) }
            }
        }
    }

    private func codeField(_ text: Binding<String>, height: CGFloat) -> some View {
        CodeEditor(text: text)
            .frame(height: height)
            .padding(4)
            .background(Color(NSColor.textBackgroundColor).opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.18)))
    }
}

// MARK: - Scan folders

struct ScanRootsEditor: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var state = RepositoriesState.shared

    var body: some View {
        SheetForm("Folders to Scan", subtitle: "Scan looks for git folders inside these, up to 20 levels deep. It skips hidden folders, node_modules and links.", width: 640) {
            InfoBox {
                if state.manager.roots.isEmpty { Text("No folders yet").foregroundColor(.secondary).padding(14) }
                ForEach(Array(state.manager.roots.enumerated()), id: \.offset) { i, root in
                    if i > 0 { Divider() }
                    HStack(spacing: 10) {
                        Image(systemName: "folder").foregroundColor(.secondary)
                        Text(root).font(.system(.callout, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        RemoveRowButton { state.manager.roots.remove(at: i) }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 8)
                }
            }
            Button {
                let p = NSOpenPanel()
                p.canChooseFiles = false
                p.canChooseDirectories = true
                p.allowsMultipleSelection = true
                if p.runModal() == .OK { state.manager.roots += p.urls.map(\.path).filter { !state.manager.roots.contains($0) } }
            } label: { Label("Add Folder", systemImage: "plus") }
        } footer: {
            Spacer()
            Button("Scan Now") { dismiss(); state.scan() }
            Button("Done") { dismiss() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
        }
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
        SheetForm(".env File", subtitle: "Variables of \(repo.name). Secrets stay hidden until you reveal them.", width: 720) {
            ScrollView([.vertical, .horizontal]) {
                Text(text.isEmpty ? "No variables" : text)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
            }
            .frame(minHeight: 120, maxHeight: 320)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
            if !env.missing.isEmpty { Notice("Not found in Credentials: \(env.missing.joined(separator: ", "))") }
            if let note { Notice(note, color: .green, icon: "checkmark.circle.fill") }
        } footer: {
            HStack(spacing: 10) {
                CheckBox(on: reveal, size: 18)
                Text("Reveal secrets")
            }
            .contentShape(Rectangle())
            .pointerStyle(.link).onTapGesture { if !repo.secretEnv.isEmpty { reveal.toggle() } }
            .opacity(repo.secretEnv.isEmpty ? 0.4 : 1)
            Spacer()
            Button("Copy") { copyToPasteboard(text) }
            Button("Save .env") { Task { await save(env.values) } }
            Button("Done") { dismiss() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
        }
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
