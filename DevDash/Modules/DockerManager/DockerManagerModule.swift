//
//  DockerManagerModule.swift
//  DevDash
//
//  Created by Dinesh Gamage on 2026-02-25.
//

import SwiftUI
import Combine

struct DockerManagerModule: DevDashModule {
    let id = "docker-manager"
    let name = "Containers & VMs"
    let icon = "shippingbox.fill"
    let description = "Colima, Apple containers and Lima VMs"
    let accentColor = Color.blue

    func makeSidebarView() -> AnyView {
        AnyView(DockerManagerSidebarView())
    }

    func makeDetailView() -> AnyView {
        AnyView(DockerManagerDetailView())
    }

    // MARK: - Backup Support

    var backupFileName: String {
        "containers.json"
    }

    func exportForBackup() async throws -> Data {
        try await DockerManagerState.shared.manager.exportBackupData()
    }
}

// MARK: - Docker Section (engine host, then its containers and images)

enum DockerSection: Identifiable, Hashable {
    case host(ContainerEngine)
    case containers(ContainerEngine)
    case images(ContainerEngine)
    /// "Virtual Machines" heading row, then one row per VM (by VMInfo.id).
    case vms
    case vm(String)

    var id: String {
        switch self {
        case .host(let e): return "host-\(e.rawValue)"
        case .containers(let e): return "containers-\(e.rawValue)"
        case .images(let e): return "images-\(e.rawValue)"
        case .vms: return "vms"
        case .vm(let id): return "vm-\(id)"
        }
    }

    /// The container engine of the section; nil for VMs.
    var engine: ContainerEngine? {
        switch self {
        case .host(let e), .containers(let e), .images(let e): return e
        case .vms, .vm: return nil
        }
    }

    static let all: [DockerSection] = ContainerEngine.allCases.flatMap { [.host($0), .containers($0), .images($0)] }
}

// MARK: - Shared State

@MainActor
class DockerManagerState: ObservableObject {
    static let shared = DockerManagerState()

    let alertQueue = AlertQueue()
    let toastQueue = ToastQueue()
    @Published var manager: DockerManager
    @Published var engineInfo: [ContainerEngine: EngineInfo] = [:]
    @Published var selectedSection: DockerSection? = .containers(.docker)
    @Published var showingAddContainer = false
    @Published var showingEditContainer = false
    @Published var containerToEdit: ContainerRuntime?
    @Published var containerToDelete: ContainerRuntime?
    @Published var showingDeleteContainerConfirmation = false
    @Published var showingRemoveContainerConfirmation = false
    @Published var imageToDelete: ImageInfo?
    @Published var showingDeleteImageConfirmation = false

    // Private - access via engineRuntime(_:) for detail views
    private var engineRuntimes: [ContainerEngine: EngineRuntime] = [:]
    private var cancellables = Set<AnyCancellable>()

    /// Engine of the selected section. New containers default to it.
    var selectedEngine: ContainerEngine { selectedSection?.engine ?? .apple }

    private init() {
        self.manager = DockerManager(alertQueue: alertQueue, toastQueue: toastQueue)

        // Forward manager changes to state
        manager.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        .store(in: &cancellables)

        for engine in ContainerEngine.allCases {
            let runtime = EngineRuntime(engine: engine)
            engineRuntimes[engine] = runtime
            engineInfo[engine] = EngineInfo(isRunning: false, processingAction: nil)
            // Refresh lightweight engineInfo when the host changes
            Publishers.CombineLatest3(runtime.$isRunning, runtime.$processingAction, runtime.$colima)
                .sink { [weak self] running, action, colima in
                    self?.engineInfo[engine] = EngineInfo(isRunning: running, processingAction: action,
                                                          isSetUp: engine != .docker || colima != nil)
                }
                .store(in: &cancellables)
        }
    }

    /// Full EngineRuntime for detail views (on-demand)
    func engineRuntime(_ engine: ContainerEngine) -> EngineRuntime {
        engineRuntimes[engine]!
    }

    func isRunning(_ engine: ContainerEngine) -> Bool {
        engineInfo[engine]?.isRunning == true
    }
}

// MARK: - Sidebar View

struct DockerManagerSidebarView: View {
    @ObservedObject var state = DockerManagerState.shared
    @ObservedObject var vmState = VMManagerState.shared

    private var items: [DockerSection] {
        // Apple containers are hidden from the sidebar; the engine itself stays available.
        DockerSection.all.filter { $0.engine != .apple } + [.vms] + vmState.manager.vms.map { .vm($0.id) }
    }

