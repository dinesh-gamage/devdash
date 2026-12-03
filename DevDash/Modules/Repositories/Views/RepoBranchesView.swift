//
//  RepoBranchesView.swift
//  DevDash
//
//  Branches and remotes of one repository in one place. A branch shows once, with where it exists
//  (this Mac, the remote) and its state in words. Grouped by what you would do with it.
//

import SwiftUI
import AppKit

/// One branch name, local and/or remote.
struct BranchItem: Identifiable {
    var id: String { name }
    let name: String
    let local: GitBranch?
    let remotes: [GitBranch]
    var isCurrent: Bool { local?.isCurrent == true }
    var isMerged: Bool { local?.isMerged ?? remotes.first?.isMerged ?? false }
    var gone: Bool { local?.gone == true }
    var date: Date { ([local?.date] + remotes.map(\.date)).compactMap { $0 }.max() ?? .distantPast }
    var subject: String { local?.subject ?? remotes.first?.subject ?? "" }

    /// State in words, e.g. "2 to push", "Only on origin".
    var state: (text: String, color: Color) {
        guard let l = local else { return ("Only on \(remotes.map { $0.remote ?? "" }.joined(separator: ", "))", .secondary) }
        if l.gone { return ("Deleted on the remote", .orange) }
        if l.upstream == nil { return (remotes.isEmpty ? "Not pushed" : "Not tracking", .secondary) }
        switch (l.ahead, l.behind) {
        case (0, 0): return ("In sync", .secondary)
        case (let a, 0): return ("\(a) to push", .accentColor)
        case (0, let b): return ("\(b) to pull", .orange)
        case (let a, let b): return ("\(a) to push, \(b) to pull", .orange)
        }
    }

    static func group(_ branches: [GitBranch]) -> [BranchItem] {
        var byName: [String: (GitBranch?, [GitBranch])] = [:]
        for b in branches {
            var e = byName[b.shortName] ?? (nil, [])
            if b.isRemote { e.1.append(b) } else { e.0 = b }
            byName[b.shortName] = e
        }
        return byName.map { BranchItem(name: $0.key, local: $0.value.0, remotes: $0.value.1) }
            .sorted { $0.date > $1.date }
    }
}

struct RepoBranchesView: View {
    let repo: Repository
    @ObservedObject private var state = RepositoriesState.shared
    @State private var all: [GitBranch] = []
    @State private var items: [BranchItem] = []
    @State private var remotes: [GitRemote] = []
    @State private var base: String?
    @State private var busy: String?
    @State private var filter = ""
    @State private var showTidy = false
    @State private var showPatterns = false
    @State private var showFetch = false
    @State private var showRemotePanel = false
    @State private var confirm: ConfirmDelete?
    @State private var newFrom: NewFrom?

    struct NewFrom: Identifiable { let start: String; var id: String { start } }

    struct ConfirmDelete: Identifiable {
        let item: BranchItem
        let remote: Bool
        var id: String { item.name + (remote ? "@r" : "") }
    }

    private var manager: RepositoryManager { state.manager }
    private var path: String { repo.path ?? "" }
    private func isProtected(_ name: String) -> Bool { manager.isProtected(name, in: repo) }

    private enum Group: String, CaseIterable {
        case current = "Checked out", protected = "Protected", merged = "Merged, safe to delete",
             gone = "Deleted on the remote", other = "Other branches"
    }

    private func group(of i: BranchItem) -> Group {
        if i.isCurrent { return .current }
        if isProtected(i.name) { return .protected }
        if i.isMerged { return .merged }
        if i.gone { return .gone }
        return .other
    }

