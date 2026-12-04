//
//  DBExplorerModule.swift
//  DevDash
//
//  Browse and query databases. SQL Server first (through go-sqlcmd).
//

import SwiftUI
import Combine

struct DBExplorerModule: DevDashModule {
    let id = "db-explorer"
    let name = "DB Explorer"
    let icon = "cylinder.split.1x2"
    let description = "Browse and query databases"
    let accentColor = Color.teal

    func makeSidebarView() -> AnyView { AnyView(DBExplorerSidebarView()) }
    func makeDetailView() -> AnyView { AnyView(DBExplorerDetailView()) }

    // MARK: - Backup Support

    var backupFileName: String { "db-connections.json" }

    /// Connections without passwords. Passwords stay in this Mac's Keychain.
    func exportForBackup() async throws -> Data {
        let connections = await MainActor.run { DBExplorerState.shared.manager.connections }
        return try JSONEncoder().encode(connections)
    }
}

// MARK: - Shared State

@MainActor
final class DBExplorerState: ObservableObject {
    static let shared = DBExplorerState()

    let alertQueue = AlertQueue()
    let toastQueue = ToastQueue()
    @Published var manager = DBManager()
    @Published var selected: DBConnection? {
        didSet { UserDefaults.standard.set(selected?.id.uuidString, forKey: "dbExplorer.selectedConnection") }
    }

    @Published var showingAdd = false
    @Published var editing: DBConnection?
    @Published var deleting: DBConnection?

    /// One explorer per connection, so tabs and results survive switching connections.
    private var browsers: [UUID: DBBrowserModel] = [:]

    func browser(for connection: DBConnection) -> DBBrowserModel {
        if let model = browsers[connection.id] {
            if model.connection != connection { model.connection = connection }
            return model
        }
        let model = DBBrowserModel(connection: connection, manager: manager)
        browsers[connection.id] = model
        return model
    }

    private var redisModels: [UUID: DBRedisModel] = [:]
    private var mongoModels: [UUID: DBMongoModel] = [:]

    func redis(for c: DBConnection) -> DBRedisModel {
        if let m = redisModels[c.id] { if m.connection != c { m.connection = c }; return m }
        let m = DBRedisModel(connection: c, manager: manager)
        redisModels[c.id] = m
        return m
    }

    func mongo(for c: DBConnection) -> DBMongoModel {
        if let m = mongoModels[c.id] { if m.connection != c { m.connection = c }; return m }
        let m = DBMongoModel(connection: c, manager: manager)
        mongoModels[c.id] = m
        return m
    }

    func forget(_ connection: DBConnection) {
        browsers[connection.id] = nil
        redisModels[connection.id] = nil
        mongoModels[connection.id] = nil
    }

    private var cancellables = Set<AnyCancellable>()

    private init() {
        // Reopen the connection that was selected last time.
        if let id = UserDefaults.standard.string(forKey: "dbExplorer.selectedConnection") {
            selected = manager.connections.first { $0.id.uuidString == id }
        }
        manager.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
    }
}

// MARK: - Sidebar

struct DBExplorerSidebarView: View {
    @ObservedObject var state = DBExplorerState.shared

    var body: some View {
        ModuleSidebarList(
            toolbarButtons: [
                ToolbarButtonConfig(icon: "plus.circle", help: "Add Connection") { state.showingAdd = true }
            ],
            items: state.manager.connections,
            emptyState: EmptyStateConfig(
                icon: "cylinder.split.1x2",
                title: "No Connections",
                subtitle: "Add a SQL Server, MongoDB or Redis connection",
                buttonText: "Add Connection",
                buttonIcon: "plus",
                buttonAction: { state.showingAdd = true }
            ),
            selectedItem: $state.selected,
            searchEnabled: true,
            searchPlaceholder: "Search connections",
            searchFilter: { c, t in c.name.localizedCaseInsensitiveContains(t) || c.host.localizedCaseInsensitiveContains(t) || c.database.localizedCaseInsensitiveContains(t) },
            orderKey: "dbConnections"
        ) { connection, isSelected in
            ModuleSidebarListItem(
                icon: .image(systemName: connection.kind.icon, color: connection.kind.color),
                title: connection.name,
                subtitle: "\(connection.kind.label) · " + (connection.user.isEmpty ? connection.address : "\(connection.user)@\(connection.address)"),
                actions: [
                    ListItemAction(icon: "pencil", variant: .primary, tooltip: "Edit") { state.editing = connection },
                    ListItemAction(icon: "trash", variant: .danger, tooltip: "Delete") { state.deleting = connection }
                ],
                isSelected: isSelected,
                onTap: { state.selected = connection }
            )
        }
        .sheet(isPresented: $state.showingAdd) {
            DBConnectionFormView(manager: state.manager, existing: nil)
        }
        .sheet(item: $state.editing, onDismiss: {
            if let id = state.selected?.id { state.selected = state.manager.connections.first { $0.id == id } }
        }) { connection in
            DBConnectionFormView(manager: state.manager, existing: connection)
        }
        .confirmAlert("Delete Connection",
                      isPresented: Binding(get: { state.deleting != nil }, set: { if !$0 { state.deleting = nil } }),
                      message: "Remove '\(state.deleting?.name ?? "")' and its saved password from DevDash? The database is not touched.",
                      word: "delete", action: "Delete") {
            if let connection = state.deleting {
                state.manager.delete(connection)
                state.forget(connection)
                if state.selected?.id == connection.id { state.selected = nil }
                state.toastQueue.enqueue(message: "'\(connection.name)' deleted")
            }
            state.deleting = nil
        }
        .alertQueue(state.alertQueue)
        .onAppear { AppTheme.AccentColor.shared.set(.teal) }
    }
}

// MARK: - Detail

struct DBExplorerDetailView: View {
    @ObservedObject var state = DBExplorerState.shared

    var body: some View {
        if let connection = state.selected {
            switch connection.kind {
            case .mssql:
                DBBrowserView(model: state.browser(for: connection)).id(connection.id)
            case .redis:
                DBRedisView(model: state.redis(for: connection)).id(connection.id)
            case .mongodb:
                DBMongoView(model: state.mongo(for: connection)).id(connection.id)
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text("No connection selected").font(.title2.weight(.semibold))
                Text("Pick a connection in the sidebar to browse and query it, or add a new one.")
                    .font(.callout).foregroundColor(.secondary)
                Button { state.showingAdd = true } label: { Label("Add Connection", systemImage: "plus") }
                    .buttonStyle(.bordered)
                    .padding(.top, 6)
            }
            .padding(.horizontal, 24).padding(.vertical, 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}
