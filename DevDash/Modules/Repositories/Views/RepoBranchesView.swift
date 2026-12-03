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
    @State private var items: [BranchItem] = []
    @State private var remotes: [GitRemote] = []
    @State private var base: String?
    @State private var busy: String?
    @State private var filter = ""
    @State private var showTidy = false
    @State private var showPatterns = false
    @State private var showAddRemote = false
    @State private var confirm: ConfirmDelete?

    struct ConfirmDelete: Identifiable {
        let item: BranchItem
        let remote: Bool
        var id: String { item.name + (remote ? "@r" : "") }
    }

    private var manager: RepositoryManager { state.manager }
    private var path: String { repo.path ?? "" }
    private func isProtected(_ i: BranchItem) -> Bool { manager.isProtected(i.name, in: repo) }

    private enum Group: String, CaseIterable {
        case current = "Current", protected = "Protected", merged = "Merged, safe to delete",
             gone = "Deleted on the remote", other = "Other branches", remoteOnly = "Only on the remote"
    }

    private func group(of i: BranchItem) -> Group {
        if i.isCurrent { return .current }
        if isProtected(i) { return .protected }
        if i.local == nil { return .remoteOnly }
        if i.isMerged { return .merged }
        if i.gone { return .gone }
        return .other
    }

    private var shown: [BranchItem] {
        filter.isEmpty ? items : items.filter { $0.name.localizedCaseInsensitiveContains(filter) || $0.subject.localizedCaseInsensitiveContains(filter) }
    }

    var body: some View {
        VStack(spacing: 0) {
            remotesBar
            Divider()
            toolbar
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(Group.allCases, id: \.self) { g in
                        let list = shown.filter { group(of: $0) == g }
                        if !list.isEmpty { BranchSection(title: g.rawValue, count: list.count, startOpen: g != .remoteOnly) {
                            ForEach(list) { row($0) }
                        } }
                    }
                    if shown.isEmpty { Text(items.isEmpty ? "Loading…" : "No branches match").foregroundColor(.secondary) }
                    Text("Protected: \(manager.protectedPatterns.joined(separator: ", "))\(repo.protectedBranches.isEmpty ? "" : ", " + repo.protectedBranches.joined(separator: ", ")). ")
                        .font(.caption).foregroundColor(.secondary)
                    + Text("Merged means merged into \(base ?? "the default branch").").font(.caption).foregroundColor(.secondary)
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .task { await reload() }
        .sheet(isPresented: $showTidy) { TidyUpSheet(repo: repo, items: items, base: base) { Task { await reload() } } }
        .sheet(isPresented: $showPatterns) { ProtectedPatternsSheet() }
        .sheet(isPresented: $showAddRemote) { AddRemoteSheet(path: path) { Task { await reload() } } }
        .sheet(item: $confirm) { c in
            DeleteBranchSheet(repo: repo, item: c.item, remote: c.remote, base: base) { Task { await reload() } }
        }
    }

    // MARK: Remotes

    private var remotesBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "network").foregroundColor(.secondary)
            if remotes.isEmpty { Text("No remote, local only").font(.callout).foregroundColor(.secondary) }
            ForEach(remotes) { r in
                Menu {
                    Button("Copy URL") { copyToPasteboard(r.fetchURL) }
                    if let web = r.webURL { Button("Open in Browser") { NSWorkspace.shared.open(web) } }
                    Divider()
                    Button("Remove Remote…", role: .destructive) { Task { await removeRemote(r) } }
                } label: {
                    HStack(spacing: 4) {
                        Text(r.name).font(.callout.weight(.medium))
                        Text(r.webURL?.host().map { $0 + (r.webURL?.path ?? "") } ?? r.fetchURL)
                            .font(.callout).foregroundColor(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            Button { showAddRemote = true } label: { Image(systemName: "plus") }
                .buttonStyle(.borderless).help("Add a remote")
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
    }

    // MARK: Toolbar

    private var toolbar: some View {
        HStack(spacing: 10) {
            TextField("Find a branch", text: $filter).textFieldStyle(.roundedBorder).frame(minWidth: 140, maxWidth: 260)
            if let busy {
                ProgressView().controlSize(.small)
                Text(busy).font(.caption).foregroundColor(.secondary)
            }
            Spacer(minLength: 8)
            Button { Task { await run("Fetching from remotes…") { _ = try await GitService.fetchAll(path) } } } label: {
                Label("Fetch", systemImage: "arrow.down.circle")
            }
            .help("Get the latest branches from every remote. Branches deleted there are removed here too.")
            Button { showTidy = true } label: { Label("Tidy Up…", systemImage: "trash") }
                .help("Delete branches you no longer need and compact the repository")
            Menu {
                Button("Protected Branches…") { showPatterns = true }
                Button("Reload") { Task { await reload() } }
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).fixedSize()
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
    }

    // MARK: Row

    private func row(_ i: BranchItem) -> some View {
        let prot = isProtected(i)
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
            Menu {
                if !i.isCurrent { Button("Check Out") { Task { await checkout(i) } } }
                Button("Copy Name") { copyToPasteboard(i.name) }
                Divider()
                Button(prot ? "Unprotect" : "Protect") { manager.setProtected(i.name, !prot, in: repo) }
                if !prot && !i.isCurrent {
                    Divider()
                    if i.local != nil { Button("Delete on This Mac…", role: .destructive) { confirm = .init(item: i, remote: false) } }
                    if !i.remotes.isEmpty { Button("Delete on Remote…", role: .destructive) { confirm = .init(item: i, remote: true) } }
                }
            } label: { Image(systemName: "ellipsis") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 10)
        .background(i.isCurrent ? Color.accentColor.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { if !i.isCurrent { Task { await checkout(i) } } }
    }

    // MARK: Actions

    private func reload() async {
        guard repo.isCloned else { return }
        let r = await GitService.branches(path)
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

    private func removeRemote(_ r: GitRemote) async {
        let a = NSAlert()
        a.messageText = "Remove remote '\(r.name)'?"
        a.informativeText = "Only this clone forgets it. Nothing changes on the server."
        a.addButton(withTitle: "Cancel")
        a.addButton(withTitle: "Remove")
        guard a.runModal() == .alertSecondButtonReturn else { return }
        await run("Removing \(r.name)…") { _ = try await GitService.check(path, ["remote", "remove", r.name]) }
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
