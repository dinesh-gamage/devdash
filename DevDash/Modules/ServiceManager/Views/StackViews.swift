//
//  StackViews.swift
//  DevDash
//
//  Stacks in Service Manager: the section at the top of the sidebar, the detail page and the editor.
//

import SwiftUI

// MARK: - Shared bits

extension StackStatus {
    var color: Color {
        switch self {
        case .up: AppTheme.statusRunning
        case .partial: .orange
        case .down: AppTheme.statusStopped
        case .working: .orange
        }
    }
    var isWorking: Bool { if case .working = self { true } else { false } }
}

/// Up / Down / Restart buttons for a stack, in the app's button style.
struct StackActionButtons: View {
    let info: StackInfo
    private var manager: StackManager { StackManager.shared }

    var body: some View {
        if info.status.isWorking {
            ProgressView().controlSize(.small).frame(width: 32, height: 32)
        } else if info.status == .down {
            VariantButton(icon: "play.fill", variant: .primary, tooltip: "Start stack") { Task { await manager.up(info.id) } }
        } else {
            VariantButton(icon: "stop.fill", variant: .danger, tooltip: "Stop stack") { Task { await manager.down(info.id) } }
            VariantButton(icon: "arrow.clockwise", variant: .primary, tooltip: "Restart stack") { Task { await manager.restart(info.id) } }
            if info.status == .partial {
                VariantButton(icon: "play.fill", variant: .primary, tooltip: "Start the members that are stopped") { Task { await manager.up(info.id) } }
            }
        }
    }
}

// MARK: - Sidebar list

/// Stacks tab: same list, hover actions and drag order as the services list.
struct StacksSidebarList: View {
    @ObservedObject private var manager = StackManager.shared
    @ObservedObject private var state = ServiceManagerState.shared

    var body: some View {
        ModuleSidebarList(
            toolbarButtons: [
                ToolbarButtonConfig(icon: "plus.circle", help: "New Stack") { state.stackToEdit = Stack(name: "") }
            ],
            items: manager.infos,
            emptyState: EmptyStateConfig(
                icon: "square.stack.3d.up",
                title: "No Stacks",
                subtitle: "Group services to start and stop them together",
                buttonText: "New Stack",
                buttonIcon: "plus",
                buttonAction: { state.stackToEdit = Stack(name: "") }
            ),
            selectedItem: Binding(
                get: { manager.infos.first { $0.id == state.selectedStackID } },
                set: { state.selectedStackID = $0?.id }
            ),
            searchEnabled: true,
            searchPlaceholder: "Search stacks...",
            searchFilter: { info, text in info.name.localizedCaseInsensitiveContains(text) },
            headerContent: { ServiceSidebarTabsView() },
            orderKey: "stacks",
            orderGroup: { $0.isPinned ? 0 : 1 }
        ) { info, isSelected in
            ModuleSidebarListItem(
                icon: .image(systemName: "square.stack.3d.up.fill", color: info.status.color),
                title: info.name,
                subtitle: info.status.isWorking ? info.status.label : "\(info.running)/\(info.total) running",
                badge: info.isPinned ? Badge("Pinned", icon: "pin.fill", variant: .secondary) : nil,
                actions: actions(info),
                isSelected: isSelected,
                onTap: { state.selectedStackID = info.id }
            )
        }
    }

    private func actions(_ info: StackInfo) -> [ListItemAction] {
        guard !info.status.isWorking else { return [] }
        var a: [ListItemAction] = []
        if info.status == .down {
            a.append(ListItemAction(icon: "play.fill", tooltip: "Start stack") { Task { await manager.up(info.id) } })
        } else {
            a.append(ListItemAction(icon: "stop.fill", variant: .danger, tooltip: "Stop stack") { Task { await manager.down(info.id) } })
            a.append(ListItemAction(icon: "arrow.clockwise", tooltip: "Restart stack") { Task { await manager.restart(info.id) } })
            if info.status == .partial {
                a.append(ListItemAction(icon: "play.fill", tooltip: "Start the members that are stopped") { Task { await manager.up(info.id) } })
            }
        }
        a.append(ListItemAction(icon: info.isPinned ? "pin.slash" : "pin",
                                tooltip: info.isPinned ? "Unpin from Controls" : "Pin to Controls (menu bar panel)") {
            manager.setPinned(info.id, !info.isPinned)
        })
        return a
    }
}

// MARK: - Detail

struct StackDetailView: View {
    let stackID: UUID
    @ObservedObject private var manager = StackManager.shared
    @ObservedObject private var state = ServiceManagerState.shared
    @State private var confirmDelete = false

