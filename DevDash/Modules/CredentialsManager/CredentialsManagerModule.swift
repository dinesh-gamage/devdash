//
//  CredentialsManagerModule.swift
//  DevDash
//
//  Created by Dinesh Gamage on 2026-02-21.
//

import SwiftUI
import Combine

struct CredentialsManagerModule: DevDashModule {
    let id = "credentials-manager"
    let name = "Credentials Manager"
    let icon = "key.fill"
    let description = "Secure credential storage"
    let accentColor = Color.green

    func makeSidebarView() -> AnyView {
        AnyView(CredentialsManagerSidebarView())
    }

    func makeDetailView() -> AnyView {
        AnyView(CredentialsManagerDetailView())
    }

    // MARK: - Backup Support

    var backupFileName: String {
        "credentials.json"
    }

    func exportForBackup() async throws -> Data {
        let items = await MainActor.run { CredentialsManagerState.shared.manager.exportItems }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try enc.encode(items)
    }
}

// MARK: - Shared State

@MainActor
class CredentialsManagerState: ObservableObject {
    static let shared = CredentialsManagerState()

    let alertQueue = AlertQueue()
    let toastQueue = ToastQueue()
    let authManager = BiometricAuthManager.shared
    @Published var manager: CredentialsManager
    @Published var selectedCredential: Credential?

    // UI State
    @Published var showingAddCredential = false
    @Published var credentialToEdit: Credential?
    @Published var credentialToDelete: Credential?
    @Published var showingDeleteConfirmation = false
    @Published var showingDeleteAllConfirmation = false

    // Search/Filter
    @Published var searchText = ""
    @Published var selectedCategory: String? = nil
    @Published var selectedProject: String? = nil      // nil = all, "" = no project
    /// The group a new credential starts in (the selected credential's, or the folder it was added from).
    @Published var newCredentialProject: String?

    private var cancellables = Set<AnyCancellable>()

    private init() {
        self.manager = CredentialsManager(alertQueue: alertQueue, toastQueue: toastQueue)

        // Forward manager changes to state
        manager.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        .store(in: &cancellables)
    }

    // MARK: - Clipboard Operations

    func copyToClipboard(_ text: String, fieldName: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        toastQueue.enqueue(message: "\(fieldName) copied to clipboard")
    }

    /// Copies a secret. Clipboard managers skip it, and it is cleared after 30 s unless something else was copied.
    func copySecret(_ text: String, fieldName: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
        pasteboard.addTypes([concealed], owner: nil)
        pasteboard.setData(Data(), forType: concealed)
        let copied = pasteboard.changeCount
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) {
            if pasteboard.changeCount == copied { pasteboard.clearContents() }
        }
        toastQueue.enqueue(message: "\(fieldName) copied. Clears in 30 seconds")
    }

    var filteredCredentials: [Credential] {
        manager.filtered(search: searchText, project: selectedProject, category: selectedCategory)
    }
}

// MARK: - Sidebar View

struct CredentialsManagerSidebarView: View {
    @ObservedObject var state = CredentialsManagerState.shared

    var body: some View {
        CredentialSidebarList(
            toolbarButtons: [
                ToolbarButtonConfig(icon: "plus.circle", help: "Add Credential") {
                    state.newCredentialProject = state.selectedCredential?.project
                    state.showingAddCredential = true
                },
                ToolbarButtonConfig(icon: "square.and.arrow.down", help: "Import Credentials") {
                    state.manager.importCredentials()
                },
                ToolbarButtonConfig(icon: "square.and.arrow.up", help: "Export Credentials") {
                    state.manager.exportCredentials()
                },
                ToolbarButtonConfig(icon: "trash", help: "Delete All Credentials") {
                    state.showingDeleteAllConfirmation = true
                }
            ]
        )
        .sheet(isPresented: $state.showingAddCredential) {
            CredentialFormView(manager: state.manager, project: state.newCredentialProject)
        }
        .sheet(item: $state.credentialToEdit) { credential in
            CredentialFormView(manager: state.manager, credential: credential)
        }
        .alertQueue(state.alertQueue)
        .confirmAlert(
            "Delete \(state.credentialToDelete.map { "'\($0.title)'" } ?? "Credential")?",
            isPresented: $state.showingDeleteConfirmation,
            message: "This removes it from the vault. It cannot be undone. Services, scripts and repositories that use it will stop getting its values.",
            word: "delete",
            action: "Delete"
        ) {
            if let credential = state.credentialToDelete {
                let credentialTitle = credential.title
                if state.selectedCredential == credential {
                    state.selectedCredential = nil
                }
                state.manager.delete(credential)
                state.toastQueue.enqueue(message: "'\(credentialTitle)' deleted")
                state.credentialToDelete = nil
            }
        }
        .confirmAlert(
            "Delete All Credentials?",
            isPresented: $state.showingDeleteAllConfirmation,
            message: "This permanently deletes all \(state.manager.credentials.count) credential\(state.manager.credentials.count == 1 ? "" : "s") from the vault. Services, scripts and repositories that use them will stop getting their values.",
            word: "delete",
            action: "Delete All"
        ) {
            let count = state.manager.credentials.count
            state.selectedCredential = nil
            state.manager.clearAll()
            state.toastQueue.enqueue(message: "Deleted \(count) credential\(count == 1 ? "" : "s")")
        }
        .onAppear {
            AppTheme.AccentColor.shared.set(.green)
        }
    }
}

// MARK: - Detail View

struct CredentialsManagerDetailView: View {
    @ObservedObject var state = CredentialsManagerState.shared

    var body: some View {
        // Always show the stored copy, so edits appear at once.
        if let selected = state.selectedCredential,
           let credential = state.manager.credentials.first(where: { $0.id == selected.id }) {
            CredentialDetailView(credential: credential)
                .id(credential.id)
        } else {
            VStack(spacing: 16) {
                Image(systemName: "key")
                    .font(.system(size: 64))
                    .foregroundColor(.secondary)

                Text("Select a Credential")
                    .font(.title2)
                    .foregroundColor(.secondary)

                Text("Choose a credential from the sidebar to view details")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - Category Filter Button

struct CategoryFilterButton: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.caption)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(isSelected ? Color.accentColor : Color(NSColor.controlBackgroundColor))
                .foregroundColor(isSelected ? .white : .primary)
                .cornerRadius(12)
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
    }
}
