//
//  RepoSidebarList.swift
//  DevDash
//
//  The Repositories sidebar: ModuleSidebarList's look with user groups.
//  Groups fold, keep their fold state, and are ordered by drag and drop. Repos are dragged within a group
//  or into another one. The list is one flat ForEach (headers and rows) so the native .onMove does the drag.
//  A dragged header reorders groups only. A dragged repo joins the section it is dropped in.
//  Ungrouped repos sit last and keep their order in SidebarOrder ("repositories").
//

import SwiftUI

private enum RepoEntry: Identifiable {
    /// nil = the "Ungrouped" section.
    case header(RepoGroup?)
    case repo(Repository, groupName: String?)

    var id: String {
        switch self {
        case .header(let g): return "g:" + (g?.id.uuidString ?? "ungrouped")
        case .repo(let r, _): return "r:" + r.id.uuidString
        }
    }
}

/// A sheet request: new group (optionally for a repo) or rename.
private struct GroupSheetRequest: Identifiable {
    let id = UUID()
    var renaming: RepoGroup?
    var forRepo: UUID?
}

struct RepoSidebarList: View {
    let toolbarButtons: [ToolbarButtonConfig]
    let emptyState: EmptyStateConfig

    @ObservedObject private var state = RepositoriesState.shared
    @ObservedObject private var order = SidebarOrder.shared
    @AppStorage("repositories.ungroupedCollapsed") private var ungroupedCollapsed = false
    @State private var searchText = ""
    @State private var groupSheet: GroupSheetRequest?
    @State private var toDeleteGroup: RepoGroup?

