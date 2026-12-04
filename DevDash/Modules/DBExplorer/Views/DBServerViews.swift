//
//  DBServerViews.swift
//  DevDash
//
//  Redis and MongoDB in DB Explorer. Both talk through the dbquery helper and show results in the same grid as SQL.
//  Redis: databases with key counts, a key browser (pattern, type, TTL), the selected key's value, and a command box
//  (commands that change data ask first). MongoDB: databases and collections, a find with filter, sort and limit,
//  results as a table or as JSON.
//

import SwiftUI
import Combine

// MARK: - Not connected

/// The whole content area while a server is not connected: icon, state, address, any error, and what to do.
struct DBConnectState: View {
    let connection: DBConnection
    let connecting: Bool
    let starting: String?
    let error: String?
    let needsDependency: Bool
    let connect: () -> Void
    let startDependency: () -> Void
    /// Called every few seconds while shown, to keep the dependency's state true to life.
    var recheck: () async -> Void = {}
    @ObservedObject private var state = DBExplorerState.shared

    var body: some View {
        VStack(spacing: 16) {
            ZStack {
                HexIcon(systemName: connection.kind.icon, color: connection.kind.color, size: 96, highlighted: connecting || starting != nil)
                if connecting || starting != nil { ProgressView().controlSize(.small).offset(y: 40) }
            }
            VStack(spacing: 6) {
                Text(title).font(.title2.weight(.semibold))
                Text("\(connection.kind.label) · " + (connection.user.isEmpty ? connection.address : "\(connection.user)@\(connection.address)"))
                    .font(.system(.callout, design: .monospaced)).foregroundColor(.secondary)
            }
            if let error, starting == nil, !connecting {
                Notice(error, color: needsDependency ? .orange : .red,
                       icon: needsDependency ? "pause.circle.fill" : "xmark.octagon.fill")
                    .textSelection(.enabled)
                    .frame(maxWidth: 520)
            }
            if !connecting && starting == nil {
                HStack(spacing: 10) {
                    if needsDependency, let dep = connection.dependsOn {
                        Button(action: startDependency) { Label("Start \(DBDependencies.name(dep)) and Connect", systemImage: "play.fill") }
                            .buttonStyle(.borderedProminent)
                        Button(action: connect) { Label("Connect Anyway", systemImage: "bolt.horizontal") }
                    } else {
                        Button(action: connect) { Label(error == nil ? "Connect" : "Try Again", systemImage: "bolt.horizontal") }
                            .buttonStyle(.borderedProminent)
                    }
                    Button { state.editing = connection } label: { Label("Edit Connection", systemImage: "pencil") }
                }
            }
            if let dep = connection.dependsOn, !needsDependency, starting == nil {
                Text("Needs \(DBDependencies.name(dep)) (\(DBDependencies.kind(dep))), started for you when it is stopped.")
                    .font(.callout).foregroundColor(.secondary)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(4))
                await recheck()
            }
        }
    }

    private var title: String {
        if let starting { return starting + "…" }
        if connecting { return "Connecting…" }
        if needsDependency, let dep = connection.dependsOn { return "\(DBDependencies.name(dep)) is not running" }
        return error == nil ? "Not connected" : "Could not connect"
    }
}

// MARK: - Shared header

/// Name, chips (state, type, dependency) and tiles, like the SQL Server header.
struct DBServerHeader<Tiles: View>: View {
    let connection: DBConnection
    let state: (String, Color)
    let detail: String
    let error: String?
    var connected = false
    @ViewBuilder let tiles: () -> Tiles

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 24) {
                    summary.fixedSize()
                    Spacer(minLength: 16)
                    HStack(spacing: 10) { tiles() }
                }
                VStack(alignment: .leading, spacing: 14) {
                    summary
                    FlowLayout(spacing: 10) { tiles() }
                }
            }
            if let error { Notice(error, color: .red, icon: "xmark.octagon.fill") }
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: connection.kind.icon).foregroundColor(connection.kind.color)
                Text(connection.name).font(.title2.weight(.semibold)).lineLimit(1)
            }
            ChipRow(chips: [state, (connection.kind.label, .secondary)] + depChip)
            Text(detail).font(.system(.caption, design: .monospaced)).foregroundColor(.secondary)
        }
    }

    private var depChip: [(String, Color)] {
        guard let dep = connection.dependsOn else { return [] }
        let up = connected || DBDependencies.isRunning(dep)
        return [("Needs \(DBDependencies.name(dep)) · \(up ? "running" : "stopped")", up ? .green : .orange)]
    }
}

