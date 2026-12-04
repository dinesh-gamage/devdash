//
//  CredentialSidebarList.swift
//  DevDash
//
//  The Credentials sidebar with groups as folders, like Repositories.
//  A group is the credential's project. The group list (order, fold state, empty groups) is kept in
//  UserDefaults; groups that only exist on credentials are added at the end.
//  Drag a credential onto a folder to move it there, or onto a row to place it just above that row.
//  Drag a folder header onto another to reorder folders.
//

import SwiftUI
import Combine

/// Order and fold state of the credential groups. Names are the project names.
@MainActor
final class CredentialGroups: ObservableObject {
    static let shared = CredentialGroups()

    struct Group: Codable, Hashable { var name: String; var collapsed = false }

    @Published private(set) var stored: [Group]
    @Published var ungroupedCollapsed = UserDefaults.standard.bool(forKey: "credentials.ungroupedCollapsed") {
        didSet { UserDefaults.standard.set(ungroupedCollapsed, forKey: "credentials.ungroupedCollapsed") }
    }
    private static let key = "credentials.groups"

    private init() {
        stored = (UserDefaults.standard.data(forKey: Self.key))
            .flatMap { try? JSONDecoder().decode([Group].self, from: $0) } ?? []
    }

    private func persist() {
        if let d = try? JSONEncoder().encode(stored) { UserDefaults.standard.set(d, forKey: Self.key) }
    }

    /// Stored groups, then any project only found on credentials.
    func groups(projects: [String]) -> [Group] {
        var out = stored
        for p in projects where !out.contains(where: { $0.name.caseInsensitiveCompare(p) == .orderedSame }) {
            out.append(Group(name: p))
        }
        return out
    }

    func apply(_ list: [Group]) { stored = list; persist() }

    func add(_ name: String, projects: [String]) {
        var list = groups(projects: projects)
        guard !list.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { return }
        list.append(Group(name: name))
        apply(list)
    }

    func rename(_ old: String, to new: String, projects: [String]) {
        apply(groups(projects: projects).map { $0.name == old ? Group(name: new, collapsed: $0.collapsed) : $0 })
    }

    func remove(_ name: String, projects: [String]) {
        apply(groups(projects: projects).filter { $0.name != name })
    }

    func setCollapsed(_ name: String, _ on: Bool, projects: [String]) {
        apply(groups(projects: projects).map { $0.name == name ? Group(name: name, collapsed: on) : $0 })
    }
}

private enum CredEntry: Identifiable {
    /// nil = Ungrouped.
    case header(CredentialGroups.Group?)
    case item(Credential, groupName: String?)

    var id: String {
        switch self {
        case .header(let g): return "g:" + (g?.name ?? "\u{0}ungrouped")
        case .item(let c, _): return "c:" + c.id.uuidString
        }
    }
}

private struct GroupSheetRequest: Identifiable {
    let id = UUID()
    var renaming: String?
    var forCredential: UUID?
}

struct CredentialSidebarList: View {
    let toolbarButtons: [ToolbarButtonConfig]

    @ObservedObject private var state = CredentialsManagerState.shared
    @ObservedObject private var groupStore = CredentialGroups.shared
    @ObservedObject private var order = SidebarOrder.shared
    @State private var searchText = ""
    @State private var groupSheet: GroupSheetRequest?
    @State private var dropTarget: String?