    private var local: [BranchItem] {
        let l = items.filter { $0.local != nil }
        return filter.isEmpty ? l : l.filter { $0.name.localizedCaseInsensitiveContains(filter) || $0.subject.localizedCaseInsensitiveContains(filter) }
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            HStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        ForEach(Group.allCases, id: \.self) { g in
                            let list = local.filter { group(of: $0) == g }
                            if !list.isEmpty {
                                BranchSection(title: g.rawValue, count: list.count, startOpen: true) { ForEach(list) { row($0) } }
                            }
                        }
                        if local.isEmpty { Text(items.isEmpty ? "Loading…" : "No local branch matches").foregroundColor(.secondary) }
                        Text("Merged means merged into \(base ?? "the default branch"). Protected: \((manager.protectedPatterns + repo.protectedBranches).joined(separator: ", ")).")
                            .font(.caption).foregroundColor(.secondary)
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if showRemotePanel {
                    Divider()
                    RemoteBranchesPanel(repo: repo, remotes: remotes, branches: all.filter(\.isRemote),
                                        localNames: Set(all.filter { !$0.isRemote }.map(\.shortName)),
                                        run: { label, work in Task { await run(label, work) } },
                                        branchFrom: { b in newFrom = .init(start: b.name) },
                                        delete: { b in confirm = .init(item: BranchItem(name: b.shortName, local: nil, remotes: [b]), remote: true) },
                                        close: { showRemotePanel = false })
                        .frame(width: 380)
                        .transition(.move(edge: .trailing))
                }
            }
        }
        .task { await reload() }
        .sheet(isPresented: $showTidy) { TidyUpSheet(repo: repo, items: items.filter { $0.local != nil }, base: base) { Task { await reload() } } }
        .sheet(isPresented: $showPatterns) { ProtectedPatternsSheet() }
        .sheet(item: $newFrom) { n in
            NewBranchSheet(repo: repo, branches: all, start: n.start) { Task { await reload() } }
        }
        .sheet(item: $confirm) { c in
            DeleteBranchSheet(repo: repo, item: c.item, remote: c.remote, base: base) { Task { await reload() } }
        }
    }

    // MARK: Toolbar

    private var toolbar: some View {
        HStack(spacing: 10) {
            TextField("Find a branch", text: $filter).textFieldStyle(.roundedBorder).frame(minWidth: 140, maxWidth: 260)
            if let busy {
                ProgressView().controlSize(.small)
                Text(busy).font(.caption).foregroundColor(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Button { newFrom = .init(start: all.first(where: \.isCurrent)?.name ?? base ?? "HEAD") } label: {
                Label("New Branch…", systemImage: "plus")
            }
            .help("Create a branch from any local or remote branch")
            Button { Task { await run("Pulling…") { _ = try await GitService.pull(path) } } } label: { Label("Pull", systemImage: "arrow.down") }
                .disabled(busy != nil).help("Pull the checked-out branch (fast-forward only, never a merge commit)")
            Button { Task { await run("Pushing…") { try await GitService.push(path) } } } label: { Label("Push", systemImage: "arrow.up") }
                .disabled(busy != nil || remotes.isEmpty).help("Push the checked-out branch. Sets the upstream on origin when it has none.")
            Button { showFetch.toggle() } label: { Label("Fetch…", systemImage: "arrow.down.circle") }
                .disabled(remotes.isEmpty || busy != nil)
                .help("Get the latest branches from the remotes you pick")
                .popover(isPresented: $showFetch, arrowEdge: .bottom) {
                    FetchPopover(remotes: remotes.map(\.name)) { picked in
                        showFetch = false
                        Task {
                            await run("Fetching \(picked.joined(separator: ", "))…") {
                                let errs = await GitService.fetch(path, remotes: picked)
                                if !errs.isEmpty { throw NSError(domain: "git", code: 1, userInfo: [NSLocalizedDescriptionKey: errs.joined(separator: "\n")]) }
                            }
                        }
                    }
                }
            Button { showTidy = true } label: { Label("Tidy Up…", systemImage: "trash") }
                .help("Delete branches you no longer need")
            Button { showPatterns = true } label: { Image(systemName: "lock.shield") }
                .help("Branches protected in every repository")
            Button { withAnimation(.easeInOut(duration: 0.2)) { showRemotePanel.toggle() } } label: {
                Label("Remote Branches", systemImage: "sidebar.right")
            }
            .disabled(remotes.isEmpty)
            .help("Show the branches on a remote")
            VariantButton(icon: "arrow.clockwise", variant: .secondary, tooltip: "Reload") { Task { await reload() } }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
    }

    // MARK: Row

    private func row(_ i: BranchItem) -> some View {
        let prot = isProtected(i.name)
        let st = i.state
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(i.name).font(.system(.body, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                    if prot { Image(systemName: "lock.fill").font(.caption).foregroundColor(.orange).help("Protected") }
                }
                Text("\(i.subject) · \(i.date.formatted(.relative(presentation: .named)))")
                    .font(.caption).foregroundColor(.secondary).lineLimit(1)
            }
            Spacer(minLength: 12)
            Text(st.text).font(.caption.weight(.medium)).foregroundColor(st.color)
            HStack(spacing: 2) {
                IconAction("arrow.right.circle", "Check out", disabled: i.isCurrent) { Task { await checkout(i) } }
                IconAction("arrow.triangle.branch", "New branch from this") { newFrom = .init(start: i.name) }
                IconAction("doc.on.doc", "Copy name") { copyToPasteboard(i.name) }
                IconAction(prot ? "lock.fill" : "lock.open", prot ? "Unprotect" : "Protect so it can't be deleted here",
                           tint: prot ? .orange : nil) { manager.setProtected(i.name, !prot, in: repo) }
                IconAction("trash", prot ? "Protected" : i.isCurrent ? "Checked out, can't delete" : "Delete on this Mac",
                           tint: .red, disabled: prot || i.isCurrent) { confirm = .init(item: i, remote: false) }
                IconAction("xmark.icloud", i.remotes.isEmpty ? "Not on a remote" : "Delete on \(i.remotes.compactMap(\.remote).joined(separator: ", "))",
                           tint: .red, disabled: prot || i.remotes.isEmpty) { confirm = .init(item: i, remote: true) }
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 10)
        .background(i.isCurrent ? Color.accentColor.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 6))
    }

    // MARK: Actions

    private func reload() async {
        guard repo.isCloned else { return }
        let r = await GitService.branches(path)
        all = r.branches
        items = BranchItem.group(r.branches)
        base = r.base
        remotes = await GitService.remotes(path)
    }

    private func run(_ label: String, _ work: () async throws -> Void) async {
        busy = label
        do { try await work() } catch { state.alertQueue.enqueue(title: "git", message: error.localizedDescription) }
        busy = nil
        await reload()
    }

    private func checkout(_ i: BranchItem) async {
        guard let b = i.local ?? i.remotes.first else { return }
        await run("Checking out \(i.name)…") { try await GitService.checkout(path, b) }
    }
}

/// Small icon button with a tooltip, used inline in rows.
struct IconAction: View {
    let icon: String
    let help: String
    var tint: Color?
    var disabled = false
    let action: () -> Void

    init(_ icon: String, _ help: String, tint: Color? = nil, disabled: Bool = false, action: @escaping () -> Void) {
        self.icon = icon; self.help = help; self.tint = tint; self.disabled = disabled; self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: icon).frame(width: 24, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundColor(disabled ? .secondary.opacity(0.35) : (tint ?? .secondary))
        .disabled(disabled)
        .help(help)
    }
}

/// Pick which remotes to fetch. All are ticked at first.
struct FetchPopover: View {
    let remotes: [String]
    let fetch: ([String]) -> Void
    @State private var picked: Set<String>

    init(remotes: [String], fetch: @escaping ([String]) -> Void) {
        self.remotes = remotes
        self.fetch = fetch
        _picked = State(initialValue: Set(remotes))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Fetch from").font(.headline)
            ForEach(remotes, id: \.self) { r in
                Toggle(r, isOn: Binding(get: { picked.contains(r) }, set: { if $0 { picked.insert(r) } else { picked.remove(r) } }))
                    .toggleStyle(.checkbox)
            }
            Text("Gets new branches and tags. Branches deleted on the remote are removed here too. Nothing is pushed.")
                .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(picked.count == remotes.count ? "None" : "All") { picked = picked.count == remotes.count ? [] : Set(remotes) }
                    .buttonStyle(.link)
                Spacer()
                Button("Fetch") { fetch(remotes.filter(picked.contains)) }
                    .keyboardShortcut(.defaultAction).disabled(picked.isEmpty)
            }
        }
        .padding(14)
        .frame(width: 280)
    }
}