/// Shared start-the-dependency logic for the Redis and MongoDB models.
@MainActor
class DBServerModelBase: ObservableObject {
    @Published var connection: DBConnection
    let manager: DBManager
    @Published var loading = false
    @Published var loadError: String?
    @Published var needsDependency = false
    @Published var startingDependency: String?
    @Published var serverVersion: String?
    /// Set by Disconnect: the view does not connect again by itself until Connect is pressed.
    @Published var disconnected = false

    init(connection: DBConnection, manager: DBManager) {
        self.connection = connection
        self.manager = manager
    }

    /// False (and needsDependency set) when the linked service is stopped and the port does not answer.
    func dependencyReady() async -> Bool {
        disconnected = false
        if let dep = connection.dependsOn, !(await DBDependencies.ready(dep, host: connection.host, port: connection.port)) {
            needsDependency = true
            return false
        }
        needsDependency = false
        return true
    }

    func recheckDependency() async {
        guard !isConnected, startingDependency == nil, let dep = connection.dependsOn else { return }
        let ready = await DBDependencies.ready(dep, host: connection.host, port: connection.port)
        if needsDependency == ready { needsDependency = !ready; if ready { loadError = nil } }
    }

    /// Clears what was read; stays disconnected until Connect.
    func disconnectBase() {
        disconnected = true
        serverVersion = nil
        loadError = nil
        needsDependency = false
    }

    /// Whether the subclass has data from the server (it is connected).
    var isConnected: Bool { serverVersion != nil && loadError == nil }

    func startDependency(then load: @escaping () async -> Void) async {
        guard let dep = connection.dependsOn else { await load(); return }
        startingDependency = "Starting \(DBDependencies.name(dep))"
        let ok = await DBDependencies.startAndWait(dep, host: connection.host, port: connection.port)
        if ok {
            needsDependency = false
            // The port opens a moment before the server accepts connections: keep trying for up to 45 s.
            startingDependency = "Waiting for \(DBDependencies.name(dep)) to accept connections"
            for _ in 0..<15 {
                await load()
                if isConnected { break }
                try? await Task.sleep(for: .seconds(3))
            }
            startingDependency = nil
        } else {
            startingDependency = nil
            loadError = "\(DBDependencies.name(dep)) started, but \(connection.address) did not answer within 90 seconds."
        }
    }
}

// MARK: - Redis

@MainActor
final class DBRedisModel: DBServerModelBase {
    struct Key: Identifiable, Hashable { let name: String; let type: String; let ttl: String; var id: String { name } }

    @Published var databases: [(index: Int, keys: Int)] = []
    @Published var db = 0
    @Published var pattern = "*"
    @Published var keys: [Key] = []
    @Published var selected: Key?
    @Published var value: DBRunOutput?
    @Published var command = ""
    @Published var commandOutput: DBRunOutput?
    @Published var running = false
    @Published var pendingCommand: [String]?

    override init(connection: DBConnection, manager: DBManager) {
        super.init(connection: connection, manager: manager)
        db = Int(connection.database) ?? 0
    }

    func load() async {
        loading = true
        defer { loading = false }
        guard await dependencyReady() else { return }
        let out = await manager.engine(["op": "databases"], on: connection, database: String(db))
        guard out.ok else { loadError = out.errorText ?? "Could not connect to \(connection.address)."; return }
        loadError = nil
        serverVersion = out.serverVersion
        databases = (out.resultSets.first?.rows ?? []).compactMap { r in
            guard let i = Int(Self.cell(r, 0)), let k = Int(Self.cell(r, 1)) else { return nil }
            return (i, k)
        }
        await loadKeys()
    }

