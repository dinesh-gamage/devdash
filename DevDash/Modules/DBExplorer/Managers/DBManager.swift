//
//  DBManager.swift
//  DevDash
//
//  Saved connections (UserDefaults + Keychain) and query execution through the bundled
//  `dbquery` helper (Helpers/dbquery, Microsoft's go-mssqldb driver).
//

import Foundation
import Combine

@MainActor
final class DBManager: ObservableObject {
    @Published private(set) var connections: [DBConnection] = []

    /// Built into the app by the "Build dbquery" build phase.
    nonisolated static var helperURL: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/dbquery")
    }
    /// Rows kept per result set. The count is still exact beyond this.
    nonisolated static let maxRows = 50_000

    private let storageKey = "dbConnections"
    private let keychain = KeychainManager.shared
    /// Passwords read this session. The Keychain is read once per connection, not on every query.
    private var passwords: [UUID: String] = [:]

    init() {
        connections = StorageManager.shared.load(forKey: storageKey) ?? []
    }

    // MARK: - Connections

    /// Saves the connection. An empty password keeps the stored one.
    func save(_ connection: DBConnection, password: String) throws {
        if !password.isEmpty {
            try keychain.save(password, for: connection.passwordKey, context: BiometricAuthManager.shared.getAuthenticatedContext())
            passwords[connection.id] = password
        }
        if let index = connections.firstIndex(where: { $0.id == connection.id }) {
            connections[index] = connection
        } else {
            connections.append(connection)
        }
        StorageManager.shared.save(connections, forKey: storageKey)
    }

    func delete(_ connection: DBConnection) {
        try? keychain.delete(connection.passwordKey)
        passwords[connection.id] = nil
        connections.removeAll { $0.id == connection.id }
        StorageManager.shared.save(connections, forKey: storageKey)
    }

    // MARK: - Queries

    /// Runs a script (any number of statements and GO batches) in `database`.
    /// Cancelling the calling task stops the query; what was read so far is returned.
    func run(_ sql: String, on c: DBConnection, database: String?, password: String? = nil,
             maxRows: Int = DBManager.maxRows) async -> DBRunOutput {
        let helper = Self.helperURL.path
        guard FileManager.default.isExecutableFile(atPath: helper) else {
            return .failure("The dbquery helper is missing from the app. Build DevDash with Xcode or build-and-run.sh.")
        }
        if password == nil { await BiometricAuthManager.shared.waitUntilAuthenticated() }
        let secret: String
        do { secret = try password ?? storedPassword(c) } catch {
            if case KeychainError.itemNotFound = error {
                return .failure("No password saved for \(c.name). Edit the connection to add it.")
            }
            return .failure("Could not read the saved password for \(c.name): \(error.localizedDescription)")
        }
        markLocalSQLActive(c)

        var args = ["--host", c.host, "--port", String(c.port), "--user", c.user, "--max-rows", String(maxRows)]
        let db = database ?? c.database
        if !db.isEmpty { args += ["--database", db] }
        if c.trustServerCertificate { args.append("--trust-cert") }
        // The password goes in the environment, never in arguments.
        // Off the main thread: the first call runs a login shell to read the user's environment.
        let env = await Task.detached { ProcessEnvironment.shared.getEnvironment(additionalVars: ["DEVDASH_DB_PASSWORD": secret]) }.value
        let r = await ShellCommand.run(helper, args, env: env, input: Data(sql.utf8))
        guard let output = try? JSONDecoder().decode(DBRunOutput.self, from: Data(r.stdout.utf8)) else {
            return .failure(r.stderr.isEmpty ? "dbquery failed (exit \(r.exitCode))." : r.stderr)
        }
        return output
    }

    /// Redis or MongoDB: one JSON request to the helper, the same output document back. Login is optional.
    func engine(_ request: [String: Any], on c: DBConnection, database: String? = nil, password: String? = nil,
                maxRows: Int = DBManager.maxRows) async -> DBRunOutput {
        let helper = Self.helperURL.path
        guard FileManager.default.isExecutableFile(atPath: helper) else {
            return .failure("The dbquery helper is missing from the app. Build DevDash with Xcode or build-and-run.sh.")
        }
        if password == nil { await BiometricAuthManager.shared.waitUntilAuthenticated() }
        let secret = password ?? ((try? storedPassword(c)) ?? "")
        var args = ["--engine", c.kind.rawValue, "--host", c.host, "--port", String(c.port), "--max-rows", String(maxRows)]
        // Always pass the user: the helper's own default is "sa" (SQL Server), which MongoDB and Redis would try to log in as.
        args += ["--user", c.user]
        let db = database ?? c.database
        if !db.isEmpty { args += ["--database", db] }
        let input = (try? JSONSerialization.data(withJSONObject: request)) ?? Data()
        let env = await Task.detached { ProcessEnvironment.shared.getEnvironment(additionalVars: ["DEVDASH_DB_PASSWORD": secret]) }.value
        let r = await ShellCommand.run(helper, args, env: env, input: input)
        guard let output = try? JSONDecoder().decode(DBRunOutput.self, from: Data(r.stdout.utf8)) else {
            return .failure(r.stderr.isEmpty ? "dbquery failed (exit \(r.exitCode))." : r.stderr)
        }
        return output
    }

    /// The saved password, or "" when none is saved (after unlocking DevDash).
    func secret(for c: DBConnection) async -> String {
        await BiometricAuthManager.shared.waitUntilAuthenticated()
        return (try? storedPassword(c)) ?? ""
    }

    private func storedPassword(_ c: DBConnection) throws -> String {
        if let cached = passwords[c.id] { return cached }
        let value = try keychain.retrieve(c.passwordKey, context: BiometricAuthManager.shared.getAuthenticatedContext())
        passwords[c.id] = value
        return value
    }

    /// Rows of the first result set of a query the explorer builds itself, or nil on error.
    private func rows(_ sql: String, on c: DBConnection, database: String?) async -> [[String?]]? {
        let output = await run(sql, on: c, database: database, maxRows: 1_000_000)
        guard output.ok else { return nil }
        return output.resultSets.first?.rows ?? []
    }

    func databases(_ c: DBConnection) async -> [String]? {
        await rows("select name from sys.databases where state_desc = 'ONLINE' and has_dbaccess(name) = 1 order by name",
                   on: c, database: "master")?
            .compactMap { $0.first ?? nil }
    }

    func objects(_ c: DBConnection, database: String) async -> [DBObject]? {
        await rows("select TABLE_SCHEMA, TABLE_NAME, TABLE_TYPE from INFORMATION_SCHEMA.TABLES order by TABLE_SCHEMA, TABLE_NAME",
                   on: c, database: database)?
            .map { DBObject(database: database, schema: $0[0] ?? "", name: $0[1] ?? "", isView: $0[2] == "VIEW") }
    }

    /// Tables and views of every database the login can open, in one round trip (for search).
    func allObjects(_ c: DBConnection) async -> [DBObject]? {
        let sql = """
            declare @sql nvarchar(max);
            select @sql = string_agg(cast(N'select ' + quotename(name, '''') + N', TABLE_SCHEMA, TABLE_NAME, TABLE_TYPE from '
                + quotename(name) + N'.INFORMATION_SCHEMA.TABLES' as nvarchar(max)), N' union all ')
            from sys.databases where state_desc = 'ONLINE' and has_dbaccess(name) = 1;
            exec (@sql);
            """
        return await rows(sql, on: c, database: "master")?
            .map { DBObject(database: $0[0] ?? "", schema: $0[1] ?? "", name: $0[2] ?? "", isView: $0[3] == "VIEW") }
    }

    /// Every column of a database, keyed by `DBManager.key(schema:name:)`.
    func columns(_ c: DBConnection, database: String) async -> [String: [DBColumnInfo]]? {
        let sql = """
            select TABLE_SCHEMA, TABLE_NAME, COLUMN_NAME, DATA_TYPE, IS_NULLABLE from INFORMATION_SCHEMA.COLUMNS
            order by TABLE_SCHEMA, TABLE_NAME, ORDINAL_POSITION
            """
        guard let rows = await rows(sql, on: c, database: database) else { return nil }
        var result: [String: [DBColumnInfo]] = [:]
        for r in rows {
            result[Self.key(schema: r[0] ?? "", name: r[1] ?? ""), default: []]
                .append(DBColumnInfo(name: r[2] ?? "", type: r[3] ?? "", nullable: r[4] == "YES"))
        }
        return result
    }

    /// Stored procedures of a database (for EXEC autocomplete).
    func procedures(_ c: DBConnection, database: String) async -> [DBObject]? {
        await rows("select ROUTINE_SCHEMA, ROUTINE_NAME from INFORMATION_SCHEMA.ROUTINES where ROUTINE_TYPE = 'PROCEDURE' order by ROUTINE_SCHEMA, ROUTINE_NAME",
                   on: c, database: database)?
            .map { DBObject(database: database, schema: $0[0] ?? "", name: $0[1] ?? "", isView: false) }
    }

    nonisolated static func key(schema: String, name: String) -> String { "\(schema).\(name)".lowercased() }

    /// Tells stacks with the local SQL Server (and, until it is removed, `dev idle`) that SQL is in use.
    func markLocalSQLActive(_ c: DBConnection) {
        guard ["127.0.0.1", "localhost"].contains(c.host.lowercased()) else { return }
        StackManager.shared.noteActivity(port: c.port)
        guard c.port == 1433 else { return }
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/dev/sql.active")
        guard FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path) else { return }
        FileManager.default.createFile(atPath: url.path, contents: nil)
    }
}

