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
    @FocusState private var messageFocused: Bool
    @State private var wide = false

    private var path: String { repo.path ?? "" }

    var body: some View {
        HSplitView {
            if !wide {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    let all = !changes.isEmpty && included.count == changes.count
                    CheckBox(on: all, size: 16)
                        .contentShape(Rectangle())
                        .pointerStyle(.link).onTapGesture { included = all ? [] : Set(changes.map(\.path)) }
                        .tip("Include all in the commit")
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

            }
            VStack(spacing: 0) {
                if let c = selected {
                    HStack {
                        Text(c.path).font(.system(.callout, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                        if let old = c.oldPath { Text("from \(old)").font(.caption).foregroundColor(.secondary) }
                        Spacer()
                        Button { withAnimation(.easeInOut(duration: 0.18)) { wide.toggle() } } label: {
                            Label(wide ? "Show Files" : "Full View", systemImage: wide ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        }
                        .keyboardShortcut(.escape, modifiers: wide ? [] : [.command, .shift, .option, .control])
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
        let isSel = n.change != nil && n.change?.id == selected?.id
        return HStack(spacing: 8) {
            CheckBox(on: on, size: 16)
                .contentShape(Rectangle())
                .pointerStyle(.link).onTapGesture {
                    if on { included.subtract(n.files) } else { included.formUnion(n.files) }
                }
            if let c = n.change {
                Text(n.name).font(.callout).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 6)
                StatusLetter(change: c)
            } else {
                Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundColor(.secondary)
                    .rotationEffect(.degrees(collapsed.contains(n.id) ? 0 : 90)).frame(width: 10)
                Image(systemName: "folder").foregroundColor(.secondary).font(.caption)
                Text(n.name).font(.callout).foregroundColor(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 6)
                Text("\(n.files.count)").font(.caption).foregroundColor(.secondary.opacity(0.7))
            }
        }
        .padding(.leading, CGFloat(n.depth) * 16 + 10)
        .padding(.trailing, 10)
        .frame(minHeight: 30)
        .background(isSel ? Color.accentColor.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .padding(.horizontal, 6)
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
        HStack(alignment: .bottom, spacing: 10) {
            TextField("Commit message", text: $message, axis: .vertical)
                .lineLimit(3...8)
                .textFieldStyle(.plain).font(.body)
                .focused($messageFocused)
                .padding(.horizontal, 10).padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(NSColor.textBackgroundColor).opacity(0.6), in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7)
                    .stroke(messageFocused ? Color.accentColor : Color.primary.opacity(0.18), lineWidth: messageFocused ? 1.5 : 1))
            VStack(alignment: .trailing, spacing: 6) {
                if let busy { HStack(spacing: 6) { ProgressView().controlSize(.small); Text(busy).font(.caption).foregroundColor(.secondary) } }
                Button("Commit \(included.count)") { Task { await commit() } }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(included.isEmpty || message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy != nil)
                    .tip("Commits only the ticked files (⌘Return)")
            }
        }
        .padding(12)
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
/// Single-letter change status in a small coloured badge; the full word on hover.
struct StatusLetter: View {
    let change: GitChange
    var body: some View {
        let (letter, color): (String, Color) = {
            switch change.label {
            case "New": ("N", .green)
            case "Added": ("A", .green)
            case "Deleted": ("D", .red)
            case "Renamed": ("R", .secondary)
            case "Conflict": ("U", .orange)
            default: ("M", .accentColor)
            }
        }()
        return Text(letter).font(.caption.monospaced().weight(.bold)).foregroundColor(color)
            .frame(width: 18, height: 18)
            .background(color.opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
            .tip(change.label)
    }
}

/// Unified diff with old/new line numbers. File headers are hidden; each hunk starts with a thin band.
/// Lines never wrap: scroll sideways for long ones.
struct DiffText: View {
    let text: String

    private struct Line: Identifiable {
        enum Kind { case hunk, add, del, ctx, note }
        let id: Int
        let kind: Kind
        let old: Int?
        let new: Int?
        let text: String
    }

    private var lines: [Line] {
        rawLines.map { Line(id: $0.id, kind: $0.kind, old: $0.old, new: $0.new, text: $0.text.replacingOccurrences(of: "\t", with: "    ")) }
    }

    private static let charWidth: CGFloat =
        ("M" as NSString).size(withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)]).width

    private var rawLines: [Line] {
        var out: [Line] = []
        var o = 0, n = 0, inHunk = false
        for (i, raw) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let l = String(raw)
            if l.hasPrefix("@@") {
                // @@ -a,b +c,d @@ context
                let parts = l.split(separator: " ")
                if parts.count > 2 {
                    o = Int(parts[1].dropFirst().split(separator: ",").first ?? "") ?? 0
                    n = Int(parts[2].dropFirst().split(separator: ",").first ?? "") ?? 0
                }
                let ctx = l.components(separatedBy: "@@").dropFirst(2).joined(separator: "@@").trimmingCharacters(in: .whitespaces)
                out.append(Line(id: i, kind: .hunk, old: nil, new: nil, text: ctx.isEmpty ? "Lines \(o)–" : ctx))
                inHunk = true
                continue
            }
            guard inHunk else {
                if l.hasPrefix("Binary files") || l.hasPrefix("new file") || l.hasPrefix("deleted file") { out.append(Line(id: i, kind: .note, old: nil, new: nil, text: l)) }
                continue
            }
            if l.hasPrefix("diff --git") { inHunk = false; continue }
            if l.hasPrefix("\\") { out.append(Line(id: i, kind: .note, old: nil, new: nil, text: String(l.dropFirst(2)))); continue }
            if l.hasPrefix("+") { out.append(Line(id: i, kind: .add, old: nil, new: n, text: String(l.dropFirst()))); n += 1 }
            else if l.hasPrefix("-") { out.append(Line(id: i, kind: .del, old: o, new: nil, text: String(l.dropFirst()))); o += 1 }
            else if l.isEmpty && i == text.split(separator: "\n", omittingEmptySubsequences: false).count - 1 { continue }
            else { out.append(Line(id: i, kind: .ctx, old: o, new: n, text: String(l.dropFirst()))); o += 1; n += 1 }
        }
        // Untracked files come as plain text (no hunks): show them as all added.
        if out.isEmpty && !text.isEmpty && !text.hasPrefix("diff") {
            return text.split(separator: "\n", omittingEmptySubsequences: false).enumerated().map {
                Line(id: $0.offset, kind: .add, old: nil, new: $0.offset + 1, text: String($0.element))
            }
        }
        return out
    }

    var body: some View {
        let ls = lines
        let longest = ls.map(\.text.count).max() ?? 0
        // Gutter (two number columns, sign) plus the longest line.
        let contentWidth = CGFloat(longest) * Self.charWidth + 44 + 44 + 28 + 40
        GeometryReader { geo in
            ScrollView([.vertical, .horizontal]) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(ls) { row($0, first: ls.first?.id) }
                }
                .padding(.bottom, 12)
                .frame(width: max(geo.size.width, contentWidth), alignment: .leading)
                .textSelection(.enabled)
            }
        }
        .background(Color(NSColor.textBackgroundColor).opacity(0.35))
        .overlay { if text.isEmpty { ProgressView() } }
    }

    @ViewBuilder
    private func row(_ l: Line, first: Int?) -> some View {
        switch l.kind {
        case .hunk:
            HStack(spacing: 8) {
                Image(systemName: "ellipsis").font(.caption2)
                Text(l.text).lineLimit(1).fixedSize()
            }
            .font(.system(.caption, design: .monospaced)).foregroundColor(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(Color.accentColor.opacity(0.08))
            .padding(.top, l.id == first ? 0 : 8)
        case .note:
            Text(l.text).font(.caption).italic().foregroundColor(.secondary)
                .padding(.horizontal, 12).padding(.vertical, 4)
        default:
            let (tint, sign): (Color, String) = l.kind == .add ? (.green, "+") : l.kind == .del ? (.red, "−") : (.clear, " ")
            HStack(spacing: 0) {
                Text(l.old.map(String.init) ?? "").frame(width: 44, alignment: .trailing)
                Text(l.new.map(String.init) ?? "").frame(width: 44, alignment: .trailing)
                Text(sign).foregroundColor(tint == .clear ? .secondary : tint).frame(width: 22)
                    .padding(.leading, 6)
                Text(l.text.isEmpty ? " " : l.text).foregroundColor(.primary).fixedSize()
                    .padding(.trailing, 16)
            }
            .font(.system(size: 12, design: .monospaced))
            .foregroundColor(.secondary.opacity(0.7))
            .padding(.vertical, 1.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(tint.opacity(0.13))
        }
    }
}