    func loadKeys() async {
        let out = await manager.engine(["op": "keys", "pattern": pattern.isEmpty ? "*" : pattern], on: connection,
                                       database: String(db), maxRows: 5000)
        guard out.ok else { loadError = out.errorText; return }
        let rows: [[String?]] = out.resultSets.first?.rows ?? []
        keys = rows.map { Key(name: Self.cell($0, 0), type: Self.cell($0, 1), ttl: Self.cell($0, 2)) }
        if let s = selected, !keys.contains(s) { selected = nil; value = nil }
    }

    func disconnect() {
        disconnectBase()
        databases = []
        keys = []
        selected = nil
        value = nil
        commandOutput = nil
    }

    func open(_ key: Key) async {
        selected = key
        value = await manager.engine(["op": "get", "key": key.name], on: connection, database: String(db))
    }

    func switchDB(_ i: Int) async {
        db = i
        selected = nil
        value = nil
        await loadKeys()
    }

    /// Runs the typed command. Commands that change data wait for a confirm.
    func run(confirmed: Bool = false) async {
        let args = Self.split(command)
        guard let first = args.first else { return }
        if !confirmed, !Self.readOnly.contains(first.uppercased()) { pendingCommand = args; return }
        pendingCommand = nil
        running = true
        commandOutput = await manager.engine(["op": "cmd", "args": args], on: connection, database: String(db))
        running = false
        if !Self.readOnly.contains(first.uppercased()) { await loadKeys(); if let s = selected { await open(s) } }
    }

    static let readOnly: Set<String> = [
        "GET", "MGET", "STRLEN", "GETRANGE", "EXISTS", "TYPE", "TTL", "PTTL", "KEYS", "SCAN", "DBSIZE", "INFO", "PING",
        "HGET", "HMGET", "HGETALL", "HKEYS", "HVALS", "HLEN", "HEXISTS", "HSCAN", "LRANGE", "LLEN", "LINDEX",
        "SMEMBERS", "SCARD", "SISMEMBER", "SSCAN", "SRANDMEMBER", "ZRANGE", "ZRANGEBYSCORE", "ZREVRANGE", "ZCARD",
        "ZSCORE", "ZRANK", "ZCOUNT", "ZSCAN", "XRANGE", "XREVRANGE", "XLEN", "XINFO", "MEMORY", "OBJECT", "TIME",
        "CLIENT", "CONFIG", "SLOWLOG", "LASTSAVE", "ECHO", "RANDOMKEY", "DUMP", "JSON.GET", "BITCOUNT", "GETBIT",
    ]

    nonisolated static func cell(_ row: [String?], _ i: Int) -> String { i < row.count ? (row[i] ?? "") : "" }

    /// Splits a command line on spaces, keeping "quoted parts" together. Pure, so it is tested.
    nonisolated static func split(_ line: String) -> [String] {
        var out: [String] = [], cur = "", quote: Character?
        for ch in line {
            if let q = quote {
                if ch == q { quote = nil } else { cur.append(ch) }
            } else if ch == "\"" || ch == "'" {
                quote = ch
            } else if ch == " " || ch == "\t" {
                if !cur.isEmpty { out.append(cur); cur = "" }
            } else {
                cur.append(ch)
            }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }
}

struct DBRedisView: View {
    @ObservedObject var model: DBRedisModel
    @ObservedObject private var state = DBExplorerState.shared

