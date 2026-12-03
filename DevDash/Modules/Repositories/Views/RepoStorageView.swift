//
//  RepoStorageView.swift
//  DevDash
//
//  Where a repository's disk space goes: one bar split by kind (code, git history, dependencies, build
//  output, ignored, new files), each part explained, with its own action. Free Up Space removes
//  branches, tags, remote branches, leftovers, dependencies and build output in one go.
//

import SwiftUI
import AppKit

struct RepoStorageView: View {
    let repo: Repository
    @ObservedObject private var state = RepositoriesState.shared
    @State private var report: StorageReport?
    @State private var busy: String?
    @State private var showFree = false
    @State private var trashKind: StorageReport.Kind?

    private var path: String { repo.path ?? "" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    if let r = report {
                        Text(r.totalBytes.bytesText).font(.title.weight(.semibold).monospacedDigit())
                        Text("on disk").foregroundColor(.secondary)
                    } else {
                        Text("Storage").font(AppTheme.h3)
                    }
                    if let busy { ProgressView().controlSize(.small); Text(busy).font(.caption).foregroundColor(.secondary) }
                    Spacer()
                    Button { showFree = true } label: { Label("Free Up Space…", systemImage: "externaldrive.badge.minus") }
                        .disabled(report == nil || busy != nil)
                    VariantButton(icon: "arrow.clockwise", variant: .secondary, tooltip: "Measure again") { Task { await analyze() } }
                }
                if let r = report {
                    if !r.gitDirInside {
                        Label("This folder is a worktree. Its Git history is in \(r.gitDir), shared with \(r.worktrees - 1) other worktree\(r.worktrees == 2 ? "" : "s").",
                              systemImage: "info.circle")
                            .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    bar(r)
                    VStack(spacing: 0) {
                        ForEach(r.parts) { part in
                            partRow(part, of: r.totalBytes)
                            Divider()
                        }
                    }
                    largest("Largest files in history", r.historyLargest,
                            "Committed on some branch at some point. They stay in Git history even after deletion. Removing them needs a history rewrite (git filter-repo), and everyone must clone again.",
                            history: true)
                    largest("Largest files in the folder", r.folderLargest, "Outside .git and dependency folders.", history: false)
                } else if busy == nil {
                    Text("Not measured yet").foregroundColor(.secondary)
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task { await analyze() }
        .sheet(isPresented: $showFree) {
            if let r = report { FreeUpSpaceSheet(repo: repo, report: r) { Task { await analyze() } } }
        }
        .alert(item: $trashKind) { k in
            Alert(title: Text("Move \(k.title.lowercased()) to the Trash?"),
                  message: Text((report?.part(k)?.items.map(\.path).prefix(8).joined(separator: "\n") ?? "")
                                + "\n\n" + (k == .dependencies ? "Install again to restore them." : "Build again to make them.")),
                  primaryButton: .destructive(Text("Move to Trash")) { Task { await trash(k) } }, secondaryButton: .cancel())
        }
    }

    // MARK: Parts

    private func bar(_ r: StorageReport) -> some View {
        GeometryReader { g in
            HStack(spacing: 1) {
                ForEach(r.parts) { p in
                    Rectangle().fill(p.kind.color.opacity(0.75))
                        .frame(width: max(2, g.size.width * CGFloat(p.bytes) / CGFloat(max(1, r.totalBytes))))
                        .help("\(p.kind.title): \(p.bytes.bytesText)")
                }
                Spacer(minLength: 0)
            }
        }
        .frame(height: 14)
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }

    private func partRow(_ p: StorageReport.Part, of total: Int64) -> some View {
        PartRow(part: p, total: total, root: path) {
            switch p.kind {
            case .loose:
                Button("Compact") { Task { await compact() } }.disabled(busy != nil)
            case .dependencies, .build:
                Button("Move to Trash") { trashKind = p.kind }.disabled(busy != nil)
            default:
                EmptyView()
            }
        }
    }

    private func largest(_ title: String, _ items: [StorageReport.Item], _ hint: String, history: Bool) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 6) {
                Text(hint).font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                if items.isEmpty { Text("None over 512 KB").font(.callout).foregroundColor(.secondary) }
                ForEach(items) { item in
                    HStack(spacing: 10) {
                        Text(item.bytes.bytesText).font(.caption.monospacedDigit()).frame(width: 70, alignment: .trailing)
                        Text(item.path).font(.system(.caption, design: .monospaced)).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        if item.removed { Badge("not in the code now", variant: .warning) }
                        Spacer()
                        if !history {
                            Button { reveal(item.path) } label: { Image(systemName: "folder") }
                                .buttonStyle(.plain).foregroundColor(.secondary).help("Show in Finder")
                        }
                    }
                }
            }
            .padding(.top, 6)
        } label: {
            Text(title).font(AppTheme.h3)
        }
    }

    // MARK: Actions

    private func analyze() async {
        busy = "Measuring…"
        report = await GitService.storage(path)
        busy = nil
    }

    private func compact() async {
        busy = "Compacting…"
        let freed = await GitService.cleanUp(path)
        state.toastQueue.enqueue(message: "Compact freed \(freed.bytesText)")
        await analyze()
    }

    private func trash(_ k: StorageReport.Kind) async {
        guard let items = report?.part(k)?.items else { return }
        busy = "Moving to Trash…"
        let errors = FreeUpSpaceSheet.trash(items.map(\.path), in: path)
        if !errors.isEmpty { state.alertQueue.enqueue(title: "Some Items Were Not Moved", message: errors.joined(separator: "\n")) }
        state.toastQueue.enqueue(message: "Moved to Trash. Empty the Trash to free the space.")
        await analyze()
    }

    private func reveal(_ rel: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: (path as NSString).appendingPathComponent(rel))])
    }
}

