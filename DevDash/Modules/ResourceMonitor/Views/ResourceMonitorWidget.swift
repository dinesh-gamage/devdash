//
//  ResourceMonitorWidget.swift
//  DevDash
//
//  Created by Dinesh Gamage on 2026-02-23.
//

import SwiftUI

struct ResourceMonitorWidget: View {
    let isDashboard: Bool
    let grid: Bool
    let onModuleTap: (() -> Void)?
    @ObservedObject private var monitor = ResourceMonitorState.shared.monitor

    /// grid: cards side by side, for a full page. Otherwise a scrolling column (dashboard).
    init(isDashboard: Bool = false, grid: Bool = false, onModuleTap: (() -> Void)? = nil) {
        self.isDashboard = isDashboard
        self.grid = grid
        self.onModuleTap = onModuleTap
    }

    var body: some View {
        Group {
            if isDashboard, let onModuleTap = onModuleTap {
                // Dashboard widget with DashboardCard wrapper
                DashboardCard(
                    title: "System Resources",
                    moduleName: "Resource Monitor",
                    moduleIcon: "gauge.with.dots.needle.67percent",
                    accentColor: .orange,
                    onModuleTap: onModuleTap
                ) {
                    widgetContent
                }
            } else {
                // Standalone content without header/background
                widgetContent
            }
        }
        .onAppear {
            monitor.startMonitoring()
        }
        .onDisappear {
            monitor.stopMonitoring()
        }
    }

    @ViewBuilder
    private var widgetContent: some View {
        if let metrics = monitor.currentMetrics {
            if grid {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 12)], alignment: .leading, spacing: 12) {
                    cards(metrics)
                }
            } else {
                ScrollView {
                    VStack(spacing: 10) { cards(metrics) }
                        .padding(14)
                }
            }
        } else {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Loading metrics").font(.callout).foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
        }
    }

    @ViewBuilder
    private func cards(_ metrics: SystemMetrics) -> some View {
        MetricCard(
            icon: "cpu",
            title: "CPU",
            value: String(format: "%.0f%%", metrics.cpuUsagePercent),
            percent: metrics.cpuUsagePercent
        )
        MetricCard(
            icon: "memorychip",
            title: "Memory",
            value: String(format: "%.1f of %.1f GB", metrics.memoryUsedGB, metrics.memoryTotalGB),
            subtitle: String(format: "%.0f%% used", metrics.memoryUsagePercent),
            percent: metrics.memoryUsagePercent
        )
        MetricCard(
            icon: "arrow.2.squarepath",
            title: "Swap",
            value: String(format: "%.1f of %.1f GB", metrics.swapUsedGB, metrics.swapTotalGB),
            subtitle: String(format: "%.0f%% used", metrics.swapUsagePercent),
            percent: metrics.swapUsagePercent
        )
        MetricCard(
            icon: "network",
            title: "Network",
            value: String(format: "Down %.1f MB/s", metrics.networkDownloadMBps),
            subtitle: String(format: "Up %.1f MB/s", metrics.networkUploadMBps)
        )
        MetricCard(
            icon: "internaldrive",
            title: "Disk",
            value: String(format: "Read %.1f MB/s", metrics.diskReadMBps),
            subtitle: String(format: "Write %.1f MB/s", metrics.diskWriteMBps)
        )
    }
}

// MARK: - Metric Card

/// One reading: icon, title, value and a grey line on the left, a usage ring on the right when there is a percent.
struct MetricCard: View {
    let icon: String
    let title: String
    let value: String
    let subtitle: String?
    let percent: Double?

    init(icon: String, title: String, value: String, subtitle: String? = nil, percent: Double? = nil) {
        self.icon = icon
        self.title = title
        self.value = value
        self.subtitle = subtitle
        self.percent = percent
    }

    /// Green under 60%, orange under 80%, red above.
    static func color(for percent: Double) -> Color {
        switch SystemMetrics.usageColor(percent: percent) {
        case .normal: return .green
        case .warning: return .orange
        case .critical: return .red
        }
    }

    private var color: Color {
        guard let percent else { return .secondary }
        return Self.color(for: percent)
    }

    private var statusText: String {
        guard let percent else { return "" }
        switch SystemMetrics.usageColor(percent: percent) {
        case .normal: return "Normal"
        case .warning: return "High"
        case .critical: return "Critical"
        }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundColor(color)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundColor(.secondary)
                Text(value)
                    .font(.callout.weight(.semibold).monospacedDigit())
                    .lineLimit(1)
                Text(subtitle ?? " ")
                    .font(.caption.monospacedDigit())
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if let percent {
                VStack(spacing: 3) {
                    Ring(fraction: percent / 100, color: color, line: 4) {
                        Text(String(format: "%.0f%%", percent))
                            .font(.system(size: 10, weight: .semibold, design: .rounded).monospacedDigit())
                    }
                    .frame(width: 42, height: 42)
                    Text(statusText)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
    }
}
