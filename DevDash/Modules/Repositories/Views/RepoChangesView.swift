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

/// A folder or file row in the changes tree. Single-child folder chains are joined ("src/app").
struct ChangeNode: Identifiable {
    let id: String
    let name: String
    let depth: Int
    let change: GitChange?
    let files: [String]      // every file path under a folder

    static func flatten(_ changes: [GitChange], collapsed: Set<String>) -> [ChangeNode] {
        final class Dir { var dirs: [String: Dir] = [:]; var files: [GitChange] = [] }
        let root = Dir()
        for c in changes {
            var d = root
            for part in c.path.split(separator: "/").dropLast().map(String.init) {
                if d.dirs[part] == nil { d.dirs[part] = Dir() }
                d = d.dirs[part]!
            }
            d.files.append(c)
        }
        func all(_ d: Dir) -> [String] { d.files.map(\.path) + d.dirs.values.flatMap(all) }
        var out: [ChangeNode] = []
        func walk(_ d: Dir, _ prefix: String, _ depth: Int) {
            for key in d.dirs.keys.sorted() {
                var name = key, sub = d.dirs[key]!, path = prefix + key
                while sub.files.isEmpty, sub.dirs.count == 1, let (k, next) = sub.dirs.first {
                    name += "/" + k; path += "/" + k; sub = next
                }
                out.append(ChangeNode(id: path + "/", name: name, depth: depth, change: nil, files: all(sub)))
                if !collapsed.contains(path + "/") { walk(sub, path + "/", depth + 1) }
            }
            for f in d.files.sorted(by: { $0.path < $1.path }) {
                out.append(ChangeNode(id: f.path, name: (f.path as NSString).lastPathComponent, depth: depth, change: f, files: [f.path]))
            }
        }
        walk(root, "", 0)
        return out
    }
}

struct RepoChangesView: View {
    let repo: Repository
    @ObservedObject private var state = RepositoriesState.shared
    @State private var changes: [GitChange] = []
    @State private var selected: GitChange?
    @State private var diff = ""
    @State private var loading = true
    @State private var collapsed: Set<String> = []
    @State private var included: Set<String> = []
    @State private var message = ""
    @State private var busy: String?

