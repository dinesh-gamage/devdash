//
//  DBResultsView.swift
//  DevDash
//
//  A tab's results: one segment per result set plus Messages, a grid, export/copy, and the footer.
//

import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct DBResultsView: View {
    @ObservedObject var tab: DBQueryTab

    var body: some View {
        if let output = tab.output {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Picker("", selection: $tab.selectedResult) {
                        ForEach(output.resultSets.indices, id: \.self) { i in
                            Text(output.resultSets.count == 1 ? "Results" : "Result \(i + 1)").tag(i)
                        }
                        Text(output.messages.contains(where: \.isError) ? "Messages ⚠︎" : "Messages").tag(output.resultSets.count)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    Spacer()
                    if output.resultSets.indices.contains(tab.selectedResult) {
                        let set = output.resultSets[tab.selectedResult]
                        Text(rowSummary(set)).font(.caption).foregroundColor(.secondary)
                        DBExportMenu(set: set, name: tab.title)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                Divider()
                if output.resultSets.indices.contains(tab.selectedResult) {
                    DBResultGrid(set: output.resultSets[tab.selectedResult])
                        .id("\(tab.id)-\(tab.selectedResult)-\(output.ms)")
                } else {
                    DBMessagesView(messages: output.messages)
                }
            }
        } else if tab.running {
            ProgressView("Running…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Text("Run with ⌘↩ or F5. Select text to run only that part.")
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func rowSummary(_ set: DBResultSet) -> String {
        "\(set.totalRows.formatted()) row\(set.totalRows == 1 ? "" : "s")"
            + (set.truncated ? " · showing the first \(set.rows.count.formatted())" : "")
    }
}

// MARK: - Grid

/// A result set as a table. NULL is dimmed; long values stay on one line with the full value in the tooltip.
/// ⌘C copies the selected rows as tab-separated text.
struct DBResultGrid: View {
    let set: DBResultSet
    @State private var selection = Set<Int>()

    private struct Row: Identifiable { let id: Int; let cells: [String?] }
    private struct Column: Identifiable { let id: Int; let title: String }

    var body: some View {
        let columns = set.columns.enumerated().map { Column(id: $0.offset, title: $0.element.title) }
        let rows = set.rows.enumerated().map { Row(id: $0.offset, cells: $0.element) }
        Table(rows, selection: $selection) {
            TableColumnForEach(columns) { column in
                TableColumn(column.title) { (row: Row) in
                    cell(column.id < row.cells.count ? row.cells[column.id] : nil)
                }
                .width(min: 40, ideal: 140)
            }
        }
        .font(.system(.body, design: .monospaced))
        .contextMenu(forSelectionType: Int.self) { ids in
            Button("Copy Row\(ids.count == 1 ? "" : "s")") { DBExport.copyText(set.tsv(rows: ids.sorted(), header: false)) }
            Button("Copy Row\(ids.count == 1 ? "" : "s") with Headers") { DBExport.copyText(set.tsv(rows: ids.sorted(), header: true)) }
        }
        .onCopyCommand {
            guard !selection.isEmpty else { return [] }
            return [NSItemProvider(object: set.tsv(rows: selection.sorted(), header: false) as NSString)]
        }
    }

    @ViewBuilder
    private func cell(_ value: String?) -> some View {
        if let value {
            Text(value.replacingOccurrences(of: "\n", with: " ⏎ "))
                .lineLimit(1)
                .help(String(value.prefix(2000)))
                .contextMenu { Button("Copy Value") { DBExport.copyText(value) } }
        } else {
            Text("NULL").italic().foregroundColor(.secondary)
        }
    }
}

struct DBMessagesView: View {
    let messages: [DBMessage]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                if messages.isEmpty { Text("Commands completed successfully.").foregroundColor(.secondary) }
                ForEach(Array(messages.enumerated()), id: \.offset) { _, m in
                    Text(m.text)
                        .foregroundColor(m.isError ? .red : (m.kind == "rows" ? .secondary : .primary))
                }
            }
            .font(.system(.body, design: .monospaced))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(10)
        }
    }
}

// MARK: - Export

struct DBExportMenu: View {
    let set: DBResultSet
    let name: String

    var body: some View {
        Menu {
            Button("Export CSV…") { DBExport.save(set.csv(), name: name, type: .commaSeparatedText) }
            Button("Export JSON…") { DBExport.save(set.json(), name: name, type: .json) }
            Divider()
            Button("Copy as Excel Table") { DBExport.copyText(set.tsv(rows: nil, header: true)) }
            Button("Copy as HTML Table") { DBExport.copyHTML(set.html(), plain: set.tsv(rows: nil, header: true)) }
        } label: {
            Label("Export", systemImage: "square.and.arrow.up")
        }
        .fixedSize()
        .help(set.truncated ? "Exports the \(set.rows.count.formatted()) rows that were kept" : "Export or copy all rows")
    }
}

enum DBExport {
    static func copyText(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// HTML for apps that paste rich tables (Mail, Confluence, Docs); plain text for the rest.
    static func copyHTML(_ html: String, plain: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.declareTypes([.html, .string], owner: nil)
        pb.setString(html, forType: .html)
        pb.setString(plain, forType: .string)
    }

    @MainActor
    static func save(_ text: String, name: String, type: UTType) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = name + "." + (type.preferredFilenameExtension ?? "txt")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }
}

extension DBResultSet {
    private var headers: [String] { columns.map(\.title) }

    /// RFC 4180 CSV. NULL is an empty field.
    func csv() -> String {
        func field(_ s: String?) -> String {
            guard let s else { return "" }
            return s.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" })
                ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s
        }
        return ([headers.map(field).joined(separator: ",")] + rows.map { $0.map(field).joined(separator: ",") })
            .joined(separator: "\r\n") + "\r\n"
    }

    /// An array of objects. Repeated or empty column names get a number so no value is lost.
    func json() -> String {
        var seen: [String: Int] = [:]
        let keys = columns.enumerated().map { i, c -> String in
            let base = c.name.isEmpty ? "column\(i + 1)" : c.name
            seen[base, default: 0] += 1
            return seen[base]! == 1 ? base : "\(base)_\(seen[base]!)"
        }
        let objects = rows.map { row in
            Dictionary(uniqueKeysWithValues: keys.enumerated().map { i, k in (k, row[i].map { $0 as Any } ?? NSNull()) })
        }
        let data = (try? JSONSerialization.data(withJSONObject: objects, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// Tab-separated, which Excel and Numbers paste as cells. Tabs and newlines inside values become spaces.
    func tsv(rows indexes: [Int]?, header: Bool) -> String {
        func field(_ s: String?) -> String {
            (s ?? "").replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
        }
        let picked = indexes.map { $0.filter(rows.indices.contains).map { rows[$0] } } ?? rows
        return ((header ? [headers.map(field).joined(separator: "\t")] : [])
            + picked.map { $0.map(field).joined(separator: "\t") }).joined(separator: "\n")
    }

    func html() -> String {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
        }
        let head = headers.map { "<th>\(esc($0))</th>" }.joined()
        let body = rows.map { "<tr>" + $0.map { "<td>\(esc($0 ?? ""))</td>" }.joined() + "</tr>" }.joined(separator: "\n")
        return "<table border=\"1\" cellspacing=\"0\" cellpadding=\"4\">\n<thead><tr>\(head)</tr></thead>\n<tbody>\n\(body)\n</tbody>\n</table>"
    }
}

// MARK: - Footer

/// Always-visible status line; the chevron opens details (server, batches, timing, messages, the SQL that ran).
struct DBFooterView: View {
    @ObservedObject var tab: DBQueryTab
    let connection: DBConnection
    @AppStorage("dbExplorer.footerExpanded") private var expanded = false

    var body: some View {
        VStack(spacing: 0) {
            if expanded, let output = tab.output { details(output) }
            Divider()
            HStack(spacing: 14) {
                status
                Spacer()
                Label("\(connection.user)@\(connection.address)", systemImage: "server.rack")
                Label(tab.database, systemImage: "cylinder")
                Button { withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() } } label: {
                    Image(systemName: expanded ? "chevron.down" : "chevron.up")
                }
                .buttonStyle(.plain)
                .disabled(tab.output == nil)
                .help("Details")
            }
            .font(.caption)
            .foregroundColor(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
        }
    }

    @ViewBuilder
    private var status: some View {
        if tab.running {
            HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("Running…") }
        } else if let o = tab.output {
            let rows = o.resultSets.reduce(0) { $0 + $1.totalRows }
            HStack(spacing: 14) {
                if o.cancelled {
                    Label("Cancelled", systemImage: "stop.circle").foregroundColor(.orange)
                } else if o.ok {
                    Label("Done", systemImage: "checkmark.circle").foregroundColor(.green)
                } else {
                    Label("Error", systemImage: "xmark.octagon").foregroundColor(.red)
                }
                Text("\(o.ms.formatted()) ms")
                Text("\(o.resultSets.count) result set\(o.resultSets.count == 1 ? "" : "s")")
                Text("\(rows.formatted()) row\(rows == 1 ? "" : "s")")
            }
        } else {
            Text("Ready")
        }
    }

    private func details(_ o: DBRunOutput) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                detail("Server", o.serverVersion ?? "—")
                detail("Started", tab.startedAt?.formatted(date: .omitted, time: .standard) ?? "—")
                detail("Batches", "\(o.batches)")
                detail("Database after run", o.database ?? "—")
                if let error = o.errorText { detail("Error", error).foregroundColor(.red) }
                detail("SQL", String(tab.ranSQL.prefix(4000)))
            }
            .font(.system(.caption, design: .monospaced))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
        }
        .frame(maxHeight: 180)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private func detail(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).foregroundColor(.secondary).frame(width: 130, alignment: .leading)
            Text(value)
        }
    }
}
