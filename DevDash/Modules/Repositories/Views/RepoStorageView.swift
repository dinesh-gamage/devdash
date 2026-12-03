//
//  RepoStorageView.swift
//  DevDash
//
//  Where a repository's disk space goes: one bar split by kind (code, git history, dependencies, build
//  output, ignored, new files), each part explained. Below, two folded sections: files big enough to
//  need Git LFS, and ways to free up space. Every free-up action asks first and needs a typed word.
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

    /// GitHub warns at 50 MB and rejects files over 100 MB: those belong in Git LFS.
    static let lfsWarn: Int64 = 50 * 1024 * 1024
    static let lfsLimit: Int64 = 100 * 1024 * 1024

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    if let r = report {
                        Text(r.totalBytes.bytesText).font(.title.weight(.semibold).monospacedDigit())
                        Text("on disk").foregroundColor(.secondary)
                    } else {
                        Text("Storage").font(AppTheme.h3)
                    }
                    if let busy { ProgressView().controlSize(.small); Text(busy).font(.caption).foregroundColor(.secondary) }
                    Spacer()
                    Button { Task { await analyze() } } label: { Label("Measure Again", systemImage: "arrow.clockwise") }
                        .disabled(busy != nil)
                }
                if let r = report {
                    if !r.gitDirInside {
                        Notice("This folder is a worktree. Its Git history is in \(r.gitDir), shared with \(r.worktrees - 1) other worktree\(r.worktrees == 2 ? "" : "s"). History changes apply to all of them.",
                               color: .secondary, icon: "info.circle")
                    }
                    bar(r)
                    InfoBox {
                        ForEach(Array(r.parts.enumerated()), id: \.element.id) { i, part in
                            if i > 0 { Divider() }
                            PartRow(part: part, total: r.totalBytes, root: path) { EmptyView() }
                                .padding(.horizontal, 14)
                        }
                    }
                    lfsSection(r)
                    freeUp(r)
                } else if busy == nil {
                    Text("Not measured yet").foregroundColor(.secondary)
                }
            }
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task { await analyze() }
        .sheet(isPresented: $showBranches) {
            DeleteBranchesSheet(repo: repo, names: branches) { Task { await analyze() } }
        }
        .confirmAlert("Compact the history?", isPresented: asking(.compact),
                      message: "Removes leftovers and repacks. Can take a minute on big repositories. Old reflog entries are dropped, so undoing recent resets is no longer possible.",
                      word: "compact", action: "Compact") {
            Task { await work("Compacting…") { let f = await GitService.cleanUp(path); return "Compact freed \(f.bytesText)" } }
        }
        .confirmAlert("Delete \(tags.count) local tags?", isPresented: asking(.tags),
                      message: "Tags only on this Mac are lost. Tags on a remote come back with the next Fetch. Run Compact afterwards to get the space back.",
                      word: "delete", action: "Delete Tags") {
            let list = tags
            Task { await work("Deleting tags…") { await GitService.deleteTags(path, list); return "Deleted \(list.count) tags" } }
        }
        .confirmAlert("Forget \(remoteRefs.count) remote branches?", isPresented: asking(.remoteRefs),
                      message: "Only this Mac forgets them. Nothing changes on the server. They come back with the next Fetch.",
                      word: "forget", action: "Forget") {
            let list = remoteRefs
            Task { await work("Forgetting remote branches…") { await GitService.deleteRefs(path, list); return "Forgot \(list.count) remote branches" } }
        }
        .confirmAlert("Move dependencies to the Trash?", isPresented: asking(.dependencies),
                      message: trashMessage(.dependencies) + "\n\nInstall again to restore them.",
                      word: "trash", action: "Move to Trash") { trash(.dependencies) }
        .confirmAlert("Move build output to the Trash?", isPresented: asking(.build),
                      message: trashMessage(.build) + "\n\nBuild again to make them.",
                      word: "trash", action: "Move to Trash") { trash(.build) }
    }

    private func asking(_ a: Ask) -> Binding<Bool> {
        Binding(get: { ask == a }, set: { if !$0 { ask = nil } })
    }

    private func trashMessage(_ kind: StorageReport.Kind) -> String {
        let items = report?.part(kind)?.items ?? []
        return "\(items.count) folder\(items.count == 1 ? "" : "s"):\n" + items.prefix(8).map(\.path).joined(separator: "\n") + (items.count > 8 ? "\n…" : "")
    }

    private func trash(_ kind: StorageReport.Kind) {
        let items = report?.part(kind)?.items ?? []
        Task {
            await work("Moving to the Trash…") {
                let errors = FileTrash.trash(items.map(\.path), in: path)
                if !errors.isEmpty { state.alertQueue.enqueue(title: "Some Folders Were Not Moved", message: errors.joined(separator: "\n")) }
                return "Moved to the Trash. Empty the Trash to get the space back."
            }
        }
    }

    // MARK: Large files

    /// Only files big enough to need Git LFS, from history and the folder. Folded to one summary line.
    private func lfsSection(_ r: StorageReport) -> some View {
        var seen = Set<String>()
        let big = (r.historyLargest.map { ($0, true) } + r.folderLargest.map { ($0, false) })
            .filter { $0.0.bytes >= Self.lfsWarn }
            .filter { seen.insert($0.0.path).inserted }
            .sorted { $0.0.bytes > $1.0.bytes }
        let over = big.filter { $0.0.bytes >= Self.lfsLimit }.count
        let title = big.isEmpty ? "No files need Git LFS"
            : "\(big.count) file\(big.count == 1 ? "" : "s") over 50 MB" + (over > 0 ? " · \(over) over GitHub's 100 MB limit" : "")
        return FoldBox(title) {
            Divider()
            Text(big.isEmpty
                 ? "Nothing in the history or the folder is 50 MB or more."
                 : "GitHub warns at 50 MB and rejects files over 100 MB. Track these with Git LFS. A file already in history needs a history rewrite (git lfs migrate), and everyone must clone again.")
                .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).padding(14)
            ForEach(big, id: \.0.path) { item, inHistory in
                Divider()
                HStack(spacing: 10) {
                    Text(item.bytes.bytesText).font(.callout.monospacedDigit())
                        .foregroundColor(item.bytes >= Self.lfsLimit ? .red : .orange).frame(width: 80, alignment: .trailing)
                    VStack(alignment: .leading, spacing: 2) {
                        Text((item.path as NSString).lastPathComponent).font(.callout).lineLimit(1).truncationMode(.middle)
                        Text((item.path as NSString).deletingLastPathComponent).font(.caption).foregroundColor(.secondary)
                            .lineLimit(1).truncationMode(.head)
                    }
                    Spacer(minLength: 8)
                    ChipRow(chips: [
                        inHistory ? ("In history", .orange) : ("In folder", .secondary),
                        item.removed ? ("Deleted since", .secondary) : nil,
                    ].compactMap { $0 })
                    if !inHistory {
                        SmallAction("Finder", "folder") {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: (path as NSString).appendingPathComponent(item.path))])
                        }
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
            }
        }
    }

    // MARK: Free up space

    /// Each way to free space, folded under one summary line. Every action asks first and needs a typed word.
    private func freeUp(_ r: StorageReport) -> some View {
        let loose = r.part(.loose)?.bytes ?? 0
        let deps = r.part(.dependencies)?.bytes ?? 0
        let build = r.part(.build)?.bytes ?? 0
        let quick = deps + build + loose
        return FoldBox("Free up space" + (quick > 0 ? " · up to \(quick.bytesText) right away" : "")) {
            way("Compact the history", loose > 0 ? "\(loose.bytesText) of leftovers" : "No leftovers now",
                "Removes leftovers and the data of deleted branches and tags, then repacks. Run it after the deletes below.",
                "Compact", enabled: true) { ask = .compact }
            way("Delete local branches", "\(branches.count) can be deleted",
                "You pick which. Protected and checked-out branches are never listed.",
                "Choose", enabled: !branches.isEmpty) { showBranches = true }
            way("Delete local tags", "\(tags.count) tags",
                "Tags on a remote come back with the next Fetch. Tags only on this Mac are lost.",
                "Delete", enabled: !tags.isEmpty) { ask = .tags }
            way("Forget unused remote branches", "\(remoteRefs.count) remote branches",
                "Ones no local branch follows. Nothing changes on the server.",
                "Forget", enabled: !remoteRefs.isEmpty) { ask = .remoteRefs }
            way("Move dependencies to the Trash", deps > 0 ? deps.bytesText : "None",
                "node_modules, packages and similar. Install again to restore them.",
                "Move to Trash", enabled: deps > 0) { ask = .dependencies }
            way("Move build output to the Trash", build > 0 ? build.bytesText : "None",
                "bin, obj, dist, build and caches. A build makes them again.",
                "Move to Trash", enabled: build > 0) { ask = .build }
        }
    }

    private func way(_ title: String, _ amount: String, _ hint: String, _ button: String, enabled: Bool, _ action: @escaping () -> Void) -> some View {
        VStack(spacing: 0) {
            Divider()
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(title).font(.callout.weight(.semibold))
                        Text(amount).font(.caption).foregroundColor(.secondary)
                    }
                    Text(hint).font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Button(action: action) { Text(button).lineLimit(1).fixedSize() }
                    .buttonStyle(.bordered).tint(.red)
                    .fixedSize()
                    .layoutPriority(1)
                    .disabled(!enabled || busy != nil)
                    .help(busy != nil ? "Wait until \(busy!.lowercased().replacingOccurrences(of: "…", with: "")) is done" : "")
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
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
                      word: "delete", action: "Delete") { Task { await run() } }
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