// MARK: - SQL text helpers

enum SQLText {
    /// `[name]` with `]` escaped.
    nonisolated static func bracket(_ s: String) -> String { "[" + s.replacingOccurrences(of: "]", with: "]]") + "]" }

    /// Comments removed (good enough for keyword checks; string contents are not parsed).
    nonisolated static func withoutComments(_ sql: String) -> String {
        sql.replacing(/\/\*[\s\S]*?\*\//, with: " ").replacing(/--[^\n]*/, with: " ")
    }

    /// Lines that are only a `--` comment become empty (kept, so server "Line N" still matches the editor).
    nonisolated static func blankingLineComments(_ sql: String) -> String {
        sql.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces).hasPrefix("--") ? "" : $0 }
            .joined(separator: "\n")
    }

    /// Adds `-- ` after the indent of each non-blank line, or removes it when every one is already a comment.
    nonisolated static func toggledLineComments(_ block: String) -> (String, Bool) {
        var lines = block.components(separatedBy: "\n")
        let filled = lines.indices.filter { !lines[$0].trimmingCharacters(in: .whitespaces).isEmpty }
        guard !filled.isEmpty else { return (block, false) }
        let uncomment = filled.allSatisfy { lines[$0].trimmingCharacters(in: .whitespaces).hasPrefix("--") }
        for i in filled {
            let line = lines[i]
            let indent = line.prefix { $0 == " " || $0 == "\t" }
            var rest = line.dropFirst(indent.count)
            if uncomment {
                rest = rest.dropFirst(2)
                if rest.first == " " { rest = rest.dropFirst() }
            } else {
                rest = "-- " + rest
            }
            lines[i] = String(indent + rest)
        }
        return (lines.joined(separator: "\n"), true)
    }

    /// Statements that change data or schema. The UI asks before running these.
    nonisolated static func changesData(_ sql: String) -> Bool {
        withoutComments(sql).lowercased()
            .firstMatch(of: /\b(insert|update|delete|merge|drop|alter|truncate|create|exec|execute|grant|revoke|deny)\b/) != nil
    }
}