/// One kind of space: colour, name, size, share, explanation, its paths (folded) and an action.
private struct PartRow<Action: View>: View {
    let part: StorageReport.Part
    let total: Int64
    let root: String
    @ViewBuilder let action: () -> Action
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Circle().fill(part.kind.color.opacity(0.75)).frame(width: 10, height: 10)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(part.kind.title).font(.callout.weight(.semibold))
                        if !part.items.isEmpty {
                            Button { withAnimation(.easeInOut(duration: 0.15)) { open.toggle() } } label: {
                                Text(open ? "Hide \(part.items.count)" : "Show \(part.items.count)").font(.caption)
                            }
                            .buttonStyle(.link)
                        }
                    }
                    Text(part.kind.hint).font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                action()
                Text("\(Int((Double(part.bytes) / Double(max(1, total)) * 100).rounded()))%")
                    .font(.caption.monospacedDigit()).foregroundColor(.secondary).frame(width: 40, alignment: .trailing)
                Text(part.bytes.bytesText).font(.callout.monospacedDigit()).frame(width: 80, alignment: .trailing)
            }
            if open {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(part.items.prefix(40)) { item in
                        HStack(spacing: 10) {
                            Text(item.bytes.bytesText).font(.caption.monospacedDigit()).foregroundColor(.secondary).frame(width: 70, alignment: .trailing)
                            Text(item.path).font(.system(.caption, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: (root as NSString).appendingPathComponent(item.path))])
                            } label: { Image(systemName: "folder") }
                            .buttonStyle(.plain).foregroundColor(.secondary).help("Show in Finder")
                        }
                    }
                    if part.items.count > 40 { Text("and \(part.items.count - 40) more").font(.caption).foregroundColor(.secondary) }
                }
                .padding(.leading, 20)
            }
        }
        .padding(.vertical, 10)
    }
}

// MARK: - Free up space

/// Everything that frees space, in one place. Protected and current branches are never touched.
/// Branches with commits on no remote need the word "delete" typed first.
struct FreeUpSpaceSheet: View {
    @Environment(\.dismiss) private var dismiss
    let repo: Repository
    let report: StorageReport
    let onDone: () -> Void