    private var path: String { repo.path ?? "" }

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Toggle("", isOn: Binding(get: { !changes.isEmpty && included.count == changes.count },
                                             set: { included = $0 ? Set(changes.map(\.path)) : [] }))
                        .toggleStyle(.checkbox).labelsHidden().help("Include all in the commit")
                    Text(changes.isEmpty ? "No changes" : "\(changes.count) changed file\(changes.count == 1 ? "" : "s")")
                        .font(.callout.weight(.semibold))
                    Spacer()
                    VariantButton(icon: "arrow.clockwise", variant: .secondary, tooltip: "Reload") { Task { await load() } }
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                Divider()
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(ChangeNode.flatten(changes, collapsed: collapsed)) { node($0).id($0.id) }
                        }
                        .padding(.vertical, 4)
                    }
                    // Up/Down: next file. Space: include it in the commit or not.
                    .listKeys(move: moveFile, space: {
                        guard let c = selected else { return }
                        if included.contains(c.path) { included.remove(c.path) } else { included.insert(c.path) }
                    })
                    .onChange(of: selected?.id) { _, _ in
                        if let id = ChangeNode.flatten(changes, collapsed: collapsed).first(where: { $0.change?.id == selected?.id })?.id {
                            proxy.scrollTo(id)
                        }
                    }
                }
                .overlay { if loading { ProgressView() } else if changes.isEmpty { Text("Working tree is clean").foregroundColor(.secondary) } }
                Divider()
                commitBox
            }
            .frame(minWidth: 240, idealWidth: 320, maxWidth: 460)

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

    private func node(_ n: ChangeNode) -> some View {
        let on = n.files.allSatisfy(included.contains)
        return HStack(spacing: 6) {
            Toggle("", isOn: Binding(get: { on }, set: { v in
                if v { included.formUnion(n.files) } else { included.subtract(n.files) }
            }))
            .toggleStyle(.checkbox).labelsHidden()
            if let c = n.change {
                Image(systemName: "doc").foregroundColor(.secondary).font(.caption)
                Text(n.name).font(.callout).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Text(c.label).font(.caption2.weight(.semibold)).foregroundColor(color(c))
            } else {
                Image(systemName: collapsed.contains(n.id) ? "chevron.right" : "chevron.down").font(.caption2).foregroundColor(.secondary).frame(width: 10)
                Image(systemName: "folder.fill").foregroundColor(.secondary).font(.caption)
                Text(n.name).font(.callout).foregroundColor(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Text("\(n.files.count)").font(.caption2).foregroundColor(.secondary)
            }
        }
        .padding(.leading, CGFloat(n.depth) * 14 + 10)
        .padding(.trailing, 10)
        .padding(.vertical, 3)
        .background(n.change != nil && n.change?.id == selected?.id ? Color.accentColor.opacity(0.2) : .clear)
        .contentShape(Rectangle())
        .pointerStyle(.link).onTapGesture {
            if let c = n.change { select(c) }
            else if collapsed.contains(n.id) { collapsed.remove(n.id) } else { collapsed.insert(n.id) }
        }
        .contextMenu {
            if let c = n.change {
                Button("Open in VS Code") { openFile(c) }
                Button("Show in Finder") { reveal(c.path) }
                Button("Copy Path") { copyToPasteboard(c.path) }
            }
        }
    }

    private var commitBox: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Commit message", text: $message, axis: .vertical)
                .lineLimit(2...5).textFieldStyle(.roundedBorder)
            HStack {
                if let busy { ProgressView().controlSize(.small); Text(busy).font(.caption).foregroundColor(.secondary) }
                Spacer()
                Button("Commit \(included.count) File\(included.count == 1 ? "" : "s")") { Task { await commit() } }
                    .disabled(included.isEmpty || message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy != nil)
                    .help("Commits only the ticked files")
            }
        }
        .padding(10)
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
        let old = Set(changes.map(\.path))
        changes = await GitService.changes(path)
        // New files start ticked; files the user unticked stay unticked.
        included = included.intersection(changes.map(\.path)).union(changes.map(\.path).filter { !old.contains($0) })
        loading = false
        if let s = selected, let again = changes.first(where: { $0.id == s.id }) { select(again) } else { select(changes.first) }
    }

    private func commit() async {
        let picked = changes.filter { included.contains($0.path) }
        busy = "Committing…"
        do {
            try await GitService.commit(path, message: message.trimmingCharacters(in: .whitespacesAndNewlines),
                                        files: picked.map(\.path), oldPaths: picked.compactMap(\.oldPath))
            message = ""
            state.toastQueue.enqueue(message: "Committed \(included.count) file\(included.count == 1 ? "" : "s")")
        } catch { state.alertQueue.enqueue(title: "Commit Failed", message: error.localizedDescription) }
        busy = nil
        await load()
    }

    private func moveFile(_ by: Int) {
        let files = ChangeNode.flatten(changes, collapsed: collapsed).compactMap(\.change)
        let i = selected.flatMap { s in files.firstIndex { $0.id == s.id } }
        if let j = stepIndex(i, by: by, count: files.count) { select(files[j]) }
    }

    private func select(_ c: GitChange?) {
        selected = c
        diff = ""
        guard let c else { return }
        Task { diff = await GitService.diff(path, c) }
    }

    private func reveal(_ rel: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: (path as NSString).appendingPathComponent(rel))])
    }

    private func openFile(_ c: GitChange) {
        let file = (path as NSString).appendingPathComponent(c.path)
        if !VSCode.open([file]) { state.alertQueue.enqueue(title: "VS Code Not Found", message: "Install Visual Studio Code to open files from here.") }
    }
}

/// Unified diff with added lines green, removed lines red, hunk headers blue.
struct DiffText: View {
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