    private static let orderKey = "repositories"
    private var manager: RepositoryManager { state.manager }
    private var isSearching: Bool { !searchText.isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            SearchBox(text: $searchText, prompt: "Search repositories")
                .padding(.horizontal, 10).padding(.vertical, 8)
            Divider()
            content
        }
        .sheet(item: $groupSheet) { GroupNameSheet(request: $0) }
        .confirmAlert("Delete Group",
                      isPresented: Binding(get: { toDeleteGroup != nil }, set: { if !$0 { toDeleteGroup = nil } }),
                      message: "Delete the group '\(toDeleteGroup?.name ?? "")'? Its \(toDeleteGroup?.repoIDs.count ?? 0) repositories move to Ungrouped. Nothing on disk changes.",
                      word: "delete", action: "Delete Group") {
            if let g = toDeleteGroup { manager.deleteGroup(g.id) }
        }
    }

    // MARK: Toolbar

    private var toolbar: some View {
        HStack(spacing: 12) {
            ForEach(toolbarButtons.indices, id: \.self) { i in
                VariantButton(icon: toolbarButtons[i].icon, variant: toolbarButtons[i].variant,
                              tooltip: toolbarButtons[i].help, action: toolbarButtons[i].action)
            }
            VariantButton(icon: "folder.badge.plus", variant: .primary, tooltip: "New Group") {
                groupSheet = GroupSheetRequest()
            }
            Spacer()
        }
        .padding(6)
        .background(AppTheme.toolbarBackground)
    }

    // MARK: Entries

    /// Built once per render: headers and visible rows in sidebar order, or flat matches while searching.
    private func entries() -> [RepoEntry] {
        let byID = Dictionary(manager.repos.map { ($0.id, $0) }) { a, _ in a }
        let groups = manager.groups
        let grouped = Set(groups.flatMap(\.repoIDs))
        let ungrouped = order.sorted(manager.repos.filter { !grouped.contains($0.id) }, key: Self.orderKey)

        if isSearching {
            let t = searchText
            func hit(_ r: Repository, _ g: String?) -> Bool {
                r.name.localizedCaseInsensitiveContains(t) || r.origin.localizedCaseInsensitiveContains(t)
                    || (r.path ?? "").localizedCaseInsensitiveContains(t) || (g ?? "").localizedCaseInsensitiveContains(t)
            }
            var out: [RepoEntry] = []
            for g in groups {
                for id in g.repoIDs { if let r = byID[id], hit(r, g.name) { out.append(.repo(r, groupName: g.name)) } }
            }
            for r in ungrouped where hit(r, nil) { out.append(.repo(r, groupName: nil)) }
            return out
        }

        guard !groups.isEmpty else { return ungrouped.map { .repo($0, groupName: nil) } }
        var out: [RepoEntry] = []
        for g in groups {
            out.append(.header(g))
            if !g.collapsed { out += g.repoIDs.compactMap { byID[$0] }.map { .repo($0, groupName: g.name) } }
        }
        if !ungrouped.isEmpty {
            out.append(.header(nil))
            if !ungroupedCollapsed { out += ungrouped.map { .repo($0, groupName: nil) } }
        }
        return out
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        let shown = entries()
        if shown.isEmpty {
            emptyView
        } else {
            let indent: CGFloat = manager.groups.isEmpty || isSearching ? 0 : 12
            List {
                ForEach(shown) { entry in
                    switch entry {
                    case .header(let g):
                        header(g).moveDisabled(g == nil)
                    case .repo(let r, let groupName):
                        repoRow(r, groupName: groupName, indent: indent)
                    }
                }
                // Off while searching: matches are shown flat, so there is no place to drop into.
                .onMove(perform: isSearching ? nil : { from, to in move(shown, from: from, to: to) })
            }
            .listStyle(.plain)
            .id(AppTheme.AccentColor.shared.current)
        }
    }

    private var emptyView: some View {
        VStack(spacing: 12) {
            Image(systemName: emptyState.icon).font(.system(size: 48)).foregroundColor(.secondary)
            Text(isSearching ? "No Results" : emptyState.title).font(.headline).foregroundColor(.secondary)
            Text(isSearching ? "Try a different search term" : emptyState.subtitle).font(.caption).foregroundColor(.secondary)
            if !isSearching, let text = emptyState.buttonText, let action = emptyState.buttonAction {
                Button(action: action) {
                    if let icon = emptyState.buttonIcon { Label(text, systemImage: icon) } else { Text(text) }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Header

    private func header(_ g: RepoGroup?) -> some View {
        let collapsed = g?.collapsed ?? ungroupedCollapsed
        let count = g?.repoIDs.count ?? (manager.repos.count - Set(manager.groups.flatMap(\.repoIDs)).count)
        return HStack(spacing: 8) {
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold)).foregroundColor(.secondary)
                .rotationEffect(.degrees(collapsed ? 0 : 90))
                .frame(width: 14)
            Image(systemName: g == nil ? "tray" : "folder").foregroundColor(.secondary).frame(width: 18)
            Text(g?.name ?? "Ungrouped").font(.callout.weight(.semibold)).lineLimit(1)
            Text(String(count))
                .font(.caption).foregroundColor(.secondary)
                .padding(.horizontal, 6).padding(.vertical, 1)
                .background(Color.secondary.opacity(0.12), in: Capsule())
            Spacer(minLength: 0)
        }
        .frame(minHeight: 30)
        .padding(.vertical, 2)
        .padding(.horizontal, AppTheme.itemHorizontalPadding)
        .contentShape(Rectangle())
        .pointerStyle(.link)
        .help(collapsed ? "Click to open" : "Click to fold")
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.15)) {
                if let g { manager.setCollapsed(g.id, !g.collapsed) } else { ungroupedCollapsed.toggle() }
            }
        }
        .listRowBackground(Color.clear)
        .contextMenu {
            if let g {
                Button("Rename") { groupSheet = GroupSheetRequest(renaming: g) }
                Button("New Group") { groupSheet = GroupSheetRequest() }
                Divider()
                Button("Delete Group", role: .destructive) { deleteGroup(g) }
            } else {
                Button("New Group") { groupSheet = GroupSheetRequest() }
            }
        }
    }

    private func deleteGroup(_ g: RepoGroup) {
        if g.repoIDs.isEmpty { manager.deleteGroup(g.id) } else { toDeleteGroup = g }
    }

    // MARK: Repo row

    private func repoRow(_ repo: Repository, groupName: String?, indent: CGFloat) -> some View {
        // While searching, the group shows under the name so flat matches keep their context.
        let parts = [isSearching ? groupName : nil, repo.isCloned ? nil : "Not cloned"].compactMap { $0 }
        return ModuleSidebarListItem(
            icon: .image(systemName: "arrow.triangle.branch", color: repo.isCloned ? .cyan : .secondary),
            title: repo.name,
            subtitle: parts.isEmpty ? nil : parts.joined(separator: " · "),
            actions: [
                ListItemAction(icon: "doc.on.doc", tooltip: "Copy origin") { copyToPasteboard(repo.origin) },
                ListItemAction(icon: "pencil", tooltip: "Edit") { state.editing = repo },
                ListItemAction(icon: "trash", variant: .danger, tooltip: "Remove from list") { state.toDelete = repo },
            ],
            isSelected: state.selectedID == repo.id,
            indent: indent,
            onTap: { state.selectedID = repo.id }
        )
        .contextMenu {
            let current = manager.groupID(of: repo.id)
            Menu("Move to Group") {
                ForEach(manager.groups) { g in
                    Button(g.name) { manager.setGroup(repo.id, g.id) }.disabled(current == g.id)
                }
                if current != nil {
                    Divider()
                    Button("Ungrouped") { manager.setGroup(repo.id, nil) }
                }
                Divider()
                Button("New Group") { groupSheet = GroupSheetRequest(forRepo: repo.id) }
            }
            Divider()
            Button("Copy Origin") { copyToPasteboard(repo.origin) }
            Button("Edit") { state.editing = repo }
            Divider()
            Button("Remove from List", role: .destructive) { state.toDelete = repo }
        }
    }

    // MARK: Drag and drop

    private func move(_ shown: [RepoEntry], from: IndexSet, to: Int) {
        var list = shown
        list.move(fromOffsets: from, toOffset: to)
        let movedHeader = from.contains { if case .header = shown[$0] { return true } else { return false } }

        if movedHeader {
            // Group order only. Members stay in their groups.
            let ids = list.compactMap { e -> UUID? in if case .header(let g?) = e { return g.id } else { return nil } }
            manager.applyGroups(ids.compactMap { manager.group($0) })
            return
        }

        // A repo row joins the section above it. Rows above every header join the first section.
        var sections: [UUID?: [UUID]] = [:]
        var current: UUID?? = nil
        var pending: [UUID] = []
        var visible = Set<UUID>()
        for e in list {
            switch e {
            case .header(let g):
                if current == nil { sections[g?.id, default: []] += pending; pending = [] }
                current = .some(g?.id)
            case .repo(let r, _):
                visible.insert(r.id)
                if let c = current { sections[c, default: []].append(r.id) } else { pending.append(r.id) }
            }
        }
        if !pending.isEmpty { sections[nil, default: []] += pending }   // No headers: no groups.

        // Folded groups keep their hidden members after anything dropped on them.
        let newGroups = manager.groups.map { g -> RepoGroup in
            var copy = g
            let added = sections[g.id] ?? []
            copy.repoIDs = added + g.repoIDs.filter { !visible.contains($0) && !added.contains($0) }
            return copy
        }

        // Ungrouped order: shown rows in their new order, hidden ones (folded section) after.
        let nowGrouped = Set(newGroups.flatMap(\.repoIDs))
        let byID = Dictionary(manager.repos.map { ($0.id, $0) }) { a, _ in a }
        let ungroupedShown = (sections[nil] ?? []).compactMap { byID[$0] }
        let hidden = order.sorted(manager.repos.filter { !nowGrouped.contains($0.id) && !visible.contains($0.id) }, key: Self.orderKey)
        let ungrouped = ungroupedShown + hidden
        if !ungrouped.isEmpty { order.move(ungrouped, key: Self.orderKey, from: IndexSet(), to: 0) }

        manager.applyGroups(newGroups)
    }
}

