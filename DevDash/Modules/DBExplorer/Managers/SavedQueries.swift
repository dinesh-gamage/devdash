//
//  SavedQueries.swift
//  DevDash
//
//  Saved queries are plain .sql files in ~/Library/Application Support/DevDash/Queries,
//  shared by all connections, so they can also be opened in any editor.
//

import Foundation
import Combine
import AppKit

struct SavedQuery: Identifiable, Hashable {
    let url: URL
    var id: URL { url }
    var name: String { url.deletingPathExtension().lastPathComponent }
}

@MainActor
final class SavedQueries: ObservableObject {
    static let shared = SavedQueries()

    @Published private(set) var all: [SavedQuery] = []

    let folder: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("DevDash/Queries", isDirectory: true)

    private init() { reload() }

    func reload() {
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        all = urls.filter { $0.pathExtension == "sql" }.map(SavedQuery.init)
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func text(of query: SavedQuery) -> String? { try? String(contentsOf: query.url, encoding: .utf8) }

    /// Writes `text` under `name` (overwriting a query of that name) and returns its URL.
    func save(_ text: String, name: String) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = fileURL(for: name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        reload()
        return url
    }

    func write(_ text: String, to url: URL) throws {
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    func rename(_ query: SavedQuery, to name: String) throws -> URL {
        let url = fileURL(for: name)
        try FileManager.default.moveItem(at: query.url, to: url)
        reload()
        return url
    }

    /// Moves the file to the Trash, so a delete can be undone in Finder.
    func delete(_ query: SavedQuery) throws {
        try FileManager.default.trashItem(at: query.url, resultingItemURL: nil)
        reload()
    }

    func reveal(_ query: SavedQuery) { NSWorkspace.shared.activateFileViewerSelecting([query.url]) }

    private func fileURL(for name: String) -> URL {
        let clean = name.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return folder.appendingPathComponent(clean).appendingPathExtension("sql")
    }
}