    var body: some View {
        VStack(spacing: 0) {
            DBServerHeader(connection: model.connection, state: stateChip,
                           detail: (model.serverVersion.map { "\($0) · " } ?? "") + model.connection.address + " · db \(model.db)",
                           error: model.databases.isEmpty ? nil : model.loadError, connected: !model.databases.isEmpty) {
                if model.databases.isEmpty {
                    settingsTile("Connect", "bolt.horizontal") { Task { await model.load() } }
                } else {
                    settingsTile("Refresh", "arrow.clockwise") { Task { await model.load() } }
                    settingsTile("Disconnect", "bolt.horizontal.circle") { model.disconnect() }
                }
                settingsTile("Edit", "pencil") { state.editing = model.connection }
                settingsTile("Delete", "trash", tint: .red) { state.deleting = model.connection }
            }
            .padding(.horizontal, 24).padding(.vertical, 16)
            Divider()
            if model.databases.isEmpty {
                DBConnectState(connection: model.connection, connecting: model.loading, starting: model.startingDependency,
                               error: model.loadError, needsDependency: model.needsDependency,
                               connect: { Task { await model.load() } },
                               startDependency: { Task { await model.startDependency { await model.load() } } },
                               recheck: { await model.recheckDependency() })
            } else {
                HStack(spacing: 0) {
                    keyList.frame(width: 340)
                    Divider()
                    detailPane
                }
            }
        }
        .task { if model.databases.isEmpty && !model.disconnected { await model.load() } }
        .confirmAlert("Run a command that changes data?",
                      isPresented: Binding(get: { model.pendingCommand != nil }, set: { if !$0 { model.pendingCommand = nil } }),
                      message: "\(model.pendingCommand?.joined(separator: " ") ?? "") runs on \(model.connection.address), db \(model.db).",
                      action: "Run") { Task { await model.run(confirmed: true) } }
    }

    private var stateChip: (String, Color) {
        if model.loading { return ("Connecting", .orange) }
        if model.loadError != nil { return ("Cannot connect", .red) }
        return model.databases.isEmpty ? ("Not connected", .secondary) : ("Connected", .green)
    }

