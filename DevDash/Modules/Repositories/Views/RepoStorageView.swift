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
    @State private var branches: [String] = []
    @State private var tags: [String] = []
    @State private var remoteRefs: [String] = []
    @State private var ask: Ask?
    @State private var showBranches = false

    /// One confirmation at a time.
    enum Ask: String, Identifiable { case compact, tags, remoteRefs, dependencies, build; var id: String { rawValue } }

    private var path: String { repo.path ?? "" }
    private var manager: RepositoryManager { state.manager }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    if let r = report {
                        Text(r.totalBytes.bytesText).font(.title.weight(.semibold).monospacedDigit())
                        Text("on disk").foregroundColor(.secondary)
                    } else {
                        Text("Storage").font(AppTheme.h3)
                    }
                    if let busy { ProgressView().controlSize(.small); Text(busy).font(.caption).foregroundColor(.secondary) }
                    Spacer()
                    VariantButton(icon: "arrow.clockwise", variant: .secondary, tooltip: "Measure again") { Task { await analyze() } }
                }
                if let r = report {
                    if !r.gitDirInside {
                        Label("This folder is a worktree. Its Git history is in \(r.gitDir), shared with \(r.worktrees - 1) other worktree\(r.worktrees == 2 ? "" : "s"). Branches, tags and history changes below apply to all of them.",
                              systemImage: "info.circle")
                            .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    bar(r)
                    VStack(spacing: 0) {
                        ForEach(r.parts) { part in
                            PartRow(part: part, total: r.totalBytes, root: path) { EmptyView() }
                            Divider()
                        }
                    }
                    freeUp(r)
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
        .sheet(isPresented: $showBranches) {
            DeleteBranchesSheet(repo: repo, names: branches) { Task { await analyze() } }
        }
        .alert(item: $ask) { a in alert(a) }
    }

    // MARK: Free up space

    /// Each way to free space, with what it removes and its own button. Nothing runs until its button is pressed.
    private func freeUp(_ r: StorageReport) -> some View {
        let loose = r.part(.loose)?.bytes ?? 0
        let deps = r.part(.dependencies)?.bytes ?? 0
        let build = r.part(.build)?.bytes ?? 0
        return VStack(alignment: .leading, spacing: 0) {
            Text("Ways to free up space").font(AppTheme.h3).padding(.bottom, 4)
            Text("Nothing runs until you press its button. Each one asks first.").font(.caption).foregroundColor(.secondary).padding(.bottom, 8)
            way("Compact the history", loose > 0 ? "\(loose.bytesText) of leftovers" : "No leftovers now",
                "Removes leftovers and the data of deleted branches and tags, then repacks. Run it after the deletes below.",
                "Compact", enabled: true) { ask = .compact }
            way("Delete local branches", "\(branches.count) can be deleted",
                "Every branch on this Mac except protected ones and checked-out ones. You pick which. Branches with commits on no remote need typing to confirm.",
                "Choose…", enabled: !branches.isEmpty) { showBranches = true }
            way("Delete local tags", "\(tags.count) tags",
                "Tags that are also on the remote come back with the next Fetch. Tags only on this Mac are lost.",
                "Delete…", enabled: !tags.isEmpty) { ask = .tags }
            way("Forget unused remote branches", "\(remoteRefs.count) remote branches",
                "Remote branches no local branch follows. Nothing changes on the server. They come back with the next Fetch.",
                "Forget…", enabled: !remoteRefs.isEmpty) { ask = .remoteRefs }
            way("Move installed dependencies to the Trash", deps > 0 ? deps.bytesText : "None",
                "node_modules, packages and similar. Install again to restore them.",
                "Move to Trash…", enabled: deps > 0) { ask = .dependencies }
            way("Move build output to the Trash", build > 0 ? build.bytesText : "None",
                "bin, obj, dist, build and caches. A build makes them again.",
                "Move to Trash…", enabled: build > 0) { ask = .build }
        }
        .padding(14)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
    }

    private func way(_ title: String, _ amount: String, _ hint: String, _ button: String, enabled: Bool, _ action: @escaping () -> Void) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(title).font(.callout.weight(.semibold))
                        Text(amount).font(.caption).foregroundColor(.secondary)
                    }
                    Text(hint).font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Button(button, action: action).disabled(!enabled || busy != nil)
            }
            .padding(.vertical, 8)
            Divider()
        }
    }

    private func alert(_ a: Ask) -> Alert {
        let r = report
        switch a {
        case .compact:
            return Alert(title: Text("Compact the history?"), message: Text("Removes leftovers and repacks. Can take a minute on big repositories. Old reflog entries are dropped, so undoing recent resets is no longer possible."),
                         primaryButton: .default(Text("Compact")) { Task { await work("Compacting…") { let f = await GitService.cleanUp(path); return "Compact freed \(f.bytesText)" } } },
                         secondaryButton: .cancel())
        case .tags:
            return Alert(title: Text("Delete \(tags.count) local tags?"), message: Text("Tags only on this Mac are lost. Run Compact afterwards to get the space back."),
                         primaryButton: .destructive(Text("Delete Tags")) { Task { await work("Deleting tags…") { await GitService.deleteTags(path, tags); return "Deleted \(tags.count) tags" } } },
                         secondaryButton: .cancel())
        case .remoteRefs:
            return Alert(title: Text("Forget \(remoteRefs.count) remote branches?"), message: Text("Only this clone forgets them. They come back with the next Fetch. Run Compact afterwards to get the space back."),
                         primaryButton: .destructive(Text("Forget")) { Task { await work("Forgetting remote branches…") { await GitService.deleteRefs(path, remoteRefs); return "Forgot \(remoteRefs.count) remote branches" } } },
                         secondaryButton: .cancel())
        case .dependencies, .build:
            let kind: StorageReport.Kind = a == .dependencies ? .dependencies : .build
            let items = r?.part(kind)?.items ?? []
            return Alert(title: Text("Move \(items.count) folders to the Trash?"),
                         message: Text(items.prefix(8).map(\.path).joined(separator: "\n") + (items.count > 8 ? "\n…" : "")
                                       + "\n\n" + (a == .dependencies ? "Install again to restore them." : "Build again to make them.")),
                         primaryButton: .destructive(Text("Move to Trash")) {
                             Task {
                                 await work("Moving to the Trash…") {
                                     let errors = FileTrash.trash(items.map(\.path), in: path)
                                     if !errors.isEmpty { state.alertQueue.enqueue(title: "Some Folders Were Not Moved", message: errors.joined(separator: "\n")) }
                                     return "Moved to the Trash. Empty the Trash to get the space back."
                                 }
                             }
                         }, secondaryButton: .cancel())
        }
    }

    private func work(_ label: String, _ job: () async -> String) async {
        busy = label
        let msg = await job()
        state.toastQueue.enqueue(message: msg)
        busy = nil
        await analyze()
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
                            SmallAction("Show in Finder", "folder") {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: (path as NSString).appendingPathComponent(item.path))])
                            }
                        }
                    }
                }
            }
            .padding(.top, 6)
        } label: {
            Text(title).font(AppTheme.h3)
        }
    }

    private func analyze() async {
        busy = "Measuring…"
        report = await GitService.storage(path)
        let r = await GitService.branches(path)
        let inUse = await GitService.checkedOutBranches(path)
        branches = r.branches.filter { !$0.isRemote && !$0.isCurrent && !inUse.contains($0.shortName) && !manager.isProtected($0.shortName, in: repo) }
            .map(\.shortName)
        tags = await GitService.tags(path)
        remoteRefs = await GitService.unusedRemoteRefs(path)
        busy = nil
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

// MARK: - Delete branches

/// Pick local branches to delete. Branches with commits on no remote are marked and need "delete" typed.
struct DeleteBranchesSheet: View {
    @Environment(\.dismiss) private var dismiss
    let repo: Repository
    let names: [String]
    let onDone: () -> Void
    @State private var picked: Set<String> = []
    @State private var unpushed: [String: Int] = [:]
    @State private var loaded = false
    @State private var confirm = false
    @State private var working = false

    private var path: String { repo.path ?? "" }
    private var risky: [String] { picked.filter { (unpushed[$0] ?? 0) > 0 }.sorted() }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Delete local branches").font(.headline)
            Text("Copies on the remote stay. Protected and checked-out branches are not listed.").font(.caption).foregroundColor(.secondary)
            HStack {
                Button("All") { picked = Set(names) }.buttonStyle(.link)
                Button("Only fully pushed") { picked = Set(names.filter { (unpushed[$0] ?? 0) == 0 }) }.buttonStyle(.link)
                Button("None") { picked = [] }.buttonStyle(.link)
            }
            .font(.caption)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(names, id: \.self) { n in
                        Toggle(isOn: Binding(get: { picked.contains(n) }, set: { if $0 { picked.insert(n) } else { picked.remove(n) } })) {
                            HStack(spacing: 6) {
                                Text(n).font(.system(.callout, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                                if let u = unpushed[n], u > 0 { Badge("\(u) not pushed", variant: .warning) }
                            }
                        }
                        .toggleStyle(.checkbox)
                    }
                }
            }
            .frame(height: 260)
            .overlay { if !loaded { ProgressView() } }
            if !risky.isEmpty {
                Label("\(risky.count) picked branch\(risky.count == 1 ? " has" : "es have") commits on no remote. Those commits will be lost.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption.weight(.medium)).foregroundColor(.orange)
            }
            HStack {
                if working { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Delete \(picked.count)") { confirm = true }
                    .keyboardShortcut(.defaultAction)
                    .disabled(picked.isEmpty || working)
            }
        }
        .padding(20)
        .frame(width: 520)
        .confirmAlert("Delete \(picked.count) branch\(picked.count == 1 ? "" : "es")?", isPresented: $confirm,
                      message: risky.isEmpty ? "Every commit is on a remote. Copies on the remote stay."
                                             : "\(risky.joined(separator: ", ")) \(risky.count == 1 ? "has" : "have") commits on no remote. Those commits will be lost.",
                      word: risky.isEmpty ? nil : "delete", action: "Delete") { Task { await run() } }
        .task {
            for n in names { unpushed[n] = await GitService.unpushedCount(path, branch: n) }
            picked = Set(names.filter { (unpushed[$0] ?? 0) == 0 })
            loaded = true
        }
    }

    private func run() async {
        working = true
        let list = picked.sorted()
        let errors = await GitService.deleteLocal(path, list)
        working = false
        let state = RepositoriesState.shared
        state.toastQueue.enqueue(message: "Deleted \(list.count - errors.count) branches. Compact to get the space back.")
        if !errors.isEmpty { state.alertQueue.enqueue(title: "Some Branches Were Not Deleted", message: errors.joined(separator: "\n")) }
        onDone()
        dismiss()
    }
}

enum FileTrash {
    /// Moves repo-relative paths to the Trash. Only paths inside the repository, never .git. Returns errors.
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

/// Confirmation alert, the same pattern as EC2's restart: when `word` is set, the action stays disabled
/// until that word is typed in the alert.
private struct ConfirmAlert: ViewModifier {
    @Binding var isPresented: Bool
    let title: String
    let message: String
    let word: String?
    let action: String
    let perform: () -> Void
    @State private var text = ""

    func body(content: Content) -> some View {
        content.alert(title, isPresented: $isPresented) {
            if let word { TextField("Type '\(word)' to confirm", text: $text) }
            Button("Cancel", role: .cancel) { text = "" }
            Button(action, role: .destructive) { text = ""; perform() }
                .disabled(word != nil && text != word)
        } message: {
            Text(word.map { message + "\n\nType '\($0)' to proceed." } ?? message)
        }
    }
}

extension View {
    func confirmAlert(_ title: String, isPresented: Binding<Bool>, message: String, word: String? = nil,
                      action: String, perform: @escaping () -> Void) -> some View {
        modifier(ConfirmAlert(isPresented: isPresented, title: title, message: message, word: word, action: action, perform: perform))
    }
}