    private static let orderKey = "credentials"
    private var manager: CredentialsManager { state.manager }
    private var isSearching: Bool { !searchText.isEmpty }
    private var projects: [String] { manager.projects }
    private var groups: [CredentialGroups.Group] { groupStore.groups(projects: projects) }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            SearchBox(text: $searchText, prompt: "Search credentials")
                .padding(.horizontal, 10).padding(.vertical, 8)
            if let error = manager.loadError {
                Text("Could not open credentials: \(error)").font(.caption).foregroundColor(.red).padding(8)
            }
            Divider()
            content
        }
        .sheet(item: $groupSheet) { CredentialGroupSheet(request: $0) }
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
            Menu {
                Button("All categories") { state.selectedCategory = nil }
                Divider()
                ForEach(CredentialCategory.all, id: \.self) { c in Button(c) { state.selectedCategory = c } }
            } label: {
                Image(systemName: state.selectedCategory == nil ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .pointerStyle(.link)
            .tip(state.selectedCategory ?? "Filter by category")
        }
        .padding(6)
        .background(AppTheme.toolbarBackground)
    }

    // MARK: Entries

    private func inGroup(_ c: Credential, _ name: String?) -> Bool {
        guard let name else { return c.project == nil }
        return (c.project ?? "").caseInsensitiveCompare(name) == .orderedSame
    }

    private func entries() -> [CredEntry] {
        let all = order.sorted(manager.credentials.filter { state.selectedCategory == nil || $0.category == state.selectedCategory },
                               key: Self.orderKey)
        if isSearching {
            return all.filter { $0.matches(searchText) || ($0.project ?? "").localizedCaseInsensitiveContains(searchText) }
                .map { .item($0, groupName: $0.project) }
        }
        let groups = self.groups
        let ungrouped = all.filter { $0.project == nil }
        guard !groups.isEmpty else { return ungrouped.map { .item($0, groupName: nil) } }
        var out: [CredEntry] = []
        for g in groups {
            out.append(.header(g))
            if !g.collapsed { out += all.filter { inGroup($0, g.name) }.map { .item($0, groupName: g.name) } }
        }
        if !ungrouped.isEmpty {
            out.append(.header(nil))
            if !groupStore.ungroupedCollapsed { out += ungrouped.map { .item($0, groupName: nil) } }
        }
        return out
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        let shown = entries()
        if shown.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "key").font(.system(size: 48)).foregroundColor(.secondary)
                Text(isSearching ? "No Results" : "No Credentials").font(.headline).foregroundColor(.secondary)
                Text(isSearching ? "Try a different search term" : "Add a credential to get started").font(.caption).foregroundColor(.secondary)
                if !isSearching {
                    Button { state.showingAddCredential = true } label: { Label("Add Credential", systemImage: "plus") }
                        .buttonStyle(.borderedProminent)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let indent: CGFloat = groups.isEmpty || isSearching ? 0 : 12
            List {
                ForEach(shown) { entry in
                    switch entry {
                    case .header(let g):
                        header(g)
                            .draggable(g.map { "g:" + $0.name } ?? "")
                            .dropDestination(for: String.self) { items, _ in drop(items, onHeader: g) } isTargeted: { on in
                                dropTarget = on ? entry.id : (dropTarget == entry.id ? nil : dropTarget)
                            }
                            .listRowBackground(dropTarget == entry.id ? Color.accentColor.opacity(0.18) : Color.clear)
                    case .item(let c, let groupName):
                        let row = itemRow(c, groupName: groupName, indent: indent)
                        if isSearching {
                            row
                        } else {
                            row
                                .draggable("c:" + c.id.uuidString)
                                .dropDestination(for: String.self) { items, _ in drop(items, before: c) } isTargeted: { on in
                                    dropTarget = on ? entry.id : (dropTarget == entry.id ? nil : dropTarget)
                                }
                                .overlay(alignment: .top) {
                                    if dropTarget == entry.id { Rectangle().fill(Color.accentColor).frame(height: 2) }
                                }
                        }
                    }
                }
            }
            .listStyle(.plain)
            .id(AppTheme.AccentColor.shared.current)
        }
    }

    // MARK: Header

    private func header(_ g: CredentialGroups.Group?) -> some View {
        let collapsed = g?.collapsed ?? groupStore.ungroupedCollapsed
        let count = manager.credentials.filter { inGroup($0, g?.name) }.count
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
                if let g { groupStore.setCollapsed(g.name, !g.collapsed, projects: projects) } else { groupStore.ungroupedCollapsed.toggle() }
            }
        }
        .contextMenu {
            if let g {
                Button("New Credential Here") { state.newCredentialProject = g.name; state.showingAddCredential = true }
                Button("Rename") { groupSheet = GroupSheetRequest(renaming: g.name) }
                Button("New Group") { groupSheet = GroupSheetRequest() }
                Divider()
                Button("Delete Group") {
                    // Nothing is deleted from the vault: its credentials move to Ungrouped.
                    manager.renameProject(g.name, to: nil)
                    groupStore.remove(g.name, projects: manager.projects)
                }
            } else {
                Button("New Group") { groupSheet = GroupSheetRequest() }
            }
        }
    }

    // MARK: Row

    private func itemRow(_ c: Credential, groupName: String?, indent: CGFloat) -> some View {
        let parts = [isSearching ? groupName : nil, c.username].compactMap { $0 }.filter { !$0.isEmpty }
        return ModuleSidebarListItem(
            icon: .image(systemName: CredentialCategory.icon(c.category), color: .accentColor),
            title: c.title,
            subtitle: parts.isEmpty ? nil : parts.joined(separator: " · "),
            actions: [
                ListItemAction(icon: "pencil", variant: .primary, tooltip: "Edit") { state.credentialToEdit = c },
                ListItemAction(icon: "trash", variant: .danger, tooltip: "Delete") {
                    state.credentialToDelete = c
                    state.showingDeleteConfirmation = true
                },
            ],
            isSelected: state.selectedCredential?.id == c.id,
            indent: indent,
            onTap: { state.selectedCredential = c }
        )
        .contextMenu {
            Menu("Move to Group") {
                ForEach(groups, id: \.name) { g in
                    Button(g.name) { manager.setProject([c.id], to: g.name) }.disabled(inGroup(c, g.name))
                }
                if c.project != nil {
                    Divider()
                    Button("Ungrouped") { manager.setProject([c.id], to: nil) }
                }
                Divider()
                Button("New Group") { groupSheet = GroupSheetRequest(forCredential: c.id) }
            }
            Divider()
            Button("Edit") { state.credentialToEdit = c }
            Button("Delete", role: .destructive) {
                state.credentialToDelete = c
                state.showingDeleteConfirmation = true
            }
        }
    }

    // MARK: Drag and drop
    // Payloads: "c:<credential id>" for a credential, "g:<group name>" for a group header.

    private func payload(_ items: [String]) -> (cred: UUID?, group: String?) {
        guard let s = items.first else { return (nil, nil) }
        if s.hasPrefix("c:") { return (UUID(uuidString: String(s.dropFirst(2))), nil) }
        if s.hasPrefix("g:") { return (nil, String(s.dropFirst(2))) }
        return (nil, nil)
    }

    /// On a header: a credential joins that group; a group moves above this one.
    private func drop(_ items: [String], onHeader g: CredentialGroups.Group?) -> Bool {
        dropTarget = nil
        let (cred, group) = payload(items)
        if let cred {
            withAnimation(.easeInOut(duration: 0.15)) { manager.setProject([cred], to: g?.name) }
            if let g, g.collapsed { groupStore.setCollapsed(g.name, false, projects: projects) }
            return true
        }
        if let group, group != g?.name {
            var list = groups
            guard let from = list.firstIndex(where: { $0.name == group }) else { return false }
            let moved = list.remove(at: from)
            let to = g.flatMap { t in list.firstIndex { $0.name == t.name } } ?? list.count
            list.insert(moved, at: to)
            withAnimation(.easeInOut(duration: 0.15)) { groupStore.apply(list) }
            return true
        }
        return false
    }

    /// On a row: the dragged credential joins that row's group, just above it.
    private func drop(_ items: [String], before target: Credential) -> Bool {
        dropTarget = nil
        guard let id = payload(items).cred, id != target.id else { return false }
        if manager.credentials.first(where: { $0.id == id })?.project != target.project {
            manager.setProject([id], to: target.project)
        }
        var list = order.sorted(manager.credentials.filter { inGroup($0, target.project) }, key: Self.orderKey)
        guard let moved = list.first(where: { $0.id == id }) else { return false }
        list.removeAll { $0.id == id }
        list.insert(moved, at: list.firstIndex { $0.id == target.id } ?? list.count)
        withAnimation(.easeInOut(duration: 0.15)) { order.move(list, key: Self.orderKey, from: IndexSet(), to: 0) }
        return true
    }
}