/// Right-side panel: one remote's branches, with create local / check out / look around / delete.
private struct RemoteBranchesPanel: View {
    let repo: Repository
    let remotes: [GitRemote]
    let branches: [GitBranch]
    let localNames: Set<String>
    let run: (String, @escaping () async throws -> Void) -> Void
    let branchFrom: (GitBranch) -> Void
    let delete: (GitBranch) -> Void
    let close: () -> Void
    @State private var remote = ""
    @State private var search = ""

    private var path: String { repo.path ?? "" }
    private var shown: [GitBranch] {
        branches.filter { $0.remote == remote && (search.isEmpty || $0.shortName.localizedCaseInsensitiveContains(search)) }
            .sorted { $0.date > $1.date }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Remote branches").font(.callout.weight(.semibold))
                    Spacer()
                    Button { close() } label: { Image(systemName: "xmark") }.buttonStyle(.borderless).help("Close")
                }
                if remotes.count > 1 {
                    Picker("", selection: $remote) { ForEach(remotes) { Text($0.name).tag($0.name) } }
                        .pickerStyle(.segmented).labelsHidden()
                } else {
                    Text(remote).font(.caption).foregroundColor(.secondary)
                }
                TextField("Search \(remote)", text: $search).textFieldStyle(.roundedBorder)
            }
            .padding(12)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(shown) { b in
                        let hasLocal = localNames.contains(b.shortName)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(b.shortName).font(.system(.callout, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                                if hasLocal { Badge("local", variant: .secondary) }
                            }
                            HStack(spacing: 2) {
                                Text(b.date.formatted(.relative(presentation: .named))).font(.caption).foregroundColor(.secondary)
                                Spacer()
                                IconAction("plus.square", hasLocal ? "A local branch already exists" : "Create a local branch (stay on the current one)",
                                           disabled: hasLocal) {
                                    run("Creating \(b.shortName)…") { try await GitService.createLocal(path, from: b) }
                                }
                                IconAction("arrow.right.circle", hasLocal ? "Check out the local branch" : "Create a local branch and check it out") {
                                    run("Checking out \(b.shortName)…") { try await GitService.checkout(path, b) }
                                }
                                IconAction("eye", "Check out without a local branch, to look around (detached)") {
                                    run("Checking out \(b.name)…") { try await GitService.checkoutDetached(path, b) }
                                }
                                IconAction("arrow.triangle.branch", "New branch from this, with another name") { branchFrom(b) }
                                IconAction("doc.on.doc", "Copy name") { copyToPasteboard(b.name) }
                                IconAction("xmark.icloud", RepositoriesState.shared.manager.isProtected(b.shortName, in: repo) ? "Protected" : "Delete on \(remote)",
                                           tint: .red, disabled: RepositoriesState.shared.manager.isProtected(b.shortName, in: repo)) { delete(b) }
                            }
                        }
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        Divider()
                    }
                    if shown.isEmpty { Text("No branches").font(.caption).foregroundColor(.secondary).padding(12) }
                }
            }
        }
        .onAppear { if remote.isEmpty { remote = remotes.first?.name ?? "" } }
    }
}

