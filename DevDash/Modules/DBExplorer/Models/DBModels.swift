//
//  DBModels.swift
//  DevDash
//

import Foundation
import SwiftUI

/// Servers the explorer can talk to.
enum DBKind: String, Codable, CaseIterable, Identifiable {
    case mssql, mongodb, redis
    var id: String { rawValue }
    var label: String {
        switch self { case .mssql: "SQL Server"; case .mongodb: "MongoDB"; case .redis: "Redis" }
    }
    var icon: String {
        switch self {
        case .mssql: "cylinder.split.1x2.fill"; case .mongodb: "leaf.fill"; case .redis: "bolt.horizontal.fill"
        }
    }
    var color: Color {
        switch self { case .mssql: .blue; case .mongodb: .green; case .redis: .red }
    }
    var defaultPort: Int {
        switch self { case .mssql: 1433; case .mongodb: 27017; case .redis: 6379 }
    }
    var defaultUser: String {
        switch self { case .mssql: "sa"; case .mongodb: ""; case .redis: "" }
    }
    /// User and password are optional (local MongoDB and Redis often run without).
    var optionalLogin: Bool { self == .mongodb || self == .redis }
}

/// Something a connection needs running first: a DevDash service, container or stack.
enum DBDependency: Codable, Hashable {
    case service(UUID)
    case container(UUID)
    case stack(UUID)
}

/// A saved connection. The password lives in the Keychain under `passwordKey`, never in this struct.
struct DBConnection: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var kind: DBKind = .mssql
    var host: String = "127.0.0.1"
    var port: Int = 1433
    var user: String = "sa"
    var database: String = ""
    var trustServerCertificate = true
    /// Started (after asking) when it is not running and the connection is opened.
    var dependsOn: DBDependency?

    var passwordKey: String { "db.\(id.uuidString)" }
    var address: String { "\(host):\(port)" }
}

// MARK: - Query output (the JSON printed by Helpers/dbquery)

struct DBColumn: Codable, Hashable {
    let name: String
    let type: String
    var title: String { name.isEmpty ? "(No column name)" : name }
}

/// One result set; a `nil` cell is SQL NULL.
struct DBResultSet: Codable {
    let batch: Int
    let columns: [DBColumn]
    let rows: [[String?]]
    let totalRows: Int
    var truncated: Bool { totalRows > rows.count }
}

struct DBMessage: Codable, Hashable {
    let kind: String   // info | rows | error
    let text: String
    let batch: Int
    var line: Int?
    var isError: Bool { kind == "error" }
}

struct DBRunOutput: Codable {
    var resultSets: [DBResultSet]
    var messages: [DBMessage]
    var batches: Int
    var database: String?
    var serverVersion: String?
    var ok: Bool
    var cancelled: Bool
    var ms: Int

    /// An output that never reached the server (missing helper, password, …).
    static func failure(_ text: String) -> DBRunOutput {
        DBRunOutput(resultSets: [], messages: [DBMessage(kind: "error", text: text, batch: 0)],
                    batches: 0, ok: false, cancelled: false, ms: 0)
    }

    var errorText: String? { messages.first(where: \.isError)?.text }
}

// MARK: - Schema

/// A table or view in the object tree.
struct DBObject: Identifiable, Hashable {
    let database: String
    let schema: String
    let name: String
    let isView: Bool
    var id: String { "\(database).\(schema).\(name)" }
    var displayName: String { "\(schema).\(name)" }
    /// `[schema].[name]`, safe to paste into SQL.
    var quoted: String { "\(SQLText.bracket(schema)).\(SQLText.bracket(name))" }
}

struct DBColumnInfo: Identifiable, Hashable {
    let name: String
    let type: String
    let nullable: Bool
    var id: String { name }
}
