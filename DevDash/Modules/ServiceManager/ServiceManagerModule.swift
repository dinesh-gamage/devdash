//
//  ServiceManagerModule.swift
//  DevDash
//
//  Created by Dinesh Gamage on 2026-02-20.
//

import SwiftUI
import Combine

struct ServiceManagerModule: DevDashModule {
    let id = "service-manager"
    let name = "Service Manager"
    let icon = "gearshape.2.fill"
    let description = "Manage local development services"
    let accentColor = Color.blue

    func makeSidebarView() -> AnyView {
        AnyView(ServiceManagerSidebarView())
    }

    func makeDetailView() -> AnyView {
        AnyView(ServiceManagerDetailView())
    }

    // MARK: - Backup Support

    var backupFileName: String {
        "services.json"
    }

    func exportForBackup() async throws -> Data {
        let manager = ServiceManagerState.shared.manager
        let configs = manager.services.map { $0.config }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(configs)
    }
}

// MARK: - Shared State

@MainActor
class ServiceManagerState: ObservableObject {
    static let shared = ServiceManagerState()

    let alertQueue = AlertQueue()
    let toastQueue = ToastQueue()
    @Published var manager: ServiceManager
    @Published var selectedService: ServiceRuntime?
    @Published var showingAddService = false
    @Published var showingEditService = false
    @Published var showingJSONEditor = false
    @Published var serviceToEdit: ServiceRuntime?
    @Published var serviceToDelete: ServiceRuntime?
    @Published var showingDeleteConfirmation = false
    @Published var selectedStackID: UUID?
    /// Sidebar tab. Kept across launches.
    @Published var sidebarTab: ServiceSidebarTab = ServiceSidebarTab(rawValue: UserDefaults.standard.string(forKey: "serviceManager.tab") ?? "") ?? .stacks {
        didSet { UserDefaults.standard.set(sidebarTab.rawValue, forKey: "serviceManager.tab") }
    }
    @Published var stackToEdit: Stack?

    private var cancellables = Set<AnyCancellable>()

    private init() {
        self.manager = ServiceManager(alertQueue: alertQueue, toastQueue: toastQueue)
        // Stacks need the service list, so they start after it.
        let toasts = toastQueue, alerts = alertQueue
        DispatchQueue.main.async { StackManager.shared.attach(toastQueue: toasts, alertQueue: alerts) }

        // Forward manager changes to state so sidebar updates
        manager.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        .store(in: &cancellables)
    }
}

// MARK: - Sidebar View

enum ServiceSidebarTab: String, CaseIterable, Identifiable {
    case stacks = "Stacks", services = "Services", scripts = "Scripts"
    var id: String { rawValue }
}

/// Stacks / Services switch shown under each list's toolbar.
struct ServiceSidebarTabsView: View {
    @ObservedObject var state = ServiceManagerState.shared
    var body: some View {
        Picker("", selection: $state.sidebarTab) {
            ForEach(ServiceSidebarTab.allCases) { Text("\($0.rawValue) (\(count($0)))").tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .padding(.horizontal, 10).padding(.vertical, 10)
    }

    private func count(_ tab: ServiceSidebarTab) -> Int {
        switch tab {
        case .stacks: StackManager.shared.stacks.count
        case .services: state.manager.servicesList.count
        case .scripts: ScriptLibrary.shared.all.count
        }
    }
}

struct ServiceManagerSidebarView: View {
    @ObservedObject var state = ServiceManagerState.shared

    var body: some View {
        VStack(spacing: 0) {
            // Tabs first, then the toolbar of the chosen tab.
            ServiceSidebarTabsView()
            Divider()
            switch state.sidebarTab {
            case .stacks: StacksSidebarList()
            case .services: servicesList
            case .scripts: ScriptsSidebarView()
            }
        }
        .sheet(isPresented: $state.showingAddService) {
            AddServiceView(manager: state.manager)
        }
        .sheet(isPresented: $state.showingEditService) {
            if let service = state.serviceToEdit {
                EditServiceView(manager: state.manager, service: service)
            }
        }
        .sheet(item: $state.stackToEdit) { stack in
            StackEditorView(stack: stack)
        }
        .sheet(isPresented: $state.showingJSONEditor) {
            JSONEditorView(manager: state.manager)
        }
        .alertQueue(state.alertQueue)
        .confirmAlert("Delete \(state.serviceToDelete?.config.name ?? "Service")?", isPresented: $state.showingDeleteConfirmation,
                      message: "Removes it from DevDash. Its folder and files stay. Stop it first if it is running.",
                      word: "delete", action: "Delete") {
            if let service = state.serviceToDelete {
                let serviceName = service.config.name
                if state.selectedService?.id == service.id { state.selectedService = nil }
                state.manager.deleteService(id: service.id)
                state.toastQueue.enqueue(message: "'\(serviceName)' deleted")
                state.serviceToDelete = nil
            }
        }
        // Keep the status true while you look: something outside DevDash can stop a service at any time.
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                state.manager.checkAllServices()
            }
        }
        .onAppear {
            AppTheme.AccentColor.shared.set(.blue)
            state.manager.checkAllServices()
        }
    }

