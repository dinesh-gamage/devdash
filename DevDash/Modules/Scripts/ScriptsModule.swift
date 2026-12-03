//
//  ScriptsModule.swift
//  DevDash
//
//  Shell scripts kept in DevDash (ScriptLibrary): write, import, edit and run them here.
//  Script services and the devdash CLI run the same files.
//

import SwiftUI
import Combine
import AppKit

struct ScriptsModule: DevDashModule {
    let id = "scripts"
    let name = "Scripts"
    let icon = "terminal.fill"
    let description = "Shell scripts for services and the devdash CLI"
    let accentColor = Color.green
    /// Shown as the Scripts tab in Service Manager. Kept as a module for its backup.
    let showsInModuleList = false

    func makeSidebarView() -> AnyView { AnyView(ScriptsSidebarView()) }
    func makeDetailView() -> AnyView { AnyView(ScriptsDetailView()) }

    var backupFileName: String { "scripts.json" }

    /// Every script's text and metadata. Secret values are not in it, only references.
    func exportForBackup() async throws -> Data {
        await MainActor.run {
            let lib = ScriptLibrary.shared
            let items = lib.all.map { BackupScript(name: $0.name, text: lib.text(of: $0), meta: lib.meta(for: $0)) }
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            return (try? enc.encode(items)) ?? Data()
        }
    }
}

struct BackupScript: Codable {
    let name: String
    let text: String
    let meta: ScriptMeta
}

// MARK: - State

@MainActor
final class ScriptsState: ObservableObject {
    static let shared = ScriptsState()

    let alertQueue = AlertQueue()
    let toastQueue = ToastQueue()
    let library = ScriptLibrary.shared
    @Published var selected: LibraryScript?
    @Published var scriptToDelete: LibraryScript?
    /// Last run per script name, kept while DevDash runs so output survives switching scripts.
    @Published private(set) var runs: [String: ScriptRun] = [:]

    private var cancellables = Set<AnyCancellable>()

    private init() {
        library.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
    }

    func newScript() {
        do { selected = try library.create(name: "new-script") } catch { fail("Create Failed", error) }
    }

    @discardableResult
    func run(_ script: LibraryScript, args: [String] = []) -> ScriptRun {
        if let old = runs[script.name], old.isRunning { return old }
        let r = ScriptRun(script: script, args: args)
        runs[script.name] = r
        r.start()
        return r
    }

    /// Runs unsaved text as a test, from a temporary copy. The saved script is not touched.
    func test(_ script: LibraryScript, text: String, meta: ScriptMeta, args: [String] = []) -> ScriptRun? {
        if let old = runs[script.name], old.isRunning { return old }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("DevDash-script-tests", isDirectory: true)
        let url = dir.appendingPathComponent(script.name + ".sh")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try text.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        } catch { fail("Test Failed", error); return nil }
        let r = ScriptRun(script: script, args: args, draft: (url, meta))
        runs[script.name] = r
        r.start()
        return r
    }

    func runInTerminal(_ script: LibraryScript, args: String) {
        let cmd = "cd \(ShellCommand.quote(library.workingDirectory(for: script))) && DEVDASH_SCRIPTS=\(ShellCommand.quote(ScriptLibrary.folderURL.path)) bash \(ShellCommand.quote(script.url.path)) \(args)"
        do { try TerminalLauncher.open(command: cmd) } catch { fail("Couldn't Open Terminal", error) }
    }

    /// Pick .sh files or folders (their .sh files, not sub-folders). `prefix` is added to each name.
    func importScripts(prefix: String) {
        let panel = NSOpenPanel()
        panel.title = "Import Scripts"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        var urls: [URL] = []
        for url in panel.urls {
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                urls += ((try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? [])
                    .filter { $0.pathExtension == "sh" }
            } else {
                urls.append(url)
            }
        }
        do {
            let names = try library.importScripts(urls.sorted { $0.path < $1.path }, prefix: prefix)
            toastQueue.enqueue(message: "Imported \(names.count) script\(names.count == 1 ? "" : "s")")
            if let first = names.first { selected = library.script(named: first) }
        } catch { fail("Import Failed", error) }
    }

    func fail(_ title: String, _ error: Error) { alertQueue.enqueue(title: title, message: error.localizedDescription) }
}