    var body: some View {
        ModuleSidebarList(
            toolbarButtons: [
                ToolbarButtonConfig(icon: "plus.circle", help: "Add Container") {
                    state.showingAddContainer = true
                },
                ToolbarButtonConfig(icon: "square.and.arrow.down", help: "Import Containers") {
                    state.manager.importContainers()
                },
                ToolbarButtonConfig(icon: "square.and.arrow.up", help: "Export Containers") {
                    state.manager.exportContainers()
                }
            ],
            items: items,
            emptyState: EmptyStateConfig(
                icon: "shippingbox",
                title: "Containers & VMs",
                subtitle: "Manage engines, containers, and images"
            ),
            selectedItem: Binding(
                get: { state.selectedSection },
                set: { state.selectedSection = $0 }
            )
        ) { section, isSelected in
            row(section, isSelected: isSelected)
        }
        .task { await vmState.manager.refresh() }
        .alertQueue(vmState.alertQueue)
        .confirmAlert("Delete \(vmState.vmToDelete?.name ?? "VM")?", isPresented: Binding(
            get: { vmState.vmToDelete != nil },
            set: { if !$0 { vmState.vmToDelete = nil } }
        ), message: "Deletes the VM and its disk. This cannot be undone.", word: "delete", action: "Delete") {
            if let vm = vmState.vmToDelete {
                if state.selectedSection == .vm(vm.id) { state.selectedSection = .vms }
                Task { await vmState.manager.delete(vm) }
            }
            vmState.vmToDelete = nil
        }
        // Fill the counts as soon as an engine is up, not only when its page is opened.
        .task(id: runningEngines) {
            await state.manager.refreshContainersList()
            for e in runningEngines {
                await state.manager.scan(e)
                await state.manager.refreshImages(e)
            }
        }
        .sheet(isPresented: $state.showingAddContainer) {
            AddContainerView(manager: state.manager, engine: state.selectedEngine)
        }
        .sheet(isPresented: $state.showingEditContainer) {
            if let container = state.containerToEdit {
                EditContainerView(manager: state.manager, container: container)
            }
        }
        .alertQueue(state.alertQueue)
        .confirmAlert("Remove \(state.containerToDelete?.config.name ?? "container") from DevDash?",
                      isPresented: $state.showingRemoveContainerConfirmation,
                      message: "DevDash stops tracking it. The container stays in \(state.containerToDelete?.config.resolvedEngine.hostName ?? "its engine") and shows up again under Found outside DevDash.",
                      action: "Remove") {
            if let container = state.containerToDelete {
                state.manager.removeContainer(id: container.id)
            }
            state.containerToDelete = nil
        }
        .confirmAlert("Delete \(state.containerToDelete?.config.name ?? "container")?",
                      isPresented: $state.showingDeleteContainerConfirmation,
                      message: "Deletes the container in \(state.containerToDelete?.config.resolvedEngine.hostName ?? "its engine") and removes it from DevDash. Its data outside mounted volumes is lost. That cannot be undone.",
                      word: "delete", action: "Delete") {
            if let container = state.containerToDelete {
                Task {
                    await state.manager.deleteContainer(id: container.id)
                    state.containerToDelete = nil
                }
            }
        }
        .confirmAlert("Delete \(state.imageToDelete?.id ?? "image")?",
                      isPresented: $state.showingDeleteImageConfirmation,
                      message: "Deletes the image from \(state.imageToDelete?.engine.hostName ?? "the engine"). It must be pulled again to use it. That cannot be undone.",
                      word: "delete", action: "Delete") {
            if let image = state.imageToDelete {
                Task {
                    await state.manager.deleteImage(image)
                    state.imageToDelete = nil
                }
            }
        }
        .onAppear {
            AppTheme.AccentColor.shared.set(.blue)
        }
    }

    private var runningEngines: [ContainerEngine] { ContainerEngine.allCases.filter { state.isRunning($0) } }

    private func plural(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }

    private func row(_ section: DockerSection, isSelected: Bool) -> ModuleSidebarListItem {
        let select = { state.selectedSection = section }
        if case .vms = section {
            let all = vmState.manager.vms
            return ModuleSidebarListItem(
                icon: .image(systemName: "desktopcomputer", color: all.contains(where: \.isRunning) ? AppTheme.statusRunning : AppTheme.statusStopped),
                title: "Virtual Machines",
                subtitle: vmState.manager.isLoading && all.isEmpty ? "Loading"
                    : all.isEmpty ? "None found" : "\(all.filter(\.isRunning).count) of \(plural(all.count, "VM")) running",
                isSelected: isSelected,
                onTap: select
            )
        }
        if case .vm(let id) = section {
            let vm = vmState.manager.vms.first { $0.id == id }
            let action = vm.flatMap { vmState.manager.busy[$0.id] }
            return ModuleSidebarListItem(
                icon: .image(systemName: vm?.provider.icon ?? "desktopcomputer",
                             color: vm?.isRunning == true ? AppTheme.statusRunning : AppTheme.statusStopped),
                title: vm?.name ?? id,
                subtitle: vm.map { "\($0.provider.displayName) • \(action ?? $0.status)" } ?? "",
                isSelected: isSelected,
                indent: 20,
                onTap: select
            )
        }
        let engine = section.engine ?? .docker
        switch section {
        case .host:
            let running = state.isRunning(engine)
            let setUp = state.engineInfo[engine]?.isSetUp ?? true
            return ModuleSidebarListItem(
                icon: .image(systemName: engine == .docker ? "server.rack" : "apple.logo",
                             color: running ? AppTheme.statusRunning : AppTheme.statusStopped),
                title: engine.hostName,
                subtitle: running ? "Running" : setUp ? "Stopped" : "Not set up",
                isSelected: isSelected,
                onTap: select
            )
        case .containers:
            let found = state.manager.discovered[engine]?.count ?? 0
            return ModuleSidebarListItem(
                icon: .image(systemName: "shippingbox", color: .accentColor),
                title: "Containers",
                subtitle: {
                    let list = state.manager.containers(for: engine)
                    let up = list.filter { $0.status == .running }.count
                    return list.isEmpty ? "None added" : "\(up) of \(plural(list.count, "container")) running"
                }(),
                badge: found > 0 ? Badge("\(found) new", variant: .warning) : nil,
                isSelected: isSelected,
                indent: 20,
                onTap: select
            )
        case .images:
            return ModuleSidebarListItem(
                icon: .image(systemName: "cube.fill", color: .accentColor),
                title: "Images",
                subtitle: state.manager.images[engine].map { plural($0.count, "image") } ?? (state.isRunning(engine) ? "Loading" : "Engine stopped"),
                isSelected: isSelected,
                indent: 20,
                onTap: select
            )
        case .vms, .vm:
            fatalError("handled above")
        }
    }
}

// MARK: - Detail View

struct DockerManagerDetailView: View {
    @ObservedObject var state = DockerManagerState.shared
    @ObservedObject var vmState = VMManagerState.shared

    var body: some View {
        if let section = state.selectedSection {
            Group {
                switch section {
                case .host(let engine):
                    EngineDetailView(host: state.engineRuntime(engine))
                case .containers(let engine):
                    ContainersListDetailView(engine: engine)
                case .images(let engine):
                    ImagesListDetailView(engine: engine)
                case .vms:
                    VMListDetailView()
                case .vm(let id):
                    if let vm = vmState.manager.vms.first(where: { $0.id == id }) {
                        VMDetailView(vm: vm, output: vmState.manager.output(for: vm))
                    } else {
                        VMListDetailView()
                    }
                }
            }
            .id(section)  // Reset view state when switching engine
        } else {
            VStack(spacing: 16) {
                Image(systemName: "shippingbox")
                    .font(.system(size: 64))
                    .foregroundColor(.secondary)

                Text("Select a Section")
                    .font(.title2)
                    .foregroundColor(.secondary)

                Text("Choose an engine, its containers, or its images from the sidebar")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - Engine Not Running

/// Shown above containers or images when the engine host is stopped.
struct EngineStoppedView: View {
    @ObservedObject var host: EngineRuntime

    var body: some View {
        InfoBox {
            HStack(spacing: 12) {
                Image(systemName: "server.rack").foregroundColor(.orange).frame(width: 14)
                if host.processingAction == .starting {
                    Text("Starting \(host.name). This can take a minute.").font(.callout)
                    Spacer(minLength: 12)
                    ProgressView().controlSize(.small)
                } else if host.engine == .docker && host.colima == nil {
                    Text("Colima is not set up yet.").font(.callout)
                    Spacer(minLength: 12)
                    Button { DockerManagerState.shared.selectedSection = .host(.docker) } label: {
                        Label("Set Up Colima", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Text("\(host.name) is not running. Start it to see live status.").font(.callout)
                    Spacer(minLength: 12)
                    Button { host.start() } label: { Label("Start \(host.name)", systemImage: "play.fill") }
                        .buttonStyle(.borderedProminent)
                        .disabled(host.processingAction != nil)
                }
            }
            .controlSize(.regular)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .frame(minHeight: 48)
        }
    }
}