    @State private var branches: [String] = []
    @State private var unpushed: [String: Int] = [:]
    @State private var tags: [String] = []
    @State private var remoteRefs: [String] = []
    @State private var loaded = false

    @State private var delBranches = false
    @State private var delTags = false
    @State private var delRemote = false
    @State private var compact = true
    @State private var trashDeps = false
    @State private var trashBuild = false
    @State private var typed = ""
    @State private var working: String?

    private var path: String { repo.path ?? "" }
    private var manager: RepositoryManager { RepositoriesState.shared.manager }
    private var risky: [String] { branches.filter { (unpushed[$0] ?? 0) > 0 } }
    private var needsTyping: Bool { delBranches && !risky.isEmpty }
    private var removesRefs: Bool { (delBranches && !branches.isEmpty) || (delTags && !tags.isEmpty) || (delRemote && !remoteRefs.isEmpty) }
    private var anything: Bool { removesRefs || compact || (trashDeps && deps > 0) || (trashBuild && build > 0) }
    private var deps: Int64 { report.part(.dependencies)?.bytes ?? 0 }
    private var build: Int64 { report.part(.build)?.bytes ?? 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Free up space in \(repo.name)").font(.headline)
            if !report.gitDirInside {
                Label("This folder is a worktree. Branches, tags and history are shared with \(report.worktrees - 1) other worktree\(report.worktrees == 2 ? "" : "s"). Branches checked out there are kept.",
                      systemImage: "info.circle")
                    .font(.caption).foregroundColor(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if !loaded {
                ProgressView().frame(maxWidth: .infinity)
            } else {
                Text("Git").font(.caption.weight(.semibold)).foregroundColor(.secondary)
                option($delBranches, "Delete local branches (\(branches.count))",
                       "Every branch on this Mac except protected ones and the one checked out. Copies on the remote stay.",
                       disabled: branches.isEmpty)
                if delBranches && !risky.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("\(risky.count) of them have commits that are on no remote. Those commits will be lost.", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption.weight(.medium)).foregroundColor(.orange)
                        Text(risky.map { "\($0) (\(unpushed[$0]!))" }.joined(separator: ", "))
                            .font(.system(.caption, design: .monospaced)).foregroundColor(.secondary).lineLimit(4)
                    }
                    .padding(.leading, 22)
                }
                option($delTags, "Delete local tags (\(tags.count))",
                       "Tags that are also on the remote come back with the next Fetch. Tags only on this Mac are lost.",
                       disabled: tags.isEmpty)
                option($delRemote, "Forget remote branches you don't use (\(remoteRefs.count))",
                       "Remote branches no local branch follows. Nothing changes on the server. They come back with the next Fetch.",
                       disabled: remoteRefs.isEmpty)
                option(Binding(get: { compact || removesRefs }, set: { compact = $0 }), "Compact the history",
                       "Removes leftovers (\((report.part(.loose)?.bytes ?? 0).bytesText) now) and the data of whatever was deleted above, then repacks. Can take a minute.",
                       disabled: removesRefs)
                Text("Files").font(.caption.weight(.semibold)).foregroundColor(.secondary).padding(.top, 4)
                option($trashDeps, "Move installed dependencies to the Trash (\(deps.bytesText))",
                       "node_modules, packages and similar. Install again to restore them.", disabled: deps == 0)
                option($trashBuild, "Move build output to the Trash (\(build.bytesText))",
                       "bin, obj, dist, build and caches. A build makes them again.", disabled: build == 0)
                Text("Protected branches and the checked-out branch are always kept. Uncommitted files are never touched.")
                    .font(.caption).foregroundColor(.secondary)
                if needsTyping {
                    TypeToConfirm(word: "delete", text: $typed)
                }
            }
            HStack {
                if let working { ProgressView().controlSize(.small); Text(working).font(.caption) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(working != nil)
                Button("Free Up Space") { Task { await run() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!loaded || working != nil || !anything || (needsTyping && typed != "delete"))
            }
        }
        .padding(20)
        .frame(width: 560)
        .task { await load() }
    }

    private func option(_ on: Binding<Bool>, _ title: String, _ hint: String, disabled: Bool) -> some View {
        Toggle(isOn: on) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(hint).font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.checkbox)
        .disabled(disabled || working != nil)
    }