// MARK: - Group name sheet

private struct GroupNameSheet: View {
    let request: GroupSheetRequest
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    private var trimmed: String { name.trimmingCharacters(in: .whitespaces) }
    private var manager: RepositoryManager { RepositoriesState.shared.manager }
    private var taken: Bool {
        manager.groups.contains { $0.id != request.renaming?.id && $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }
    }

    var body: some View {
        SheetForm(request.renaming == nil ? "New Group" : "Rename Group",
                  subtitle: request.forRepo.flatMap { manager.repo($0) }.map { "Creates the group and moves \($0.name) into it." }
                    ?? "Groups organise the sidebar. Drag repositories between them.") {
            FormField(label: "Name") {
                InputField("iviva, Personal, Serenspark", text: $name)
                    .onSubmit(save)
            }
            if taken { Notice("A group with this name already exists.") }
        } footer: {
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button(request.renaming == nil ? "Create" : "Save", action: save)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(trimmed.isEmpty || taken)
        }
        .onAppear { name = request.renaming?.name ?? "" }
    }

    private func save() {
        guard !trimmed.isEmpty, !taken else { return }
        if let g = request.renaming {
            manager.renameGroup(g.id, to: trimmed)
        } else {
            let id = manager.addGroup(trimmed)
            if let repo = request.forRepo { manager.setGroup(repo, id) }
        }
        dismiss()
    }
}
