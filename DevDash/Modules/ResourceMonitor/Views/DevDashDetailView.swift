//
//  DevDashDetailView.swift
//  DevDash
//
//  Created by Dinesh Gamage on 2026-02-25.
//

import SwiftUI

struct DevDashDetailView: View {
    private var monitor: SystemMetricsMonitor { ResourceMonitorState.shared.monitor }
    @State private var aggregatedMetrics: (totalCPU: Double, totalMemoryMB: Double, processCount: Int)?
    @State private var refreshTimer: Timer?

    var body: some View {
        ProcessesPage(source: .devdash, onRefresh: fetchMetrics) {
            MonitorSummary(icon: Image("DevDashLogo"), title: "DevDash Resources", chips: chips,
                           line: "DevDash and the processes it started. Updates every 3 seconds.")
        } cards: {
            EmptyView()
        }
        .onAppear {
            startAutoRefresh()
        }
        .onDisappear {
            stopAutoRefresh()
        }
    }

    private var chips: [(String, Color)] {
        guard let m = aggregatedMetrics else { return [("Loading", .secondary)] }
        return [
            ("\(m.processCount) process\(m.processCount == 1 ? "" : "es")", .secondary),
            (String(format: "CPU %.1f%%", m.totalCPU), .secondary),
            (m.totalMemoryMB >= 1024 ? String(format: "Memory %.2f GB", m.totalMemoryMB / 1024)
                                     : String(format: "Memory %.0f MB", m.totalMemoryMB), .secondary),
        ]
    }

    // MARK: - Auto-Refresh Lifecycle

    private func startAutoRefresh() {
        fetchMetrics()

        refreshTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { _ in
            Task { @MainActor in
                fetchMetrics()
            }
        }
    }

    private func stopAutoRefresh() {
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    private func fetchMetrics() {
        Task.detached {
            let metrics = await MainActor.run {
                monitor.getDevDashAggregatedMetrics()
            }

            await MainActor.run {
                aggregatedMetrics = metrics
            }
        }
    }
}
