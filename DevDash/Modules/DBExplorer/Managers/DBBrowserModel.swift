//
//  DBBrowserModel.swift
//  DevDash
//
//  State of one connection's explorer: schema cache for the tree and autocomplete, query tabs, saved queries.
//

import Foundation
import Combine
import AppKit

/// One query tab: its SQL, database, results and running state.
@MainActor
final class DBQueryTab: ObservableObject, Identifiable {
    let id = UUID()
    let number: Int
    @Published var sql: String
    @Published var database: String
    @Published var fileURL: URL?
    @Published private(set) var savedSQL: String
    @Published var output: DBRunOutput?
    @Published var running = false
    @Published var startedAt: Date?
    @Published var ranSQL = ""
    @Published var selectedResult = 0          // index into result sets; == count means Messages
    var selection: [NSRange] = []
    fileprivate var task: Task<Void, Never>?

    init(number: Int, sql: String, database: String, fileURL: URL? = nil) {
        self.number = number
        self.sql = sql
        self.database = database
        self.fileURL = fileURL
        self.savedSQL = fileURL == nil ? "" : sql
    }

    var title: String { fileURL?.deletingPathExtension().lastPathComponent ?? "Query \(number)" }
    var isDirty: Bool { sql != savedSQL }
    func markSaved(_ url: URL) { fileURL = url; savedSQL = sql }

    /// The selected text (every piece of a column selection, in order), or the whole editor when
    /// nothing is selected. Full-line `--` comments are blanked out.
    var textToRun: String {
        let ns = sql as NSString
        let picked = selection.filter { $0.length > 0 && NSMaxRange($0) <= ns.length }.sorted { $0.location < $1.location }
        let text = picked.isEmpty ? sql : picked.map(ns.substring(with:)).joined(separator: "\n")
        return SQLText.blankingLineComments(text)
    }
}

@MainActor
final class DBBrowserModel: ObservableObject {
    @Published var connection: DBConnection
    let manager: DBManager

    // Schema cache
    @Published var databases: [String] = []
    @Published var objects: [String: [DBObject]] = [:]                  // by database
    @Published var columns: [String: [String: [DBColumnInfo]]] = [:]    // by database, then table key
    @Published var procedures: [String: [DBObject]] = [:]               // by database
    @Published var allObjects: [DBObject]?                               // every database, loaded on first search
    @Published var loadError: String?
    /// The connection's dependency is stopped and the server's port does not answer: offer to start it.
    @Published var needsDependency = false
    /// Set while the dependency is starting ("Starting SQL Server").
    @Published var startingDependency: String?
    /// Set by Disconnect: the view does not connect again by itself until Connect is pressed.
    @Published var disconnected = false
    @Published var loading: Set<String> = []
    @Published var expanded: Set<String> = []
    @Published var search = ""

    // Tabs
    @Published var tabs: [DBQueryTab] = []
    @Published var selectedTabID: UUID?
    private var nextNumber = 1

    // Prompts
    @Published var pendingRun: DBQueryTab?
    @Published var savingTab: DBQueryTab?
    @Published var showingQuickOpen = false
    @Published var notice: String?

    init(connection: DBConnection, manager: DBManager) {
        self.connection = connection
        self.manager = manager
    }

    var selectedTab: DBQueryTab? { tabs.first { $0.id == selectedTabID } }
    var defaultDatabase: String {
        databases.contains(connection.database) ? connection.database : (databases.contains("master") ? "master" : databases.first ?? "")
    }

    // MARK: Schema

    func load() async {
        loading.insert("")
        defer { loading.remove("") }
        disconnected = false
        if let dep = connection.dependsOn, !(await DBDependencies.ready(dep, host: connection.host, port: connection.port)) {
            needsDependency = true
            loadError = "\(DBDependencies.name(dep)) (\(DBDependencies.kind(dep))) is not running."
            return
        }
        needsDependency = false
        guard let names = await manager.databases(connection) else {
            loadError = "Could not connect to \(connection.address). Check the connection, and that the server is running."
            return
        }
        loadError = nil
        databases = names
        if tabs.isEmpty { newTab() }
    }

    /// Starts the linked service, container or stack, waits for the port, then connects.
    func startDependencyAndConnect() async {
        guard let dep = connection.dependsOn else { await load(); return }
        startingDependency = "Starting \(DBDependencies.name(dep))"
        loadError = nil
        let ok = await DBDependencies.startAndWait(dep, host: connection.host, port: connection.port)
        if ok {
            needsDependency = false
            // The port opens a few seconds before the server accepts logins: keep trying for up to 45 s.
            startingDependency = "Waiting for \(DBDependencies.name(dep)) to accept connections"
            for _ in 0..<15 {
                await load()
                if !databases.isEmpty { break }
                try? await Task.sleep(for: .seconds(3))
            }
            startingDependency = nil
        } else {
            startingDependency = nil
            loadError = "\(DBDependencies.name(dep)) started, but \(connection.address) did not answer within 90 seconds."
        }
    }

    func disconnect() {
        disconnected = true
        databases = []
        objects = [:]
        columns = [:]
        procedures = [:]
        allObjects = nil
        loadError = nil
        needsDependency = false
    }

