//
//  VMManagerModule.swift
//  DevDash
//

import SwiftUI
import Combine

struct VMManagerModule: DevDashModule {
    let id = "vm-manager"
    let name = "Virtual Machines"
    let icon = "desktopcomputer"
    let description = "Lima VMs and Apple container machines"
    let accentColor = Color.blue
    /// Shown inside Containers & VMs; kept as a module so VMs are still backed up.
    var showsInModuleList: Bool { false }

    func makeSidebarView() -> AnyView {
        AnyView(EmptyView())
    }

    func makeDetailView() -> AnyView {
        AnyView(VMListDetailView())
    }

    // MARK: - Backup Support

    var backupFileName: String {
        "vms.json"
    }

    func exportForBackup() async throws -> Data {
        try await VMManagerState.shared.manager.exportBackupData()
    }
}

// MARK: - Shared State

@MainActor
class VMManagerState: ObservableObject {
    static let shared = VMManagerState()

    let alertQueue = AlertQueue()
    let toastQueue = ToastQueue()
    @Published var manager: VMManager
    @Published var selectedVM: VMInfo?
    @Published var vmToDelete: VMInfo?

    private var cancellables = Set<AnyCancellable>()

    private init() {
        self.manager = VMManager(alertQueue: alertQueue, toastQueue: toastQueue)

        // Forward manager changes to state so views update
        manager.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        .store(in: &cancellables)
    }
}

// MARK: - VM list page (shown in Containers & VMs)

/// All VMs with their state; a row opens the VM page.
struct VMListDetailView: View {
    @ObservedObject var state = VMManagerState.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top, spacing: 24) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Virtual Machines").font(.title2.weight(.semibold))
                        ChipRow(chips: [
                            ("\(state.manager.vms.filter(\.isRunning).count) running", .green),
                            ("\(state.manager.vms.count) total", .secondary),
                        ])
                        Text("Lima VMs and Apple container machines on this Mac.").font(.callout).foregroundColor(.secondary)
                    }
                    Spacer(minLength: 16)
                    ActionTile("Refresh", "arrow.clockwise", disabled: state.manager.isLoading) {
                        Task { await state.manager.refresh() }
                    }
                    .frame(width: 88)
                }
                if state.manager.vms.isEmpty {
                    Notice(state.manager.isLoading ? "Loading" : "No VMs found. Create one with limactl or container machine create.",
                           color: .secondary, icon: "info.circle")
                } else {
                    InfoBox {
                        ForEach(Array(state.manager.vms.enumerated()), id: \.element.id) { i, vm in
                            if i > 0 { Divider() }
                            HStack(spacing: 12) {
                                Image(systemName: vm.provider.icon)
                                    .foregroundColor(vm.isRunning ? AppTheme.statusRunning : AppTheme.statusStopped)
                                    .frame(width: 18)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(vm.name).font(.callout.weight(.medium))
                                    Text(vm.provider.displayName).font(.caption).foregroundColor(.secondary)
                                }
                                Spacer()
                                ChipRow(chips: [(state.manager.busy[vm.id] ?? vm.status, vm.isRunning ? .green : .secondary)])
                                Image(systemName: "chevron.right").font(.caption).foregroundColor(.secondary)
                            }
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .frame(minHeight: 48)
                            .contentShape(Rectangle())
                            .pointerStyle(.link)
                            .onTapGesture { DockerManagerState.shared.selectedSection = .vm(vm.id) }
                        }
                    }
                }
            }
            .padding(.horizontal, 24).padding(.vertical, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task { await state.manager.refresh() }
    }
}
