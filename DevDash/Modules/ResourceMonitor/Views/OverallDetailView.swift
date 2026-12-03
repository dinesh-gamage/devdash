//
//  OverallDetailView.swift
//  DevDash
//
//  Created by Dinesh Gamage on 2026-02-23.
//

import SwiftUI

struct OverallDetailView: View {
    @ObservedObject private var monitor = ResourceMonitorState.shared.monitor

    var body: some View {
        ProcessesPage(source: .overall) {
            MonitorSummary(icon: Image(systemName: "gauge.with.dots.needle.67percent"), title: "System Overview",
                           chips: chips, line: "Whole Mac. Readings every 2 seconds, top 10 processes every 3.")
        } cards: {
            ResourceMonitorWidget(grid: true)
        }
    }

    private var chips: [(String, Color)] {
        guard let m = monitor.currentMetrics else { return [("Loading", .secondary)] }
        return [
            (String(format: "CPU %.0f%%", m.cpuUsagePercent), MetricCard.color(for: m.cpuUsagePercent)),
            (String(format: "Memory %.0f%%", m.memoryUsagePercent), MetricCard.color(for: m.memoryUsagePercent)),
            m.swapUsedGB >= 0.05 ? (String(format: "Swap %.1f GB", m.swapUsedGB), .secondary) : nil,
        ].compactMap { $0 }
    }
}
