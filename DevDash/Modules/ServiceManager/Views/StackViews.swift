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
                VStack(alignment: .leading, spacing: 22) {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 24) {
                            summary(stack, info).fixedSize()
                            Spacer(minLength: 16)
                            HStack(spacing: 10) { tiles(stack, info) }
                        }
                        VStack(alignment: .leading, spacing: 18) {
                            summary(stack, info)
                            FlowLayout(spacing: 10) { tiles(stack, info) }
                        }
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Members").font(.callout.weight(.semibold))
                            Text("in start order").font(.callout).foregroundColor(.secondary)
                        }
                        InfoBox {
                            ForEach(Array(stack.members.enumerated()), id: \.offset) { i, m in
                                if i > 0 { Divider().padding(.leading, 44) }
                                memberRow(i, m)
                            }
                        }
                    }
                    Text("Stopping skips members that another running stack also uses. Colima stops once no container is left on it.")
                        .font(.caption).foregroundColor(.secondary)
                }
                .padding(.horizontal, 24).padding(.vertical, 20)
            }
            .confirmAlert("Delete \(stack.name)?", isPresented: $confirmDelete,
                          message: "Deletes the stack only. Its services and containers are kept.",
                          word: "delete", action: "Delete") {
                state.selectedStackID = nil
                manager.delete(stack.id)
            }
        } else {
            Text("Stack not found").foregroundColor(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func summary(_ stack: Stack, _ info: StackInfo) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "square.stack.3d.up.fill").foregroundColor(info.status.color)
                Text(stack.name).font(.title2.weight(.semibold)).lineLimit(1)
            }
            ChipRow(chips: [
                (info.status.label, info.status.isWorking ? .orange : info.status == .up ? .green : info.status == .partial ? .orange : .secondary),
                ("\(info.running)/\(info.total) running", .secondary),
                info.isPinned ? ("Pinned", .secondary) : nil,
            ].compactMap { $0 })
            idleLine(stack, info)
        }
    }

    @ViewBuilder
    private func tiles(_ stack: Stack, _ info: StackInfo) -> some View {
        if info.status.isWorking {
            ProgressView().controlSize(.small).frame(width: 88, height: 52)
        } else if info.status == .down {
            tile("Start", "play.fill", tint: .accentColor) { Task { await manager.up(stack.id) } }
        } else {
            tile("Stop", "stop.fill", tint: .red) { Task { await manager.down(stack.id) } }
            tile("Restart", "arrow.clockwise") { Task { await manager.restart(stack.id) } }
            if info.status == .partial {
                tile("Start Rest", "play.fill", tint: .accentColor) { Task { await manager.up(stack.id) } }
            }
        }
        tile(info.isPinned ? "Unpin" : "Pin", info.isPinned ? "pin.slash" : "pin") { manager.setPinned(stack.id, !info.isPinned) }
        tile("Edit", "pencil") { state.stackToEdit = stack }
        tile("Delete", "trash", tint: .red) { confirmDelete = true }
    }

    private func tile(_ title: String, _ icon: String, tint: Color? = nil, _ action: @escaping () -> Void) -> some View {
        ActionTile(title, icon, tint: tint, action: action).frame(width: 88)
    }

    private func idleLine(_ stack: Stack, _ info: StackInfo) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "moon.zzz")
            if let min = stack.idleMinutes {
                Text("Stops after \(min) min without use" + (stack.activityScript.map { ", in use while \($0) says so" } ?? ""))
                if let at = info.stopsAt, info.status != .down {
                    Text("· next check")
                    Text(at, style: .time)
                }
            } else {
                Text("Never stops on its own")
            }
        }
        .font(.callout).foregroundColor(.secondary)
    }

    private func memberRow(_ i: Int, _ m: StackMember) -> some View {
        let running = manager.isRunning(m)
        let isService: Bool = { if case .service = m { true } else { false } }()
        return HStack(spacing: 12) {
            Text("\(i + 1)").font(.callout.monospacedDigit()).foregroundColor(.secondary).frame(width: 18)
            Image(systemName: isService ? "gearshape" : "shippingbox").foregroundColor(.secondary).frame(width: 18)
            Text(manager.name(of: m)).font(.callout)
            Spacer()
            HStack(spacing: 6) {
                Circle().fill(running ? AppTheme.statusRunning : AppTheme.statusStopped).frame(width: 8, height: 8)
                Text(running ? "Running" : "Stopped").font(.callout).foregroundColor(.secondary)
            }
            Image(systemName: "chevron.right").font(.caption).foregroundColor(.secondary).opacity(isService ? 1 : 0)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .pointerStyle(isService ? .link : nil)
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
        SheetForm(isNew ? "New Stack" : "Edit Stack", subtitle: "Services and engines that start and stop together.", width: 700, scrolls: true) {
            FormField(label: "Name") { TextField("iviva", text: $stack.name).textFieldStyle(.app) }
            InfoBox {
                CheckRow(on: stack.pinned == true, toggle: { stack.pinned = stack.pinned == true ? nil : true }) {
                    Text("Show in the menu bar Controls tab"); Spacer(minLength: 0)
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Members").font(.callout.weight(.semibold))
                    Text("in start order. Stop runs in reverse.").font(.callout).foregroundColor(.secondary)
                }
                InfoBox {
                    if stack.members.isEmpty { Text("No members yet").foregroundColor(.secondary).padding(14) }
                    ForEach(Array(stack.members.enumerated()), id: \.offset) { i, m in
                        if i > 0 { Divider() }
                        HStack(spacing: 10) {
                            Text("\(i + 1)").font(.callout.monospacedDigit()).foregroundColor(.secondary).frame(width: 18)
                            Image(systemName: { if case .engine = m { "shippingbox" } else { "gearshape" } }()).foregroundColor(.secondary)
                            Text(StackManager.shared.name(of: m))
                            Spacer()
                            moveButton("arrow.up", "Move up", disabled: i == 0) { move(i, -1) }
                            moveButton("arrow.down", "Move down", disabled: i == stack.members.count - 1) { move(i, 1) }
                            RemoveRowButton { stack.members.remove(at: i) }
                        }
                        .padding(.horizontal, 14).padding(.vertical, 6)
                    }
                }
                AddStackMemberButton(stack: $stack, services: services.manager.servicesList)
                InfoBox {
                    CheckRow(on: stack.stopEngineWhenEmpty, toggle: { stack.stopEngineWhenEmpty.toggle() }) {
                        Text("Stop the engine when the stack stops and no container is left on it"); Spacer(minLength: 0)
                    }
                }
            }
            FoldBox("Auto-stop", startOpen: stack.idleMinutes != nil) {
                Divider()
                VStack(alignment: .leading, spacing: 16) {
                    FormField(label: "Stop when idle for") {
                        HStack {
                            Picker(selection: $stack.idleMinutes) {
                                Text("Never").tag(Int?.none)
                                Text("15 min").tag(Optional(15))
                                Text("30 min").tag(Optional(30))
                                Text("60 min").tag(Optional(60))
                            } label: { EmptyView() }
                            .labelsHidden().fixedSize()
                            Spacer(minLength: 0)
                        }
                    }
                    FormField(label: "In use while this script exits 0", hint: "Checked every 5 minutes while the stack is up. The script gets $DEVDASH_IDLE_MIN.") {
                        HStack {
                            SearchPicker(items: [PickItem(id: String?.none, title: "None (idle once the time is up)")]
                                            + library.all.map { PickItem(id: Optional($0.name), title: $0.name) },
                                         selection: $stack.activityScript, icon: "scroll")
                            Spacer(minLength: 0)
                        }
                    }
                    .disabled(stack.idleMinutes == nil)
                    .opacity(stack.idleMinutes == nil ? 0.5 : 1)
                }
                .padding(14)
            }
        } footer: {
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Save") {
                stack.name = stack.name.trimmingCharacters(in: .whitespaces)
                StackManager.shared.upsert(stack)
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(stack.name.trimmingCharacters(in: .whitespaces).isEmpty || stack.members.isEmpty)
        }
        .frame(minHeight: 520, idealHeight: 700)
    }

    private func moveButton(_ icon: String, _ tip: String, disabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 13, weight: .medium)).foregroundColor(.secondary)
                .frame(width: 34, height: 34)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).pointerStyle(.link).tip(tip)
        .disabled(disabled).opacity(disabled ? 0.35 : 1)
    }

    private func move(_ i: Int, _ by: Int) {
        let j = i + by
        guard stack.members.indices.contains(j) else { return }
        stack.members.swapAt(i, j)
    }
}


/// "Add Member" opens the searchable list (engines and services as tabs). Members already in the stack are left out.
private struct AddStackMemberButton: View {
    @Binding var stack: Stack
    let services: [ServiceInfo]
    @State private var open = false
    @State private var pick: String? = nil

    private var items: [PickItem<String?>] {
        ContainerEngine.allCases.filter { !stack.members.contains(.engine($0.rawValue)) }
            .map { PickItem(id: Optional("e:" + $0.rawValue), title: $0.hostName, group: "Engines") }
        + services.filter { !stack.members.contains(.service($0.id)) }
            .map { PickItem(id: Optional("s:" + $0.id.uuidString), title: $0.name, group: "Services") }
    }

    var body: some View {
        Button { pick = nil; open = true } label: { Label("Add Member", systemImage: "plus") }
            .fixedSize()
            .popover(isPresented: $open, arrowEdge: .bottom) {
                SearchPickerList(items: items, selection: $pick) { open = false }
            }
            .onChange(of: pick) { _, v in
                guard let v else { return }
                let raw = String(v.dropFirst(2))
                if v.hasPrefix("e:") { stack.members.append(.engine(raw)) }
                else if let id = UUID(uuidString: raw) { stack.members.append(.service(id)) }
            }
    }
}
