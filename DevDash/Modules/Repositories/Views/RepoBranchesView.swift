//
//  RepoBranchesView.swift
//  DevDash
//
//  Local and remote branches of one repository: filter, protect, check out, delete; fetch and clean up.
//

import SwiftUI

struct RepoBranchesView: View {
    let repo: Repository
    @ObservedObject private var state = RepositoriesState.shared
    @State private var branches: [GitBranch] = []
    @State private var base: String?
    @State private var loading = false
    @State private var busy: String?
    @State private var filter = ""
    @State private var scope = Scope.all
    @State private var onlyMerged = false
    @State private var onlyStale = false
    @State private var selected: Set<String> = []
    @State private var confirm: Pending?
    @State private var showingPatterns = false

    enum Scope: String, CaseIterable, Identifiable { case all = "All", local = "Local", remote = "Remote"; var id: String { rawValue } }
    enum Pending: Identifiable {
        case deleteLocal([GitBranch]), deleteRemote([GitBranch])
        var id: String { switch self { case .deleteLocal: "l"; case .deleteRemote: "r" } }
    }

    private var manager: RepositoryManager { state.manager }
    private var path: String { repo.path ?? "" }
    private static let staleDays = 90

    private func locked(_ b: GitBranch) -> Bool { b.isCurrent || manager.isProtected(b.shortName, in: repo) }

