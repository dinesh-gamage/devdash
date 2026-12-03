//
//  RepositoriesModule.swift
//  DevDash
//
//  Git repositories: scan folders for clones, keep clone/setup/run notes, clean up branches.
//

import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers

struct RepositoriesModule: DevDashModule {
    let id = "repositories"
    let name = "Repositories"
    let icon = "arrow.triangle.branch"
    let description = "Git repositories on this Mac, their notes and branches"
    let accentColor = Color.cyan

    func makeSidebarView() -> AnyView { AnyView(RepositoriesSidebarView()) }
    func makeDetailView() -> AnyView { AnyView(RepositoriesDetailView()) }

    var backupFileName: String { "repositories.json" }
    func exportForBackup() async throws -> Data { await MainActor.run { RepositoriesState.shared.manager.exportJSON() } }
}

@MainActor
final class RepositoriesState: ObservableObject {
    static let shared = RepositoriesState()
    let manager = RepositoryManager()
    let alertQueue = AlertQueue()
    let toastQueue = ToastQueue()
    @Published var selectedID: UUID?
    @Published var editing: Repository?
    @Published var showingRoots = false
    @Published var showingVPN = false
    /// Asks the open repository page to switch tab (e.g. Tidy Up → Storage).
    @Published var openTab: String?
    /// A commit for the Graph tab to select when it opens.
    @Published var graphCommit: String?
    @Published var toDelete: Repository?
    private var forward: Any?

    private init() {
        forward = manager.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }

    func scan() {
        Task {
            let r = await manager.scan()
            toastQueue.enqueue(message: "Found \(r.found) repositories: \(r.added) new, \(r.updated) updated")
        }
    }

    func exportFile() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "repositories.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try manager.exportJSON().write(to: url) } catch { alertQueue.enqueue(title: "Export Failed", message: error.localizedDescription) }
    }

    func importFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.title = "Import Repositories (DevDash export or repomanager mongoexport)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let r = try manager.importJSON(try Data(contentsOf: url))
            toastQueue.enqueue(message: "Imported: \(r.added) new, \(r.updated) updated")
        } catch { alertQueue.enqueue(title: "Import Failed", message: error.localizedDescription) }
    }
}

// MARK: - Sidebar

struct RepositoriesSidebarView: View {
    @ObservedObject private var state = RepositoriesState.shared

    var body: some View {
        ModuleSidebarList(
            toolbarButtons: [
                ToolbarButtonConfig(icon: "plus.circle", help: "Add Repository") { state.editing = Repository(name: "", origin: "") },
                ToolbarButtonConfig(icon: "arrow.triangle.2.circlepath", help: "Scan folders for repositories") { state.scan() },
                ToolbarButtonConfig(icon: "square.and.arrow.down", help: "Import") { state.importFile() },
                ToolbarButtonConfig(icon: "square.and.arrow.up", help: "Export") { state.exportFile() },
                ToolbarButtonConfig(icon: "folder.badge.gearshape", help: "Folders to scan") { state.showingRoots = true },
                ToolbarButtonConfig(icon: "lock.shield", help: "VPN for private git hosts") { state.showingVPN = true },
            ],
            items: state.manager.repos,
            emptyState: EmptyStateConfig(
                icon: "arrow.triangle.branch", title: "No Repositories",
                subtitle: "Scan your folders to find the clones",
                buttonText: "Scan", buttonIcon: "arrow.triangle.2.circlepath",
                buttonAction: { state.scan() }
            ),
            selectedItem: Binding(get: { state.manager.repos.first { $0.id == state.selectedID } }, set: { state.selectedID = $0?.id }),
            searchEnabled: true,
            searchPlaceholder: "Search repositories...",
            searchFilter: { r, t in
                r.name.localizedCaseInsensitiveContains(t) || r.origin.localizedCaseInsensitiveContains(t) || (r.path ?? "").localizedCaseInsensitiveContains(t)
            },
            orderKey: "repositories"
        ) { repo, isSelected in
            ModuleSidebarListItem(
                icon: .image(systemName: "arrow.triangle.branch", color: repo.isCloned ? .cyan : .secondary),
                title: repo.name,
                subtitle: repo.isCloned ? nil : "Not cloned",
                actions: [
                    ListItemAction(icon: "doc.on.doc", tooltip: "Copy origin") { copyToPasteboard(repo.origin) },
                    ListItemAction(icon: "pencil", tooltip: "Edit") { state.editing = repo },
                    ListItemAction(icon: "trash", variant: .danger, tooltip: "Remove from list") { state.toDelete = repo },
                ],
                isSelected: isSelected,
                onTap: { state.selectedID = repo.id }
            )
        }
        .overlay(alignment: .top) {
            if state.manager.isScanning {
                HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Scanning…").font(.caption) }
                    .padding(6).background(.regularMaterial, in: Capsule()).padding(.top, 56)
            }
        }
        .alertQueue(state.alertQueue)
        .sheet(item: $state.editing) { RepositoryEditor(repo: $0) }
        .sheet(isPresented: $state.showingRoots) { ScanRootsEditor() }
        .sheet(isPresented: $state.showingVPN) { VPNSettingsSheet() }
        .alert("Remove Repository", isPresented: Binding(get: { state.toDelete != nil }, set: { if !$0 { state.toDelete = nil } })) {
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) {
                if let r = state.toDelete {
                    if state.selectedID == r.id { state.selectedID = nil }
                    state.manager.delete(r.id)
                }
            }
        } message: {
            Text("Remove '\(state.toDelete?.name ?? "")' from the list? The local folder is not touched. A scan adds it back if it is still on disk.")
        }
        .onAppear {
            AppTheme.AccentColor.shared.set(.cyan)
            if state.manager.repos.isEmpty { state.scan() }
        }
    }
}

func copyToPasteboard(_ s: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(s, forType: .string)
}

// MARK: - Detail

struct RepositoriesDetailView: View {
    @ObservedObject private var state = RepositoriesState.shared

    var body: some View {
        if let id = state.selectedID, let repo = state.manager.repo(id) {
            RepositoryDetailView(repo: repo).id(id)
        } else {
            VStack(spacing: 16) {
                Image(systemName: "arrow.triangle.branch").font(.system(size: 64)).foregroundColor(.secondary)
                Text("Select a Repository").font(.title2).foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