/// A titled group that can be folded.
private struct BranchSection<Content: View>: View {
    let title: String
    let count: Int
    @ViewBuilder let content: () -> Content
    @State private var open: Bool

    init(title: String, count: Int, startOpen: Bool, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.count = count
        self.content = content
        _open = State(initialValue: startOpen)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { withAnimation(.easeInOut(duration: 0.15)) { open.toggle() } } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).rotationEffect(.degrees(open ? 90 : 0))
                    Text(title).font(.callout.weight(.semibold))
                    Text("\(count)").font(.caption).foregroundColor(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open { VStack(alignment: .leading, spacing: 0) { content() } }
        }
    }
}

// MARK: - Tidy up

/// Explains each clean-up step and runs only the ticked ones. Protected and current branches are never touched.
struct TidyUpSheet: View {
    @Environment(\.dismiss) private var dismiss
    let repo: Repository
    let items: [BranchItem]
    let base: String?
    let onDone: () -> Void
    @State private var deleteMerged = true
    @State private var deleteGone = false
    @State private var compact = false
    @State private var working: String?
    @State private var unpushed: [String: Int] = [:]
    @State private var typed = ""

    private var manager: RepositoryManager { RepositoriesState.shared.manager }
    private var chosen: [BranchItem] { (deleteMerged ? merged : []) + (deleteGone ? gone : []) }
    private var risky: [BranchItem] { chosen.filter { (unpushed[$0.name] ?? 0) > 0 } }
    private func safe(_ i: BranchItem) -> Bool { i.local != nil && !i.isCurrent && !manager.isProtected(i.name, in: repo) }
    private var merged: [BranchItem] { items.filter { safe($0) && $0.isMerged } }
    private var gone: [BranchItem] { items.filter { safe($0) && $0.gone && !$0.isMerged } }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Tidy up \(repo.name)").font(.headline)
            step($deleteMerged, "Delete merged branches on this Mac (\(merged.count))",
                 "Their work is already in \(base ?? "the default branch"). Copies on the remote stay.", merged)
            step($deleteGone, "Delete branches removed on the remote (\(gone.count))",
                 "Someone deleted them on the server. They are not merged, so any commit only here is lost.", gone)
            Toggle(isOn: $compact) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Compact the repository")
                    Text("Removes leftovers of deleted branches and packs history (git gc). Can take a minute on big repositories.")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            .toggleStyle(.checkbox)
            Text("Protected and current branches are always skipped.").font(.caption).foregroundColor(.secondary)
            if !risky.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Label("\(risky.count) branch\(risky.count == 1 ? " has" : "es have") commits that are on no remote. Those commits will be lost.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.caption.weight(.medium)).foregroundColor(.orange)
                    Text(risky.map { "\($0.name) (\(unpushed[$0.name]!))" }.joined(separator: ", "))
                        .font(.system(.caption, design: .monospaced)).foregroundColor(.secondary).lineLimit(4)
                }
                TypeToConfirm(word: "delete", text: $typed)
            }
            HStack {
                if let working { ProgressView().controlSize(.small); Text(working).font(.caption) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(working != nil)
                Button("Tidy Up") { Task { await run() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(working != nil || !((deleteMerged && !merged.isEmpty) || (deleteGone && !gone.isEmpty) || compact)
                              || (!risky.isEmpty && typed != "delete"))
            }
        }
        .padding(20)
        .frame(width: 520)
        .task {
            for i in merged + gone { unpushed[i.name] = await GitService.unpushedCount(repo.path ?? "", branch: i.name) }
        }
    }

    private func step(_ on: Binding<Bool>, _ title: String, _ hint: String, _ list: [BranchItem]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: on) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    Text(hint).font(.caption).foregroundColor(.secondary)
                }
            }
            .toggleStyle(.checkbox)
            .disabled(list.isEmpty)
            if !list.isEmpty {
                Text(list.map(\.name).joined(separator: ", "))
                    .font(.system(.caption, design: .monospaced)).foregroundColor(.secondary)
                    .lineLimit(3).padding(.leading, 22)
            }
        }
    }

    private func run() async {
        let path = repo.path ?? ""
        var errors: [String] = [], deleted = 0, freed: Int64 = 0
        var names: [String] = []
        if deleteMerged { names += merged.map(\.name) }
        if deleteGone { names += gone.map(\.name) }
        if !names.isEmpty {
            working = "Deleting \(names.count) branches…"
            errors = await GitService.deleteLocal(path, names)
            deleted = names.count - errors.count
        }
        if compact {
            working = "Compacting…"
            freed = await GitService.cleanUp(path)
        }
        working = nil
        let state = RepositoriesState.shared
        var msg = [deleted > 0 ? "Deleted \(deleted) branch\(deleted == 1 ? "" : "es")" : nil,
                   compact ? "freed \(freed.bytesText)" : nil].compactMap { $0 }.joined(separator: ", ")
        if msg.isEmpty { msg = "Nothing to do" }
        state.toastQueue.enqueue(message: msg)
        if !errors.isEmpty { state.alertQueue.enqueue(title: "Some Branches Were Not Deleted", message: errors.joined(separator: "\n")) }
        onDone()
        dismiss()
    }
}