    private var servicesList: some View {
        ModuleSidebarList(
            toolbarButtons: [
                ToolbarButtonConfig(icon: "plus.circle", help: "Add Service") {
                    state.showingAddService = true
                },
                ToolbarButtonConfig(icon: "square.and.arrow.down", help: "Import Services") {
                    state.manager.importServices()
                },
                ToolbarButtonConfig(icon: "square.and.arrow.up", help: "Export Services") {
                    state.manager.exportServices()
                },
                ToolbarButtonConfig(icon: "curlybraces", help: "Edit JSON") {
                    state.showingJSONEditor = true
                },
                ToolbarButtonConfig(icon: "arrow.clockwise", help: "Refresh All") {
                    state.manager.checkAllServices()
                }
            ],
            items: state.manager.servicesList,
            emptyState: EmptyStateConfig(
                icon: "gearshape.2",
                title: "No Services",
                subtitle: "Add a service to get started",
                buttonText: "Add Service",
                buttonIcon: "plus",
                buttonAction: { state.showingAddService = true }
            ),
            selectedItem: Binding(
                get: {
                    if let selected = state.selectedService {
                        return state.manager.servicesList.first(where: { $0.id == selected.id })
                    }
                    return nil
                },
                set: { newValue in
                    if let serviceInfo = newValue {
                        state.selectedService = state.manager.getRuntime(id: serviceInfo.id)
                    } else {
                        state.selectedService = nil
                    }
                }
            ),
            searchEnabled: true,
            searchPlaceholder: "Search services...",
            searchFilter: { serviceInfo, searchText in
                serviceInfo.name.localizedCaseInsensitiveContains(searchText) ||
                serviceInfo.command.localizedCaseInsensitiveContains(searchText) ||
                serviceInfo.workingDirectory.localizedCaseInsensitiveContains(searchText)
            },
            orderKey: "services",
            orderGroup: { $0.isPinned ? 0 : 1 }
        ) { serviceInfo, isSelected in
            // Build actions array based on service state
            var actions: [ListItemAction] = []

            if serviceInfo.isRunning {
                actions.append(
                    ListItemAction(icon: "stop.fill", variant: .danger, tooltip: "Stop") {
                        state.manager.getRuntime(id: serviceInfo.id)?.stop()
                    }
                )
                actions.append(
                    ListItemAction(icon: "arrow.clockwise", variant: .primary, tooltip: "Restart") {
                        state.manager.getRuntime(id: serviceInfo.id)?.restart()
                    }
                )
            } else {
                actions.append(
                    ListItemAction(icon: "play.fill", variant: .primary, tooltip: "Start") {
                        state.manager.getRuntime(id: serviceInfo.id)?.start()
                    }
                )
            }

            actions.append(
                ListItemAction(icon: serviceInfo.isPinned ? "pin.slash" : "pin", variant: .primary,
                               tooltip: serviceInfo.isPinned ? "Unpin from Controls" : "Pin to Controls (menu bar panel)") {
                    state.manager.setPinned(id: serviceInfo.id, !serviceInfo.isPinned)
                }
            )

            // Add divider and edit/delete
            actions.append(
                ListItemAction(icon: "pencil", variant: .primary, tooltip: "Edit") {
                    if let runtime = state.manager.getRuntime(id: serviceInfo.id) {
                        state.serviceToEdit = runtime
                        state.showingEditService = true
                    }
                }
            )
            actions.append(
                ListItemAction(icon: "trash", variant: .danger, tooltip: "Delete") {
                    if let runtime = state.manager.getRuntime(id: serviceInfo.id) {
                        state.serviceToDelete = runtime
                        state.showingDeleteConfirmation = true
                    }
                }
            )

            return ModuleSidebarListItem(
                icon: .status(color: serviceInfo.isRunning ? AppTheme.statusRunning : AppTheme.statusStopped),
                title: serviceInfo.name,
                subtitle: nil,
                badge: serviceInfo.isPinned ? Badge("Pinned", icon: "pin.fill", variant: .secondary) : nil,
                actions: actions,
                isSelected: isSelected,
                onTap: {
                    state.selectedService = state.manager.getRuntime(id: serviceInfo.id)
                }
            )
        }
    }
}

// MARK: - Detail View

struct ServiceManagerDetailView: View {
    @ObservedObject var state = ServiceManagerState.shared

    var body: some View {
        if state.sidebarTab == .scripts {
            ScriptsDetailView()
        } else if state.sidebarTab == .stacks, let stackID = state.selectedStackID {
            StackDetailView(stackID: stackID).id(stackID)
        } else if state.sidebarTab == .services, let service = state.selectedService {
            ServiceDetailView(service: service)
                .id(ObjectIdentifier(service))
        } else {
            VStack(spacing: 12) {
                Image(systemName: state.sidebarTab == .stacks ? "square.stack.3d.up" : "gearshape.2")
                    .font(.system(size: 44, weight: .light))
                    .foregroundColor(.secondary)
                Text(state.sidebarTab == .stacks ? "Pick a stack" : "Pick a service")
                    .font(.title3.weight(.semibold))
                Text(state.sidebarTab == .stacks ? "Stacks start and stop a group of services together."
                                                 : "Its status, details and live output show here.")
                    .font(.callout).foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
