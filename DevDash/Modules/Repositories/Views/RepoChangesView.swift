//
//  RepoChangesView.swift
//  DevDash
//
//  Uncommitted changes: the file list on the left, the diff on the right. Read only.
//  Also the VS Code helpers (open a folder, file or .code-workspace; find workspaces for a repo).
//

import SwiftUI
import AppKit

enum VSCode {
    static var appURL: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.microsoft.VSCode") }

    /// Opens paths in VS Code. False when VS Code is not installed.
    @discardableResult
    static func open(_ paths: [String]) -> Bool {
        guard let app = appURL else { return false }
        NSWorkspace.shared.open(paths.map { URL(fileURLWithPath: $0) }, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        return true
    }

    /// The repo's linked workspace if it still exists, else the folder.
    static func target(for r: Repository) -> String? {
        if let w = r.workspace, FileManager.default.fileExists(atPath: w) { return w }
        return r.path
    }

    /// .code-workspace files in the repo folder, and in its parent folder when they name the repo's folder.
    static func workspaces(for r: Repository) -> [String] {
        guard let path = r.path else { return [] }
        let fm = FileManager.default
        let name = (path as NSString).lastPathComponent
        func files(_ dir: String) -> [String] {
            ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasSuffix(".code-workspace") }
                .map { (dir as NSString).appendingPathComponent($0) }
        }
        let parent = (path as NSString).deletingLastPathComponent
        let fromParent = files(parent).filter { f in
            guard let text = try? String(contentsOfFile: f, encoding: .utf8) else { return false }
            return text.contains("\"\(name)\"") || text.contains("/\(name)\"") || text.contains(path)
        }
        return files(path) + fromParent
    }
}

struct RepoChangesView: View {
    let repo: Repository
    @ObservedObject private var state = RepositoriesState.shared
    @State private var changes: [GitChange] = []
    @State private var selected: GitChange?
    @State private var diff = ""
    @State private var loading = true

    private var path: String { repo.path ?? "" }

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                HStack {
                    Text(changes.isEmpty ? "No changes" : "\(changes.count) changed file\(changes.count == 1 ? "" : "s")")
                        .font(.callout.weight(.semibold))
                    Spacer()
                    VariantButton(icon: "arrow.clockwise", variant: .secondary, tooltip: "Reload") { Task { await load() } }
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                Divider()
                List(changes, selection: Binding(get: { selected?.id }, set: { id in select(changes.first { $0.id == id }) })) { c in
                    HStack(spacing: 8) {
                        Text(c.label).font(.caption2.weight(.semibold)).foregroundColor(color(c)).frame(width: 58, alignment: .leading)
                        VStack(alignment: .leading, spacing: 1) {
                            Text((c.path as NSString).lastPathComponent).font(.callout).lineLimit(1)
                            let dir = (c.path as NSString).deletingLastPathComponent
                            if !dir.isEmpty { Text(dir).font(.caption2).foregroundColor(.secondary).lineLimit(1).truncationMode(.head) }
                        }
                    }
                    .tag(c.id)
                    .contextMenu {
                        Button("Open in VS Code") { openFile(c) }
                        Button("Show in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: (path as NSString).appendingPathComponent(c.path))])
                        }
                        Button("Copy Path") { copyToPasteboard(c.path) }
                    }
                }
                .listStyle(.sidebar)
                .overlay { if loading { ProgressView() } else if changes.isEmpty { Text("Working tree is clean").foregroundColor(.secondary) } }
            }
            .frame(minWidth: 220, idealWidth: 280, maxWidth: 420)

            VStack(spacing: 0) {
                if let c = selected {
                    HStack {
                        Text(c.path).font(.system(.callout, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                        if let old = c.oldPath { Text("from \(old)").font(.caption).foregroundColor(.secondary) }
                        Spacer()
                        Button { openFile(c) } label: { Label("Open in VS Code", systemImage: "chevron.left.forwardslash.chevron.right") }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    Divider()
                    DiffText(text: diff)
                } else {
                    Text(changes.isEmpty ? "" : "Select a file to see what changed").foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(minWidth: 300, maxWidth: .infinity)
        }
        .task { await load() }
    }

    private func color(_ c: GitChange) -> Color {
        switch c.label {
        case "New", "Added": .green
        case "Deleted": .red
        case "Conflict": .orange
        default: .accentColor
        }
    }

    private func load() async {
        loading = true
        changes = await GitService.changes(path)
        loading = false
        if let s = selected, let again = changes.first(where: { $0.id == s.id }) { select(again) } else { select(changes.first) }
    }

    private func select(_ c: GitChange?) {
        selected = c
        diff = ""
        guard let c else { return }
        Task { diff = await GitService.diff(path, c) }
    }

    private func openFile(_ c: GitChange) {
        let file = (path as NSString).appendingPathComponent(c.path)
        if !VSCode.open([file]) { state.alertQueue.enqueue(title: "VS Code Not Found", message: "Install Visual Studio Code to open files from here.") }
    }
}

/// Unified diff with added lines green, removed lines red, hunk headers blue.
private struct DiffText: View {
    let text: String

    var body: some View {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        ScrollView([.vertical, .horizontal]) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line.isEmpty ? " " : String(line))
                        .font(.system(.caption, design: .monospaced))
                        .foregroundColor(fg(line))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .background(bg(line))
                }
            }
            .padding(.vertical, 6)
            .textSelection(.enabled)
        }
        .overlay { if text.isEmpty { ProgressView() } }
    }

    private func isMeta(_ l: Substring) -> Bool { l.hasPrefix("diff ") || l.hasPrefix("index ") || l.hasPrefix("+++") || l.hasPrefix("---") || l.hasPrefix("new file") || l.hasPrefix("deleted file") }
    private func fg(_ l: Substring) -> Color {
        if isMeta(l) { return .secondary }
        if l.hasPrefix("@@") { return .blue }
        return .primary
    }
    private func bg(_ l: Substring) -> Color {
        if isMeta(l) { return .clear }
        if l.hasPrefix("+") { return Color.green.opacity(0.15) }
        if l.hasPrefix("-") { return Color.red.opacity(0.15) }
        return .clear
    }
}
