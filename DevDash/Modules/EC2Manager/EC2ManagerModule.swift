//
//  EC2ManagerModule.swift
//  DevDash
//
//  Created by Dinesh Gamage on 2026-02-20.
//

import SwiftUI
import Combine

struct EC2ManagerModule: DevDashModule {
    let id = "ec2-manager"
    let name = "EC2 Manager"
    let icon = "cloud.fill"
    let description = "Track AWS EC2 instance IPs"
    let accentColor = Color.orange

    func makeSidebarView() -> AnyView {
        AnyView(EC2ManagerSidebarView())
    }

    func makeDetailView() -> AnyView {
        AnyView(EC2ManagerDetailView())
    }

    // MARK: - Backup Support

    var backupFileName: String {
        "ec2-groups.json"
    }

    func exportForBackup() async throws -> Data {
        let manager = EC2ManagerState.shared.manager
        let groups = manager.groups

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(groups)
    }
}

// MARK: - Shared State

@MainActor
class EC2ManagerState: ObservableObject {
    static let shared = EC2ManagerState()

    let alertQueue = AlertQueue()
    let toastQueue = ToastQueue()
    @Published var manager: InstanceGroupManager
    @Published var selectedGroup: InstanceGroup?

    // Group management
    @Published var showingAddGroup = false
    @Published var showingEditGroup = false
    @Published var showingJSONEditor = false
    @Published var groupToEdit: InstanceGroup?
    @Published var groupToDelete: InstanceGroup?
    @Published var showingDeleteGroupConfirmation = false

    // Instance management
    @Published var showingAddInstance = false
    @Published var showingEditInstance = false
    @Published var selectedGroupForInstance: InstanceGroup?
    @Published var instanceToEdit: EC2Instance?
    @Published var instanceToDelete: EC2Instance?
    @Published var showingDeleteInstanceConfirmation = false
    @Published var instanceToRestart: EC2Instance?
    @Published var showingRestartInstanceConfirmation = false
    @Published var restartConfirmationText = ""
    @Published var showingHealthCheckResults = false
    @Published var healthCheckInstance: EC2Instance?
    @Published var healthCheckData: [String: Any]?

    // Tunnel management
    @Published var showingAddTunnel = false
    @Published var showingEditTunnel = false
    @Published var selectedGroupForTunnel: InstanceGroup?
    @Published var tunnelToEdit: SSHTunnel?
    @Published var tunnelToDelete: SSHTunnel?
    @Published var showingDeleteTunnelConfirmation = false

    private var cancellables = Set<AnyCancellable>()

    private init() {
        self.manager = InstanceGroupManager(alertQueue: alertQueue, toastQueue: toastQueue)

        // Forward manager changes to state so sidebar updates
        manager.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        .store(in: &cancellables)
    }
}

// MARK: - Sidebar View

struct EC2ManagerSidebarView: View {
    @ObservedObject var state = EC2ManagerState.shared

    var body: some View {
        ModuleSidebarList(
            toolbarButtons: [
                ToolbarButtonConfig(icon: "plus.circle", help: "New Group") {
                    state.showingAddGroup = true
                },
                ToolbarButtonConfig(icon: "square.and.arrow.down", help: "Import Groups") {
                    state.manager.importGroups()
                },
                ToolbarButtonConfig(icon: "square.and.arrow.up", help: "Export Groups") {
                    state.manager.exportGroups()
                },
                ToolbarButtonConfig(icon: "curlybraces", help: "Edit as JSON") {
                    state.showingJSONEditor = true
                }
            ],
            items: state.manager.groups,
            emptyState: EmptyStateConfig(
                icon: "cloud",
                title: "No Instance Groups",
                subtitle: "Add a group to get started",
                buttonText: "New Group",
                buttonIcon: "plus",
                buttonAction: { state.showingAddGroup = true }
            ),
            selectedItem: $state.selectedGroup,
            searchEnabled: true,
            searchPlaceholder: "Search groups and instances",
            searchFilter: { g, t in g.name.localizedCaseInsensitiveContains(t) || g.region.localizedCaseInsensitiveContains(t) || g.awsProfile.localizedCaseInsensitiveContains(t) || g.instances.contains { $0.name.localizedCaseInsensitiveContains(t) || $0.instanceId.localizedCaseInsensitiveContains(t) } },
            orderKey: "ec2Groups"
        ) { group, isSelected in
            let recentCount = group.instances.filter { $0.lastKnownIP != nil && $0.fetchError == nil }.count

            return ModuleSidebarListItem(
                icon: .none,
                title: group.name,
                subtitle: "\(group.region) · \(group.instances.count) instance\(group.instances.count == 1 ? "" : "s")",
                badge: recentCount > 0 ? Badge("\(recentCount)", variant: .primary) : nil,
                actions: [
                    ListItemAction(icon: "pencil", variant: .primary, tooltip: "Edit group") {
                        state.groupToEdit = group
                        state.showingEditGroup = true
                    },
                    ListItemAction(icon: "trash", variant: .danger, tooltip: "Delete group") {
                        state.groupToDelete = group
                        state.showingDeleteGroupConfirmation = true
                    }
                ],
                isSelected: isSelected,
                onTap: { state.selectedGroup = group }
            )
        }
        .sheet(isPresented: $state.showingAddGroup) {
            AddInstanceGroupView(manager: state.manager)
        }
        .sheet(isPresented: $state.showingEditGroup) {
            if let group = state.groupToEdit {
                EditInstanceGroupView(manager: state.manager, group: group)
            }
        }
        .sheet(isPresented: $state.showingJSONEditor) {
            InstanceGroupJSONEditorView(manager: state.manager)
        }
        .alertQueue(state.alertQueue)
        .confirmAlert("Delete \(state.groupToDelete?.name ?? "group")?", isPresented: $state.showingDeleteGroupConfirmation,
                      message: "Deletes the group and its \(state.groupToDelete?.instances.count ?? 0) instance(s) from DevDash. Nothing changes on AWS.",
                      word: "delete", action: "Delete") {
            if let group = state.groupToDelete,
               let index = state.manager.groups.firstIndex(where: { $0.id == group.id }) {
                let groupName = group.name
                // Clear selection if deleting selected group
                if state.selectedGroup?.id == group.id {
                    state.selectedGroup = nil
                }
                state.manager.deleteGroup(at: IndexSet(integer: index))
                state.toastQueue.enqueue(message: "'\(groupName)' deleted")
            }
            state.groupToDelete = nil
        }
        .onAppear {
            AppTheme.AccentColor.shared.set(.orange)
        }
    }
}

// MARK: - Detail View

struct EC2ManagerDetailView: View {
    @ObservedObject var state = EC2ManagerState.shared

    var body: some View {
        if let group = state.selectedGroup {
            InstanceGroupDetailView(manager: state.manager, groupId: group.id)
                .id(group.id)
        } else {
            VStack(spacing: 12) {
                Image(systemName: "cloud")
                    .font(.system(size: 44))
                    .foregroundColor(.secondary)
                Text("Select an Instance Group")
                    .font(.title3.weight(.semibold))
                Text("Pick a group in the sidebar to see its instances and tunnels.")
                    .font(.callout)
                    .foregroundColor(.secondary)
                Button { state.showingAddGroup = true } label: { Label("New Group", systemImage: "plus") }
                    .controlSize(.large)
                    .padding(.top, 6)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