    var body: some View {
        if let stack = manager.stack(stackID), let info = manager.infos.first(where: { $0.id == stackID }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 12) {
                        Image(systemName: "square.stack.3d.up.fill").font(.title2).foregroundColor(info.status.color)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(stack.name).font(AppTheme.h1)
                            Text(info.status.label + (info.status.isWorking ? "" : " · \(info.running)/\(info.total)"))
                                .font(.callout).foregroundColor(.secondary)
                        }
                        Spacer()
                        StackActionButtons(info: info)
                        VariantButton(icon: info.isPinned ? "pin.slash" : "pin", variant: .primary,
                                      tooltip: info.isPinned ? "Unpin from Controls" : "Pin to Controls (menu bar panel)") {
                            manager.setPinned(stack.id, !info.isPinned)
                        }
                        VariantButton(icon: "pencil", variant: .primary, tooltip: "Edit") { state.stackToEdit = stack }
                        VariantButton(icon: "trash", variant: .danger, tooltip: "Delete") { confirmDelete = true }
                    }
                    idleLine(stack, info)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Members, in start order").font(.caption.weight(.semibold)).foregroundColor(.secondary).padding(.bottom, 6)
                        ForEach(Array(stack.members.enumerated()), id: \.offset) { i, m in
                            memberRow(i, m)
                            if i < stack.members.count - 1 { Divider() }
                        }
                    }
                    .padding(12)
                    .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
                    Text("Stopping skips members that another running stack also uses. Colima stops once no container is left on it.")
                        .font(.caption).foregroundColor(.secondary)
                }
                .padding(24)
            }
            .alert("Delete Stack", isPresented: $confirmDelete) {
                Button("Cancel", role: .cancel) {}
                Button("Delete", role: .destructive) {
                    state.selectedStackID = nil
                    manager.delete(stack.id)
                }
            } message: {
                Text("Delete '\(stack.name)'? Its services are kept.")
            }
        } else {
            Text("Stack not found").foregroundColor(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func idleLine(_ stack: Stack, _ info: StackInfo) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "moon.zzz").foregroundColor(.secondary)
            if let min = stack.idleMinutes {
                Text("Stops after \(min) min without use" + (stack.activityScript.map { ". In use while \($0) says so" } ?? "") + ".")
                if let at = info.stopsAt, info.status != .down {
                    Text("Next check after").foregroundColor(.secondary)
                    Text(at, style: .time).foregroundColor(.secondary)
                }
            } else {
                Text("Never stops on its own.")
            }
        }
        .font(.callout)
    }

    private func memberRow(_ i: Int, _ m: StackMember) -> some View {
        let running = manager.isRunning(m)
        return HStack(spacing: 10) {
            Text("\(i + 1)").font(.caption.monospacedDigit()).foregroundColor(.secondary).frame(width: 18)
            Circle().fill(running ? AppTheme.statusRunning : AppTheme.statusStopped).frame(width: 8, height: 8)
            Image(systemName: { if case .engine = m { "shippingbox" } else { "gearshape" } }()).foregroundColor(.secondary)
            Text(manager.name(of: m))
            Spacer()
            Text(running ? "Running" : "Stopped").font(.caption).foregroundColor(.secondary)
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .onTapGesture {
            if case .service(let id) = m, let rt = ServiceManagerState.shared.manager.getRuntime(id: id) {
                state.selectedService = rt
                state.sidebarTab = .services
            }
        }
    }
}

// MARK: - Editor

struct StackEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @State var stack: Stack
    @ObservedObject private var services = ServiceManagerState.shared
    @ObservedObject private var library = ScriptLibrary.shared

    private var isNew: Bool { StackManager.shared.stack(stack.id) == nil }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $stack.name)
                    Toggle("Show in the menu bar Controls tab", isOn: Binding(get: { stack.pinned == true }, set: { stack.pinned = $0 ? true : nil }))
                }
                Section("Members, in start order") {
                    ForEach(Array(stack.members.enumerated()), id: \.offset) { i, m in
                        HStack {
                            Text("\(i + 1).").foregroundColor(.secondary).monospacedDigit()
                            Text(StackManager.shared.name(of: m))
                            Spacer()
                            Button { move(i, -1) } label: { Image(systemName: "arrow.up") }.disabled(i == 0)
                            Button { move(i, 1) } label: { Image(systemName: "arrow.down") }.disabled(i == stack.members.count - 1)
                            Button { stack.members.remove(at: i) } label: { Image(systemName: "minus.circle.fill").foregroundColor(.red) }
                        }
                        .buttonStyle(.borderless)
                    }
                    Menu("Add Member") {
                        Section("Engines") {
                            ForEach(ContainerEngine.allCases) { e in
                                Button(e.hostName) { stack.members.append(.engine(e.rawValue)) }
                                    .disabled(stack.members.contains(.engine(e.rawValue)))
                            }
                        }
                        Section("Services") {
                            ForEach(services.manager.servicesList) { s in
                                Button(s.name) { stack.members.append(.service(s.id)) }
                                    .disabled(stack.members.contains(.service(s.id)))
                            }
                        }
                    }
                    Toggle("Stop the engine when the stack stops and no container is left on it", isOn: $stack.stopEngineWhenEmpty)
                }
                Section("Auto-stop") {
                    Picker("Stop when idle for", selection: $stack.idleMinutes) {
                        Text("Never").tag(Int?.none)
                        Text("15 min").tag(Optional(15))
                        Text("30 min").tag(Optional(30))
                        Text("60 min").tag(Optional(60))
                    }
                    Picker("In use while this script exits 0", selection: $stack.activityScript) {
                        Text("None (idle once the time is up)").tag(String?.none)
                        ForEach(library.all) { Text($0.name).tag(Optional($0.name)) }
                    }
                    .disabled(stack.idleMinutes == nil)
                    Text("Checked every 5 minutes while the stack is up. The script gets $DEVDASH_IDLE_MIN.")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            .formStyle(.grouped)
            .navigationTitle(isNew ? "New Stack" : "Edit Stack")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        stack.name = stack.name.trimmingCharacters(in: .whitespaces)
                        StackManager.shared.upsert(stack)
                        dismiss()
                    }
                    .disabled(stack.name.trimmingCharacters(in: .whitespaces).isEmpty || stack.members.isEmpty)
                }
            }
        }
        .frame(minWidth: 520, minHeight: 560)
    }

    private func move(_ i: Int, _ by: Int) {
        let j = i + by
        guard stack.members.indices.contains(j) else { return }
        stack.members.swapAt(i, j)
    }
}