// MARK: - Small sheets

struct AddRemoteSheet: View {
    @Environment(\.dismiss) private var dismiss
    let path: String
    let onDone: () -> Void
    @State private var name = ""
    @State private var url = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add Remote").font(.headline)
            FormField(label: "Name") { TextField("upstream", text: $name).textFieldStyle(.roundedBorder) }
            FormField(label: "URL") { TextField("git@github.com:org/repo.git", text: $url).textFieldStyle(.roundedBorder) }
            if let error { Text(error).font(.caption).foregroundColor(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add") {
                    Task {
                        do {
                            _ = try await GitService.check(path, ["remote", "add", "--", name.trimmingCharacters(in: .whitespaces), url.trimmingCharacters(in: .whitespaces)])
                            onDone(); dismiss()
                        } catch { self.error = error.localizedDescription }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || url.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

/// Global protected branch patterns, one per line. `release/*` protects every branch under release/.
struct ProtectedPatternsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var text = RepositoriesState.shared.manager.protectedPatterns.joined(separator: "\n")

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Protected in every repository").font(.headline)
            Text("One per line. `release/*` covers every branch under release/. These are never deleted here. Use Protect on a branch to protect it in one repository only.")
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

// MARK: - Delete one branch

/// Deletes one branch here or on the remote. When the branch holds commits found nowhere else,
/// the branch name must be typed first.
struct DeleteBranchSheet: View {
    @Environment(\.dismiss) private var dismiss
    let repo: Repository
    let item: BranchItem
    let remote: Bool
    let base: String?
    let onDone: () -> Void
    @State private var lost: Int?
    @State private var typed = ""
    @State private var working = false

    private var path: String { repo.path ?? "" }
    private var remotes: String { item.remotes.compactMap(\.remote).joined(separator: ", ") }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(remote ? "Delete \(item.name) on \(remotes)?" : "Delete \(item.name) on this Mac?").font(.headline)
            Text(remote ? "This deletes it on the server for everyone." : "The copy on the remote, if any, stays.")
                .font(.callout).foregroundColor(.secondary)
            if let lost {
                if lost == 0 {
                    Label(remote ? "Its commits are also in other branches. Nothing is lost."
                                 : "All its commits are on a remote. Nothing is lost.", systemImage: "checkmark.circle.fill")
                        .font(.callout).foregroundColor(.green)
                } else {
                    Label(remote ? "\(lost) commit\(lost == 1 ? " is" : "s are") only on this remote branch. They will be lost."
                                 : "\(lost) commit\(lost == 1 ? " is" : "s are") on no remote. They will be lost.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.callout.weight(.medium)).foregroundColor(.orange)
                    TypeToConfirm(word: item.name, text: $typed)
                }
            } else {
                HStack { ProgressView().controlSize(.small); Text("Checking where its commits are…").font(.caption) }
            }
            HStack {
                if working { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(remote ? "Delete on Remote" : "Delete", role: .destructive) { Task { await run() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(lost == nil || working || ((lost ?? 0) > 0 && typed != item.name))
            }
        }
        .padding(20)
        .frame(width: 480)
        .task {
            if remote {
                var n = 0
                for b in item.remotes { n += await GitService.onlyHereCount(path, ref: b.ref) }
                lost = n
            } else {
                lost = await GitService.unpushedCount(path, branch: item.name)
            }
        }
    }

    private func run() async {
        let manager = RepositoriesState.shared.manager
        guard !manager.isProtected(item.name, in: repo), !item.isCurrent || remote else { return }
        working = true
        let errs = remote ? await GitService.deleteRemote(path, item.remotes) : await GitService.deleteLocal(path, [item.name])
        working = false
        if !errs.isEmpty {
            RepositoriesState.shared.alertQueue.enqueue(title: "Couldn't Delete \(item.name)", message: errs.joined(separator: "\n"))
        } else {
            RepositoriesState.shared.toastQueue.enqueue(message: "Deleted \(item.name)" + (remote ? " on \(remotes)" : ""))
        }
        onDone()
        dismiss()
    }
}

// MARK: - New branch

/// New branch from any local or remote branch, optionally checked out.
struct NewBranchSheet: View {
    @Environment(\.dismiss) private var dismiss
    let repo: Repository
    let branches: [GitBranch]
    let onDone: () -> Void
    @State private var start: String
    @State private var name = ""
    @State private var search = ""
    @State private var checkout = true
    @State private var error: String?
    @State private var working = false

    init(repo: Repository, branches: [GitBranch], start: String, onDone: @escaping () -> Void) {
        self.repo = repo; self.branches = branches; self.onDone = onDone
        _start = State(initialValue: start)
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespaces) }
    private var exists: Bool { branches.contains { !$0.isRemote && $0.shortName == trimmed } }
    private var shown: [GitBranch] {
        let list = branches.sorted { ($0.isRemote ? 1 : 0, $0.name) < ($1.isRemote ? 1 : 0, $1.name) }
        return search.isEmpty ? list : list.filter { $0.name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New Branch").font(.headline)
            FormField(label: "Name") {
                TextField("feature/LPVR-1234-short-name", text: $name).textFieldStyle(.roundedBorder)
            }
            if exists { Text("A local branch with this name exists.").font(.caption).foregroundColor(.orange) }
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Start from").font(.caption).foregroundColor(.secondary)
                    Text(start).font(.system(.callout, design: .monospaced).weight(.medium))
                }
                TextField("Search branches", text: $search).textFieldStyle(.roundedBorder)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(shown) { b in
                            HStack(spacing: 6) {
                                Image(systemName: b.name == start ? "largecircle.fill.circle" : "circle")
                                    .foregroundColor(b.name == start ? .accentColor : .secondary)
                                Text(b.name).font(.system(.callout, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                                if b.isCurrent { Badge("checked out", variant: .primary) }
                                Spacer()
                                Text(b.date.formatted(.relative(presentation: .named))).font(.caption).foregroundColor(.secondary)
                            }
                            .padding(.vertical, 4).padding(.horizontal, 6)
                            .contentShape(Rectangle())
                            .onTapGesture { start = b.name }
                        }
                    }
                }
                .frame(height: 220)
                .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 6))
            }
            Toggle("Check it out", isOn: $checkout).toggleStyle(.checkbox)
            if let error { Text(error).font(.caption).foregroundColor(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if working { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create") { Task { await create() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmed.isEmpty || exists || working)
            }
        }
        .padding(20)
        .frame(width: 520)
    }

    private func create() async {
        working = true
        do {
            try await GitService.createBranch(repo.path ?? "", name: trimmed, from: start, checkout: checkout)
            RepositoriesState.shared.toastQueue.enqueue(message: "Created \(trimmed) from \(start)")
            onDone()
            dismiss()
        } catch { self.error = error.localizedDescription }
        working = false
    }
}

// MARK: - VPN settings

/// Which Service Manager service brings up the VPN, and which git hosts need it.
struct VPNSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var services = ServiceManagerState.shared.manager
    private var manager: RepositoryManager { RepositoriesState.shared.manager }
    @State private var serviceID: UUID?
    @State private var hosts = ""
    @State private var status: String?
    @State private var checking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("VPN for private git hosts").font(.headline)
            Text("Before fetch, pull, push or clone on these hosts, DevDash checks the VPN service. If it is not running, DevDash starts it and waits while you type the VPN password.")
                .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            Picker("VPN service", selection: $serviceID) {
                Text("None").tag(UUID?.none)
                ForEach(services.servicesList) { Text($0.name).tag(Optional($0.id)) }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Hosts behind the VPN, one per line. Subdomains count too.").font(.caption).foregroundColor(.secondary)
                CodeEditor(text: $hosts, highlighter: { _ in })
                    .frame(height: 90)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.15)))
            }
            HStack(spacing: 8) {
                Button("Check Now") { Task { await check() } }.disabled(serviceID == nil || checking)
                if checking { ProgressView().controlSize(.small) }
                if let status { Text(status).font(.caption).foregroundColor(.secondary) }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    manager.vpnServiceID = serviceID
                    manager.vpnHosts = hosts.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onAppear {
            serviceID = manager.vpnServiceID ?? VPN.service?.id
            hosts = manager.vpnHosts.joined(separator: "\n")
        }
    }

    private func check() async {
        guard let id = serviceID, let rt = services.getRuntime(id: id) else { return }
        checking = true
        await rt.checkStatus()
        status = rt.isRunning ? "\(rt.config.name) is running." : "\(rt.config.name) is not running. It starts on the next fetch, or start it now in Service Manager."
        checking = false
    }
}