    private func load() async {
        let r = await GitService.branches(path)
        let inUse = await GitService.checkedOutBranches(path)
        branches = r.branches.filter { !$0.isRemote && !$0.isCurrent && !inUse.contains($0.shortName) && !manager.isProtected($0.shortName, in: repo) }
            .map(\.shortName)
        for b in branches { unpushed[b] = await GitService.unpushedCount(path, branch: b) }
        tags = await GitService.tags(path)
        remoteRefs = await GitService.unusedRemoteRefs(path)
        loaded = true
    }

    private func run() async {
        let state = RepositoriesState.shared
        let dir = await GitService.gitDir(path)
        func size() async -> Int64 { await GitService.duBytes(path) + (dir.inside ? 0 : await GitService.duBytes(dir.dir)) }
        let before = await size()
        var notes: [String] = [], errors: [String] = []
        if delBranches && !branches.isEmpty {
            working = "Deleting \(branches.count) branches…"
            let errs = await GitService.deleteLocal(path, branches)
            errors += errs
            notes.append("\(branches.count - errs.count) branches deleted")
        }
        if delTags && !tags.isEmpty {
            working = "Deleting \(tags.count) tags…"
            await GitService.deleteTags(path, tags)
            notes.append("\(tags.count) tags deleted")
        }
        if delRemote && !remoteRefs.isEmpty {
            working = "Forgetting \(remoteRefs.count) remote branches…"
            await GitService.deleteRefs(path, remoteRefs)
            notes.append("\(remoteRefs.count) remote branches forgotten")
        }
        if compact || removesRefs {
            working = "Compacting…"
            _ = await GitService.cleanUp(path)
        }
        var trashed = false
        for (on, kind) in [(trashDeps, StorageReport.Kind.dependencies), (trashBuild, .build)] where on {
            guard let items = report.part(kind)?.items, !items.isEmpty else { continue }
            working = "Moving \(kind.title.lowercased()) to the Trash…"
            errors += Self.trash(items.map(\.path), in: path)
            trashed = true
        }
        let after = await size()
        working = nil
        notes.insert("Freed \(max(0, before - after).bytesText)", at: 0)
        if trashed { notes.append("empty the Trash to get the space back") }
        state.toastQueue.enqueue(message: notes.joined(separator: ", "))
        if !errors.isEmpty { state.alertQueue.enqueue(title: "Some Steps Failed", message: errors.joined(separator: "\n")) }
        onDone()
        dismiss()
    }

    /// Moves repo-relative paths to the Trash. Only paths inside the repository. Returns errors.
    static func trash(_ rels: [String], in root: String) -> [String] {
        let rootURL = URL(fileURLWithPath: root).standardizedFileURL
        var errors: [String] = []
        for rel in rels {
            let url = rootURL.appendingPathComponent(rel).standardizedFileURL
            guard url.path.hasPrefix(rootURL.path + "/"), !url.path.contains("/.git/"), url.lastPathComponent != ".git" else { continue }
            do { try FileManager.default.trashItem(at: url, resultingItemURL: nil) } catch { errors.append("\(rel): \(error.localizedDescription)") }
        }
        return errors
    }
}

/// "Type <word> to confirm" field for deletes that lose work.
struct TypeToConfirm: View {
    let word: String
    @Binding var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            (Text("Type ") + Text(word).font(.system(.callout, design: .monospaced).weight(.semibold)) + Text(" to confirm."))
                .font(.callout)
            TextField(word, text: $text).textFieldStyle(.roundedBorder).font(.system(.body, design: .monospaced))
        }
        .padding(10)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }
}