// MARK: - Sidebar

struct ScriptsSidebarView: View {
    @ObservedObject private var state = ScriptsState.shared
    @State private var showingImport = false
    @State private var prefix = ""

    var body: some View {
        ModuleSidebarList(
            toolbarButtons: [
                ToolbarButtonConfig(icon: "plus.circle", help: "New Script") { state.newScript() },
                ToolbarButtonConfig(icon: "square.and.arrow.down", help: "Import Scripts") { showingImport = true },
                ToolbarButtonConfig(icon: "folder", help: "Show Scripts Folder") {
                    NSWorkspace.shared.open(state.library.folder)
                },
            ],
            items: state.library.all,
            emptyState: EmptyStateConfig(
                icon: "terminal", title: "No Scripts",
                subtitle: "Write one, or import the scripts you keep elsewhere",
                buttonText: "Import Scripts", buttonIcon: "square.and.arrow.down",
                buttonAction: { showingImport = true }
            ),
            selectedItem: $state.selected,
            searchEnabled: true,
            searchPlaceholder: "Search scripts...",
            searchFilter: { s, text in
                s.name.localizedCaseInsensitiveContains(text) || state.library.meta(for: s).description.localizedCaseInsensitiveContains(text)
            },
            orderKey: "scripts"
        ) { script, isSelected in
            let running = state.runs[script.name]?.isRunning == true
            return ModuleSidebarListItem(
                icon: .image(systemName: running ? "play.circle.fill" : "terminal", color: running ? AppTheme.statusRunning : .secondary),
                title: script.name,
                subtitle: state.library.meta(for: script).description.isEmpty ? nil : state.library.meta(for: script).description,
                actions: [
                    ListItemAction(icon: "play.fill", variant: .primary, tooltip: "Run") { state.run(script) },
                    ListItemAction(icon: "trash", variant: .danger, tooltip: "Delete") { state.scriptToDelete = script },
                ],
                isSelected: isSelected,
                onTap: { state.selected = script }
            )
        }
        .alertQueue(state.alertQueue)
        .sheet(isPresented: $showingImport) {
            SheetForm("Import Scripts", subtitle: "Copies .sh files into DevDash. Originals are not changed.", width: 620) {
                Text("`$(dirname \"$0\")` becomes the original folder, and `source` of an imported script points to its DevDash copy.")
                    .font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                FormField(label: "Name prefix", hint: "Optional, e.g. v5- to tell environments apart.") {
                    TextField("v5-", text: $prefix).textFieldStyle(.app)
                }
            } footer: {
                Spacer()
                Button("Cancel") { showingImport = false }.keyboardShortcut(.cancelAction)
                Button("Choose Files") {
                    showingImport = false
                    let p = prefix
                    DispatchQueue.main.async { state.importScripts(prefix: p) }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .confirmAlert("Move \(state.scriptToDelete?.name ?? "the script") to the Trash?",
                      isPresented: Binding(get: { state.scriptToDelete != nil }, set: { if !$0 { state.scriptToDelete = nil } }),
                      message: "Services, stacks and repositories that use it stop working until you pick another.",
                      word: "delete", action: "Move to Trash") {
            if let s = state.scriptToDelete {
                if state.selected == s { state.selected = nil }
                do { try state.library.delete(s) } catch { state.fail("Delete Failed", error) }
            }
            state.scriptToDelete = nil
        }
    }
}

// MARK: - Detail

struct ScriptsDetailView: View {
    @ObservedObject private var state = ScriptsState.shared

    var body: some View {
        if let s = state.selected, let live = state.library.script(named: s.name) {
            ScriptDetailView(script: live).id(live.name)
        } else {
            VStack(spacing: 12) {
                Image(systemName: "terminal").font(.system(size: 44, weight: .light)).foregroundColor(.secondary)
                Text("Pick a script").font(.title3.weight(.semibold))
                Text("Services, stacks, repositories and the devdash CLI can run them.")
                    .font(.callout).foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