    private var shown: [GitBranch] {
        let staleBefore = Date().addingTimeInterval(-Double(Self.staleDays) * 86400)
        return branches.filter { b in
            (scope == .all || (scope == .local) == !b.isRemote)
                && (!onlyMerged || b.isMerged)
                && (!onlyStale || b.date < staleBefore)
                && (filter.isEmpty || b.name.localizedCaseInsensitiveContains(filter) || b.subject.localizedCaseInsensitiveContains(filter))
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            if let busy {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text(busy).font(.caption) }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 6)
                Divider()
            }
            List {
                let local = shown.filter { !$0.isRemote }
                if !local.isEmpty {
                    Section("Local (\(local.count))") { ForEach(local) { row($0) } }
                }
                ForEach(Array(Set(shown.compactMap(\.remote))).sorted(), id: \.self) { remote in
                    let items = shown.filter { $0.remote == remote }
                    Section("\(remote) (\(items.count))") { ForEach(items) { row($0) } }
                }
            }
            .listStyle(.inset)
            .overlay { if branches.isEmpty && !loading { Text("No branches").foregroundColor(.secondary) } }
            if !selected.isEmpty { selectionBar }
        }
        .task { await reload() }
        .alert(item: $confirm) { p in
            switch p {
            case .deleteLocal(let list):
                let unmerged = list.filter { !$0.isMerged }.map(\.name)
                return Alert(title: Text("Delete \(list.count) local branch\(list.count == 1 ? "" : "es")?"),
                             message: Text(unmerged.isEmpty ? "All are merged into \(base ?? "the default branch")."
                                                            : "Not merged, their commits will be lost: \(unmerged.joined(separator: ", "))."),
                             primaryButton: .destructive(Text("Delete")) { Task { await deleteLocal(list) } },
                             secondaryButton: .cancel())
            case .deleteRemote(let list):
                return Alert(title: Text("Delete \(list.count) branch\(list.count == 1 ? "" : "es") on the remote?"),
                             message: Text("\(list.map(\.name).joined(separator: ", "))\n\nThis pushes the delete to the server. Everyone using the repository loses them."),
                             primaryButton: .destructive(Text("Delete on Remote")) { Task { await deleteRemote(list) } },
                             secondaryButton: .cancel())
            }
        }
        .sheet(isPresented: $showingPatterns) { ProtectedPatternsSheet() }
    }

    // MARK: Toolbar

    private var toolbar: some View {
        HStack(spacing: 14) {
            TextField("Filter branches", text: $filter).textFieldStyle(.roundedBorder).frame(minWidth: 120, maxWidth: 220)
            Picker("", selection: $scope) { ForEach(Scope.allCases) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            Toggle("Merged", isOn: $onlyMerged).toggleStyle(.checkbox).fixedSize()
                .help("Merged into \(base ?? "the default branch")")
            Toggle("Older than \(Self.staleDays) days", isOn: $onlyStale).toggleStyle(.checkbox).fixedSize()
            Spacer(minLength: 8)
            VariantButton(icon: "checklist", variant: .secondary, tooltip: "Select merged local branches that are not protected") {
                selected = Set(branches.filter { !$0.isRemote && $0.isMerged && !locked($0) }.map(\.id))
            }
            VariantButton(icon: "lock.shield", variant: .secondary, tooltip: "Branches protected in every repository") { showingPatterns = true }
            VariantButton(icon: "arrow.down.circle", variant: .primary, tooltip: "Fetch all remotes and prune deleted branches") {
                Task { await run("Fetching all remotes…") { _ = try await GitService.fetchAll(path) } }
            }
            VariantButton(icon: "sparkles", variant: .primary, tooltip: "Clean up: expire the reflog and git gc") {
                Task {
                    var freed: Int64 = 0
                    await run("Cleaning up…") { freed = await GitService.cleanUp(path) }
                    state.toastQueue.enqueue(message: "Clean up freed \(freed.bytesText)")
                }
            }
            VariantButton(icon: "arrow.clockwise", variant: .secondary, tooltip: "Reload") { Task { await reload() } }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    // MARK: Row

    private func row(_ b: GitBranch) -> some View {
        let isLocked = locked(b)
        let isProtected = manager.isProtected(b.shortName, in: repo)
        return HStack(spacing: 8) {
            Toggle("", isOn: Binding(get: { selected.contains(b.id) }, set: { if $0 { selected.insert(b.id) } else { selected.remove(b.id) } }))
                .toggleStyle(.checkbox).labelsHidden().disabled(isLocked)
            Button { manager.setProtected(b.shortName, !isProtected, in: repo) } label: {
                Image(systemName: isProtected ? "lock.fill" : "lock.open").foregroundColor(isProtected ? .orange : .secondary.opacity(0.5))
                    .frame(width: 16)
            }
            .buttonStyle(.plain)
            .help(isProtected ? "Protected. Click to allow deleting (global patterns stay)." : "Protect: can't be deleted here")
            Text(b.isRemote ? b.shortName : b.name).font(.system(.callout, design: .monospaced)).lineLimit(1)
            if b.isCurrent { Badge("current", variant: .primary) }
            if b.gone { Badge("upstream gone", variant: .warning) }
            if b.isMerged && !b.isCurrent { Badge("merged", variant: .secondary) }
            if b.ahead > 0 || b.behind > 0 {
                Text([b.ahead > 0 ? "↑\(b.ahead)" : nil, b.behind > 0 ? "↓\(b.behind)" : nil].compactMap { $0 }.joined(separator: " "))
                    .font(.caption.monospacedDigit()).foregroundColor(.secondary)
                    .help("Ahead / behind \(b.upstream ?? "upstream")")
            }
            Text(b.subject).font(.caption).foregroundColor(.secondary).lineLimit(1).truncationMode(.tail)
            Spacer()
            Text(b.date, style: .relative).font(.caption).foregroundColor(.secondary)
        }
        .contextMenu {
            Button("Check Out") { Task { await run("Checking out \(b.name)…") { try await GitService.checkout(path, b) } } }
                .disabled(b.isCurrent)
            Button("Copy Name") { copyToPasteboard(b.isRemote ? b.shortName : b.name) }
            Button("Copy Commit") { copyToPasteboard(b.hash) }
            Divider()
            Button(isProtected ? "Unprotect" : "Protect") { manager.setProtected(b.shortName, !isProtected, in: repo) }
            if !isLocked {
                Button(b.isRemote ? "Delete on Remote…" : "Delete…", role: .destructive) {
                    confirm = b.isRemote ? .deleteRemote([b]) : .deleteLocal([b])
                }
            }
        }
    }

    private var selectionBar: some View {
        let picked = branches.filter { selected.contains($0.id) && !locked($0) }
        let local = picked.filter { !$0.isRemote }, remote = picked.filter(\.isRemote)
        return HStack {
            Text("\(picked.count) selected").font(.callout)
            Button("Clear") { selected = [] }.buttonStyle(.plain).foregroundColor(.accentColor)
            Spacer()
            if !local.isEmpty {
                VariantButton("Delete \(local.count) Local", icon: "trash", variant: .danger) { confirm = .deleteLocal(local) }
            }
            if !remote.isEmpty {
                VariantButton("Delete \(remote.count) on Remote", icon: "icloud.slash", variant: .danger) { confirm = .deleteRemote(remote) }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(.bar)
    }

    // MARK: Actions

    private func reload() async {
        guard repo.isCloned else { return }
        loading = true
        let r = await GitService.branches(path)
        branches = r.branches
        base = r.base
        selected = selected.filter { id in branches.contains { $0.id == id } }
        loading = false
    }

    /// Runs a git action with a busy line, shows its error, then reloads.
    private func run(_ label: String, _ work: () async throws -> Void) async {
        busy = label
        do { try await work() } catch {
            state.alertQueue.enqueue(title: "git", message: error.localizedDescription)
        }
        busy = nil
        await reload()
    }

    private func deleteLocal(_ list: [GitBranch]) async {
        let safe = list.filter { !locked($0) && !$0.isRemote }
        var errors: [String] = []
        await run("Deleting \(safe.count) branches…") { errors = await GitService.deleteLocal(path, safe.map(\.shortName)) }
        report(errors, done: safe.count)
    }

    private func deleteRemote(_ list: [GitBranch]) async {
        let safe = list.filter { !locked($0) && $0.isRemote }
        var errors: [String] = []
        await run("Deleting \(safe.count) branches on the remote…") { errors = await GitService.deleteRemote(path, safe) }
        report(errors, done: safe.count)
    }

    private func report(_ errors: [String], done: Int) {
        selected = []
        if errors.isEmpty { state.toastQueue.enqueue(message: "Deleted \(done) branch\(done == 1 ? "" : "es")") }
        else { state.alertQueue.enqueue(title: "Some Branches Were Not Deleted", message: errors.joined(separator: "\n")) }
    }
}

/// Global protected branch patterns, one per line. `release/*` protects every branch under release/.
struct ProtectedPatternsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var text = RepositoriesState.shared.manager.protectedPatterns.joined(separator: "\n")

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Protected in every repository").font(.headline)
            Text("One per line. `release/*` covers every branch under release/. These can't be selected or deleted here. Lock a branch in a repository to protect it there only.")
                .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            CodeEditor(text: $text, highlighter: { _ in })
                .frame(height: 160)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.15)))
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    RepositoriesState.shared.manager.protectedPatterns = text.split(separator: "\n")
                        .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}