    /// While not connected: keep the "is it running?" state true to life.
    func recheckDependency() async {
        guard databases.isEmpty, startingDependency == nil, let dep = connection.dependsOn else { return }
        let ready = await DBDependencies.ready(dep, host: connection.host, port: connection.port)
        if needsDependency == ready { needsDependency = !ready; if ready { loadError = nil } }
    }

    func refresh() async {
        objects = [:]
        columns = [:]
        procedures = [:]
        allObjects = nil
        await load()
        for db in expanded where databases.contains(db) { await loadObjects(db) }
        if !search.isEmpty { await loadAllObjects() }
        if let db = selectedTab?.database { await loadColumns(db) }
    }

    func loadObjects(_ db: String) async {
        guard objects[db] == nil, !loading.contains(db) else { return }
        loading.insert(db)
        defer { loading.remove(db) }
        objects[db] = await manager.objects(connection, database: db) ?? []
    }

    func loadColumns(_ db: String) async {
        let key = "columns:" + db
        guard !db.isEmpty, columns[db] == nil, !loading.contains(key) else { return }
        loading.insert(key)
        defer { loading.remove(key) }
        columns[db] = await manager.columns(connection, database: db) ?? [:]
        if procedures[db] == nil { procedures[db] = await manager.procedures(connection, database: db) ?? [] }
    }

    /// What autocomplete knows about `db`.
    func completionSchema(for db: String) -> SQLCompletionSchema {
        SQLCompletionSchema(dialect: connection.kind.dialect, databases: databases, objects: objects[db] ?? [],
                            columns: columns[db] ?? [:], procedures: procedures[db] ?? [])
    }

    func loadAllObjects() async {
        guard allObjects == nil, !loading.contains("*") else { return }
        loading.insert("*")
        defer { loading.remove("*") }
        allObjects = await manager.allObjects(connection) ?? []
    }

    func columns(of object: DBObject) -> [DBColumnInfo]? {
        columns[object.database]?[DBManager.key(schema: object.schema, name: object.name)]
    }

    // MARK: Tabs

    @discardableResult
    func newTab(sql: String = "", database: String? = nil, fileURL: URL? = nil) -> DBQueryTab {
        let tab = DBQueryTab(number: nextNumber, sql: sql, database: database ?? selectedTab?.database ?? defaultDatabase, fileURL: fileURL)
        nextNumber += 1
        tabs.append(tab)
        selectedTabID = tab.id
        return tab
    }

    func close(_ tab: DBQueryTab) {
        tab.task?.cancel()
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        tabs.remove(at: index)
        if selectedTabID == tab.id { selectedTabID = tabs.isEmpty ? nil : tabs[min(index, tabs.count - 1)].id }
        if tabs.isEmpty { newTab() }
    }

    func selectTop(_ object: DBObject) {
        let tab = newTab(sql: "select top 100 * from \(object.quoted)", database: object.database)
        run(tab)
    }

    func open(_ query: SavedQuery) {
        if let tab = tabs.first(where: { $0.fileURL == query.url }) {
            selectedTabID = tab.id
            return
        }
        guard let text = SavedQueries.shared.text(of: query) else { return }
        // Reuse an empty, untouched tab.
        if let tab = selectedTab, tab.sql.isEmpty, tab.fileURL == nil, tab.output == nil {
            tab.sql = text
            tab.markSaved(query.url)
            return
        }
        newTab(sql: text, fileURL: query.url)
    }

    // MARK: Running

    /// Runs the tab's selection (or all of it) in the tab's database. Statements that change data ask first.
    func run(_ tab: DBQueryTab, confirmed: Bool = false) {
        let text = tab.textToRun
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !tab.running else { return }
        if !confirmed && SQLText.changesData(text) {
            pendingRun = tab
            return
        }
        tab.running = true
        tab.startedAt = Date()
        tab.ranSQL = text
        tab.task = Task {
            let output = await manager.run(text, on: connection, database: tab.database.isEmpty ? nil : tab.database)
            tab.output = output
            tab.selectedResult = output.resultSets.isEmpty || !output.ok ? output.resultSets.count : 0
            tab.running = false
            // A USE in the script moves the tab to that database.
            if let db = output.database, !db.isEmpty, db != tab.database, databases.contains(db) { tab.database = db }
        }
    }

    func cancel(_ tab: DBQueryTab) { tab.task?.cancel() }

    // MARK: Saving

    /// Saves to the tab's file, or asks for a name the first time.
    func save(_ tab: DBQueryTab) {
        guard let url = tab.fileURL else {
            savingTab = tab
            return
        }
        do {
            try SavedQueries.shared.write(tab.sql, to: url)
            tab.markSaved(url)
        } catch {
            notice = "Could not save: \(error.localizedDescription)"
        }
    }

    func save(_ tab: DBQueryTab, as name: String) {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        do {
            tab.markSaved(try SavedQueries.shared.save(tab.sql, name: name))
        } catch {
            notice = "Could not save: \(error.localizedDescription)"
        }
    }

    /// Keeps open tabs pointing at a renamed file.
    func renamed(from old: URL, to new: URL) {
        for tab in tabs where tab.fileURL == old { tab.fileURL = new }
    }
}
