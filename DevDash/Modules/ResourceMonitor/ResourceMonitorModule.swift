//
//  ResourceMonitorModule.swift
//  DevDash
//
//  Created by Dinesh Gamage on 2026-02-23.
//

import SwiftUI
import Combine

// MARK: - Resource Monitor State

@MainActor
class ResourceMonitorState: ObservableObject {
    static let shared = ResourceMonitorState()

    @Published var monitor: SystemMetricsMonitor

    private var cancellables = Set<AnyCancellable>()

    private init() {
        self.monitor = SystemMetricsMonitor()

        // Forward monitor changes to state (event-driven architecture)
        monitor.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        .store(in: &cancellables)
    }
}

// MARK: - Resource Monitor Module

struct ResourceMonitorModule: DevDashModule {
    let id = "resource-monitor"
    let name = "Resource Monitor"
    let icon = "gauge.with.dots.needle.67percent"
    let description = "CPU, memory, network and disk, and what to quit to free memory"
    let accentColor = Color.orange

    func makeSidebarView() -> AnyView {
        AnyView(ResourceMonitorSidebarView())
    }

    func makeDetailView() -> AnyView {
        AnyView(ResourceMonitorDetailView())
    }

    // MARK: - Backup Support

    var backupFileName: String {
        "resource-monitor.json"
    }

    func exportForBackup() async throws -> Data {
        // Resource monitor has no persistent data to back up
        return Data()
    }
}

// MARK: - Sidebar and detail

struct ResourceMonitorSidebarView: View {
    var body: some View { MonitorSidebar() }
}

struct ResourceMonitorDetailView: View {
    var body: some View {
        MonitorDetail()
            .onAppear { ResourceMonitorState.shared.monitor.startMonitoring() }
            .onDisappear { ResourceMonitorState.shared.monitor.stopMonitoring() }
    }
}
