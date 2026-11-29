//
//  StatsPanelView.swift
//  DevDash
//
//  Cards in the menu bar stats panel. Each card's arrow opens the Resource Monitor in DevDash.
//

import SwiftUI
import Charts
import Combine

struct StatsPanelView: View {
    let onClose: () -> Void
    @ObservedObject private var monitor = ResourceMonitorState.shared.monitor
    @ObservedObject private var docker = DockerManagerState.shared
    @State private var topCPU: [SystemProcess] = []
    @State private var topMemory: [SystemProcess] = []
    private let tick = Timer.publish(every: 3, on: .main, in: .common).autoconnect()

    var body: some View {
        let m = monitor.history.last
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("System").font(.headline)
                    Spacer()
                    Button(action: onClose) { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.plain)
                }
                if let m {
                    card("CPU", value: percent(m.cpuUsagePercent)) {
                        spark(\.cpuUsagePercent, max: 100, color: .blue)
                    }
                    card("Memory", value: "\(gb(m.memoryUsedGB)) of \(gb(m.memoryTotalGB))", valueColor: pressureColor(m.memoryPressure)) {
                        spark(\.memoryUsagePercent, max: 100, color: pressureColor(m.memoryPressure))
                        row("Pressure", m.memoryPressure >= 4 ? "Critical" : m.memoryPressure >= 2 ? "Warning" : "Normal")
                        row("Wired", gb(m.memoryWiredGB))
                        row("Compressed", gb(m.memoryCompressedGB))
                        row("Swap used", gb(m.swapUsedGB))
                    }
                    card("Network", value: "↓ \(rate(m.networkDownloadMBps))  ↑ \(rate(m.networkUploadMBps))") {
                        spark(\.networkDownloadMBps, max: nil, color: .green)
                    }
                    card("Disk", value: "\(String(format: "%.0f", m.diskFreeGB)) GB free") {
                        row("Read", rate(m.diskReadMBps))
                        row("Write", rate(m.diskWriteMBps))
                    }
                }
                card("Top CPU", value: "") { ForEach(topCPU) { row($0.name, percent($0.cpuPercent)) } }
                card("Top Memory", value: "") { ForEach(topMemory) { row($0.name, mb($0.memoryMB)) } }
                card("Containers", value: "") {
                    ForEach(ContainerEngine.allCases) { e in
                        let running = docker.manager.containersList.filter { $0.engine == e && $0.status == .running }.count
                        row(e.hostName, docker.engineInfo[e]?.isRunning == true ? "On · \(running) running" : "Off")
                    }
                }
            }
            .padding(14)
        }
        .onAppear(perform: refreshProcesses)
        .onReceive(tick) { _ in refreshProcesses() }
    }

    /// Process lists are the costly part, so they only refresh while the panel is open.
    private func refreshProcesses() {
        topCPU = monitor.getTopProcesses(sortBy: .cpu, limit: 5)
        topMemory = monitor.getTopProcesses(sortBy: .memory, limit: 5)
    }

    private func card<C: View>(_ title: String, value: String, valueColor: Color = .primary, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.subheadline.weight(.semibold))
                Spacer()
                Text(value).font(.subheadline.monospacedDigit()).foregroundStyle(valueColor)
            }
            content()
        }
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).lineLimit(1).truncationMode(.middle)
            Spacer()
            Text(value).monospacedDigit()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func spark(_ key: KeyPath<SystemMetrics, Double>, max: Double?, color: Color) -> some View {
        Chart(Array(monitor.history.enumerated()), id: \.offset) { i, s in
            AreaMark(x: .value("t", i), y: .value("v", s[keyPath: key]))
                .foregroundStyle(color.opacity(0.25).gradient)
            LineMark(x: .value("t", i), y: .value("v", s[keyPath: key]))
                .foregroundStyle(color)
        }
        .chartXScale(domain: 0...(SystemMetricsMonitor.historyLength - 1))
        .chartYScale(domain: 0...(max ?? Swift.max(1, monitor.history.map { $0[keyPath: key] }.max() ?? 1)))
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .frame(height: 40)
    }

    private func pressureColor(_ level: Int) -> Color { level >= 4 ? .red : level >= 2 ? .yellow : .green }
    private func percent(_ v: Double) -> String { String(format: "%.0f%%", v) }
    private func gb(_ v: Double) -> String { String(format: "%.1f GB", v) }
    private func mb(_ v: Double) -> String { v >= 1024 ? String(format: "%.1f GB", v / 1024) : String(format: "%.0f MB", v) }
    private func rate(_ v: Double) -> String { v >= 1 ? String(format: "%.1f MB/s", v) : String(format: "%.0f KB/s", v * 1000) }
}