// MARK: - Group name sheet

private struct CredentialGroupSheet: View {
    let request: GroupSheetRequest
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    private var manager: CredentialsManager { CredentialsManagerState.shared.manager }
    private var store: CredentialGroups { CredentialGroups.shared }
    private var trimmed: String { name.trimmingCharacters(in: .whitespaces) }
    private var taken: Bool {
        store.groups(projects: manager.projects).contains {
            $0.name != request.renaming && $0.name.caseInsensitiveCompare(trimmed) == .orderedSame
        }
    }

    var body: some View {
        SheetForm(request.renaming == nil ? "New Group" : "Rename Group",
                  subtitle: request.renaming != nil
                    ? "Renames the group on every credential in it. Services that use them keep working."
                    : "Groups organise the sidebar. Drag credentials between them.") {
            FormField(label: "Name") {
                InputField("iviva, AWS, Personal", text: $name).onSubmit(save)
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
        .onAppear { name = request.renaming ?? "" }
    }

    private func save() {
        guard !trimmed.isEmpty, !taken else { return }
        if let old = request.renaming {
            store.rename(old, to: trimmed, projects: manager.projects)
            manager.renameProject(old, to: trimmed)
        } else {
            store.add(trimmed, projects: manager.projects)
            if let id = request.forCredential { manager.setProject([id], to: trimmed) }
        }
        dismiss()
    }
}