    private var keyList: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                SearchPicker(items: model.databases.map { PickItem(id: $0.index, title: "db \($0.index)", detail: "\($0.keys) keys") },
                             selection: Binding(get: { model.db }, set: { i in Task { await model.switchDB(i) } }),
                             placeholder: "db", icon: "square.stack.3d.up", minWidth: 150)
                Spacer()
                Text("\(model.keys.count) keys").font(.callout).foregroundColor(.secondary)
            }
            HStack(spacing: 6) {
                InputField("Pattern, e.g. user:*", text: $model.pattern, mono: true)
                    .onSubmit { Task { await model.loadKeys() } }
                Button { Task { await model.loadKeys() } } label: { Image(systemName: "magnifyingglass") }
                    .tip("Find keys")
            }
            List(model.keys, selection: Binding(get: { model.selected }, set: { k in if let k { Task { await model.open(k) } } })) { k in
                HStack(spacing: 8) {
                    Text(k.name).font(.system(.callout, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 6)
                    ChipRow(chips: [(k.type, .secondary)])
                    if k.ttl != "none" { Text(k.ttl).font(.caption).foregroundColor(.orange) }
                }
                .tag(k)
            }
            .listStyle(.plain)
        }
        .padding(12)
    }

    private var detailPane: some View {
        VStack(spacing: 0) {
            if let key = model.selected, let value = model.value {
                VStack(alignment: .leading, spacing: 6) {
                    Text(key.name).font(.system(.headline, design: .monospaced)).textSelection(.enabled).lineLimit(2)
                    ChipRow(chips: [(key.type, .secondary), (key.ttl == "none" ? "No expiry" : "Expires in \(key.ttl)", key.ttl == "none" ? .secondary : .orange)])
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16).padding(.vertical, 12)
                Divider()
                outputView(value)
            } else {
                Text("Pick a key to see its value.").foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    InputField("Command, e.g. HGETALL user:1", text: $model.command, mono: true)
                        .onSubmit { Task { await model.run() } }
                    Button { Task { await model.run() } } label: { Label("Run", systemImage: "play.fill") }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.command.trimmingCharacters(in: .whitespaces).isEmpty || model.running)
                }
                if let out = model.commandOutput { outputView(out).frame(height: 180) }
            }
            .padding(12)
        }
    }

    @ViewBuilder private func outputView(_ out: DBRunOutput) -> some View {
        if !out.ok, let e = out.errorText {
            Notice(e, color: .red, icon: "xmark.octagon.fill").padding(12)
            Spacer(minLength: 0)
        } else if let set = out.resultSets.first {
            DBResultGrid(set: set)
        } else {
            Text("No result.").foregroundColor(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - MongoDB

@MainActor
final class DBMongoModel: DBServerModelBase {
    @Published var databases: [String] = []
    @Published var collections: [String: [String]] = [:]
    @Published var expanded: Set<String> = []
    @Published var db: String?
    @Published var coll: String?
    @Published var filter = "{}"
    @Published var sort = ""
    @Published var limit = 100
    @Published var output: DBRunOutput?
    @Published var running = false
    @Published var asJSON = false

    func load() async {
        loading = true
        defer { loading = false }
        guard await dependencyReady() else { return }
        let out = await manager.engine(["op": "databases"], on: connection)
        guard out.ok else { loadError = out.errorText ?? "Could not connect to \(connection.address)."; return }
        loadError = nil
        serverVersion = out.serverVersion
        databases = (out.resultSets.first?.rows ?? []).compactMap { $0.first ?? nil }
        if !connection.database.isEmpty, databases.contains(connection.database) { await toggle(connection.database) }
    }

    func disconnect() {
        disconnectBase()
        databases = []
        collections = [:]
        expanded = []
        db = nil
        coll = nil
        output = nil
    }

    func toggle(_ db: String) async {
        if expanded.contains(db) { expanded.remove(db); return }
        expanded.insert(db)
        if collections[db] == nil {
            let out = await manager.engine(["op": "collections", "db": db], on: connection)
            collections[db] = (out.resultSets.first?.rows ?? []).compactMap { $0.first ?? nil }
        }
    }

    func open(_ db: String, _ coll: String) async {
        self.db = db
        self.coll = coll
        filter = "{}"
        sort = ""
        await run()
    }

    func run() async {
        guard let db, let coll else { return }
        running = true
        output = await manager.engine(["op": "find", "db": db, "coll": coll, "filter": filter, "sort": sort, "limit": limit],
                                      on: connection, maxRows: max(1, limit))
        running = false
    }
}

struct DBMongoView: View {
    @ObservedObject var model: DBMongoModel
    @ObservedObject private var state = DBExplorerState.shared

    var body: some View {
        VStack(spacing: 0) {
            DBServerHeader(connection: model.connection, state: stateChip,
                           detail: (model.serverVersion.map { "\($0) · " } ?? "") + model.connection.address,
                           error: model.databases.isEmpty ? nil : model.loadError, connected: !model.databases.isEmpty) {
                if model.databases.isEmpty {
                    settingsTile("Connect", "bolt.horizontal") { Task { await model.load() } }
                } else {
                    settingsTile("Refresh", "arrow.clockwise") { Task { model.collections = [:]; model.expanded = []; await model.load() } }
                    settingsTile("Disconnect", "bolt.horizontal.circle") { model.disconnect() }
                }
                settingsTile("Edit", "pencil") { state.editing = model.connection }
                settingsTile("Delete", "trash", tint: .red) { state.deleting = model.connection }
            }
            .padding(.horizontal, 24).padding(.vertical, 16)
            Divider()
            if model.databases.isEmpty {
                DBConnectState(connection: model.connection, connecting: model.loading, starting: model.startingDependency,
                               error: model.loadError, needsDependency: model.needsDependency,
                               connect: { Task { await model.load() } },
                               startDependency: { Task { await model.startDependency { await model.load() } } },
                               recheck: { await model.recheckDependency() })
            } else {
                HStack(spacing: 0) {
                    tree.frame(width: 300)
                    Divider()
                    queryPane
                }
            }
        }
        .task { if model.databases.isEmpty && !model.disconnected { await model.load() } }
    }

    private var stateChip: (String, Color) {
        if model.loading { return ("Connecting", .orange) }
        if model.loadError != nil { return ("Cannot connect", .red) }
        return model.databases.isEmpty ? ("Not connected", .secondary) : ("Connected", .green)
    }

    private var tree: some View {
        List {
            ForEach(model.databases, id: \.self) { db in
                HStack(spacing: 6) {
                    Image(systemName: model.expanded.contains(db) ? "chevron.down" : "chevron.right").font(.caption).foregroundColor(.secondary)
                    Image(systemName: "cylinder").foregroundColor(.green)
                    Text(db).font(.callout)
                    Spacer()
                }
                .frame(minHeight: 28).contentShape(Rectangle()).pointerStyle(.link)
                .onTapGesture { Task { await model.toggle(db) } }
                if model.expanded.contains(db) {
                    ForEach(model.collections[db] ?? [], id: \.self) { c in
                        HStack(spacing: 6) {
                            Image(systemName: "doc.on.doc").foregroundColor(.secondary)
                            Text(c).font(.system(.callout, design: .monospaced)).lineLimit(1)
                            Spacer()
                        }
                        .padding(.leading, 22).frame(minHeight: 26)
                        .background(model.db == db && model.coll == c ? Color.accentColor.opacity(0.15) : .clear)
                        .contentShape(Rectangle()).pointerStyle(.link)
                        .onTapGesture { Task { await model.open(db, c) } }
                    }
                }
            }
        }
        .listStyle(.plain)
    }

    private var queryPane: some View {
        VStack(spacing: 0) {
            if let db = model.db, let coll = model.coll {
                VStack(alignment: .leading, spacing: 10) {
                    Text("\(db).\(coll)").font(.system(.headline, design: .monospaced))
                    HStack(spacing: 8) {
                        InputField("Filter, e.g. { \"status\": \"active\" }", text: $model.filter, mono: true)
                            .onSubmit { Task { await model.run() } }
                        InputField("Sort, e.g. { \"_id\": -1 }", text: $model.sort, mono: true).frame(width: 220)
                            .onSubmit { Task { await model.run() } }
                        Stepper("Limit \(model.limit)", value: $model.limit, in: 10...5000, step: 50).fixedSize()
                        Button { Task { await model.run() } } label: { Label("Find", systemImage: "play.fill") }
                            .buttonStyle(.borderedProminent).disabled(model.running)
                    }
                    HStack {
                        if let out = model.output, out.ok, let set = out.resultSets.first {
                            Text("\(set.rows.count) of \(set.totalRows) documents · \(out.ms) ms").font(.callout).foregroundColor(.secondary)
                        }
                        Spacer()
                        Picker(selection: $model.asJSON) {
                            Text("Table").tag(false)
                            Text("JSON").tag(true)
                        } label: { EmptyView() }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                    }
                }
                .padding(12)
                Divider()
                if model.running {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let out = model.output {
                    if !out.ok, let e = out.errorText {
                        Notice(e, color: .red, icon: "xmark.octagon.fill").padding(12)
                        Spacer(minLength: 0)
                    } else if let set = out.resultSets.first {
                        if model.asJSON { jsonView(set) } else { DBResultGrid(set: set) }
                    }
                }
            } else {
                Text("Pick a collection on the left.").foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    /// Each document, pretty-printed, from the last ("document") column.
    private func jsonView(_ set: DBResultSet) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(Array(set.rows.enumerated()), id: \.offset) { _, row in
                    Text(Self.pretty(row.last.flatMap { $0 } ?? ""))
                        .font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
                }
            }
            .padding(12)
        }
    }

    nonisolated static func pretty(_ json: String) -> String {
        guard let d = json.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: d),
              let p = try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys]) else { return json }
        return String(decoding: p, as: UTF8.self)
    }
}
