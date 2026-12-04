//
//  ReadingsCards.swift
//  DevDash
//
//  The readings cards (CPU, memory, swap, network, battery, disks, containers). One view, used by the menu
//  bar panel (one column) and the Resource Monitor's Overview (two columns). Both read the same shared
//  monitor, so showing them in both places costs nothing extra.
//

import SwiftUI
import Charts
import Combine

struct ReadingsCards: View {
    var columns = 1
    /// "Top processes by CPU / memory" was clicked.
    let onDrill: (ProcessSortOption) -> Void
    /// A disk was clicked: show what uses its space.
    let onVolume: (VolumeInfo) -> Void

    @ObservedObject private var monitor = ResourceMonitorState.shared.monitor
    @ObservedObject private var docker = DockerManagerState.shared
    @State private var battery: BatteryInfo?
    @State private var volumes: [VolumeInfo] = []
    private let tick = Timer.publish(every: 3, on: .main, in: .common).autoconnect()

    var body: some View {
        let m = monitor.history.last
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: columns),
                         alignment: .leading, spacing: 10) {
                if let m {
                    card("CPU", icon: "cpu", value: percent(m.cpuUsagePercent), valueColor: loadColor(m.cpuUsagePercent)) {
                        spark(\.cpuUsagePercent, max: 100, color: .blue)
                        thermal
                        drillLink("Top processes by CPU", .cpu)
                    }
                    card("Memory", icon: "memorychip", value: "\(gb(m.memoryUsedGB)) of \(gb(m.memoryTotalGB))") {
                        spark(\.memoryUsagePercent, max: 100, color: m.memoryPressure >= 2 ? pressureColor(m.memoryPressure) : .blue)
                        line("Pressure", m.memoryPressure >= 4 ? "Critical" : m.memoryPressure >= 2 ? "Warning" : "Normal",
                             dot: pressureColor(m.memoryPressure))
                        line("Wired", gb(m.memoryWiredGB))
                        line("Compressed", gb(m.memoryCompressedGB))
                        drillLink("Top processes by memory", .memory)
                    }
                    if m.swapUsedGB >= 0.05 { swapCard(m) }
                    card("Network", icon: "network", value: "↓ \(rate(m.networkDownloadMBps))  ↑ \(rate(m.networkUploadMBps))") {
                        spark(\.networkDownloadMBps, max: nil, color: .blue)
                    }
                    if let battery { batteryCard(battery) }
                    disksCard(m)
                }
                card("Containers", icon: "shippingbox", value: "") {
                    ForEach(ContainerEngine.allCases) { e in
                        let on = docker.engineInfo[e]?.isRunning == true
                        let running = docker.manager.containersList.filter { $0.engine == e && $0.status == .running }.count
                        line(e.hostName, on ? "On · \(running) running" : "Off", dot: on ? .green : Color.secondary.opacity(0.4))
                    }
                }
        }
        .onAppear(perform: refresh)
        .onReceive(tick) { _ in refresh() }
    }

    private func refresh() {
        battery = BatteryInfo.read()
        volumes = VolumeInfo.all()
    }

    /// A "›" row at the bottom of a card that opens its drill-down.
    private func drillLink(_ title: String, _ sort: ProcessSortOption) -> some View {
        Button { onDrill(sort) } label: {
            HStack(spacing: 6) {
                Text(title).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            .font(.subheadline)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
    }

    private func card<C: View>(_ title: String, icon: String, value: String, valueColor: Color = .primary,
                               @ViewBuilder _ content: () -> C) -> some View {
        PanelCard(title, icon: icon, value: value, valueColor: valueColor, content: content)
    }

    /// Label left in grey, value right. An optional dot carries the colour so the text stays plain.
    private func line(_ label: String, _ value: String, dot: Color? = nil) -> some View {
        HStack(spacing: 6) {
            Text(label).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            if let dot { Circle().fill(dot).frame(width: 7, height: 7) }
            Text(value).monospacedDigit().lineLimit(1)
        }
        .font(.subheadline)
    }

    private func spark(_ key: KeyPath<SystemMetrics, Double>, max: Double?, color: Color) -> some View {
        Chart(Array(monitor.history.enumerated()), id: \.offset) { i, s in
            AreaMark(x: .value("t", i), y: .value("v", s[keyPath: key]))
                .foregroundStyle(color.opacity(0.2).gradient)
            LineMark(x: .value("t", i), y: .value("v", s[keyPath: key]))
                .foregroundStyle(color)
                .lineStyle(StrokeStyle(lineWidth: 1.5))
        }
        .chartXScale(domain: 0...(SystemMetricsMonitor.historyLength - 1))
        .chartYScale(domain: 0...(max ?? Swift.max(1, monitor.history.map { $0[keyPath: key] }.max() ?? 1)))
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .frame(height: 36)
    }

    // MARK: Swap, battery, disks

    private func swapCard(_ m: SystemMetrics) -> some View {
        let color: Color = m.swapUsedGB > 2 ? .red : .blue
        return card("Swap", icon: "arrow.left.arrow.right", value: "\(gb(m.swapUsedGB)) of \(gb(m.swapTotalGB))",
                    valueColor: m.swapUsedGB > 2 ? .red : .primary) {
            HStack(spacing: 12) {
                Ring(fraction: m.swapUsedGB / Swift.max(1, m.swapTotalGB), color: color, line: 5) {
                    Text(percent(m.swapUsagePercent)).font(.caption2.weight(.semibold).monospacedDigit())
                }
                .frame(width: 44, height: 44)
                spark(\.swapUsedGB, max: nil, color: color)
            }
        }
    }

    private func batteryCard(_ b: BatteryInfo) -> some View {
        let color: Color = b.percent <= 10 ? .red : b.percent <= 20 ? .orange : .green
        let time = b.minutesLeft.map { String(format: "%d:%02d", $0 / 60, $0 % 60) } ?? "—"
        return card("Battery", icon: b.charging ? "battery.100percent.bolt" : "battery.75percent",
                    value: "\(b.percent)%", valueColor: b.percent <= 20 ? color : .primary) {
            HStack(spacing: 12) {
                Ring(fraction: Double(b.percent) / 100, color: color, line: 5) {
                    Image(systemName: b.charging ? "bolt.fill" : b.onAC ? "powerplug.fill" : "battery.50percent")
                        .font(.caption)
                        .foregroundStyle(b.charging ? .green : .secondary)
                }
                .frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 4) {
                    line(b.charging ? "To full" : b.onAC ? "On power" : "Time left", b.onAC && !b.charging ? "Not charging" : time)
                    line(b.watts ?? 0 < 0 ? "Draw" : "Power in", b.watts.map { String(format: "%.1f W", abs($0)) } ?? "—")
                    line("Health", [b.healthPercent.map { "\($0)%" }, b.cycles.map { "\(String($0)) cycles" }]
                        .compactMap { $0 }.joined(separator: " · ").ifEmpty("—"),
                         dot: b.healthPercent.map { $0 >= 80 ? .green : $0 >= 60 ? .orange : .red })
                }
            }
        }
        .tip(b.temperatureC.map { String(format: "Temperature %.1f °C", $0) } ?? "")
    }

    /// The heat level macOS reports. It slows the Mac down from "Serious" up.
    private var thermal: some View {
        let (text, color): (String, Color) = switch ProcessInfo.processInfo.thermalState {
        case .nominal: ("Normal", .green)
        case .fair: ("Fair", .orange)
        case .serious: ("Serious", .orange)
        default: ("Critical", .red)
        }
        return line("Thermal", text, dot: color)
    }

    private func disksCard(_ m: SystemMetrics) -> some View {
        card("Disks", icon: "internaldrive", value: "R \(rate(m.diskReadMBps))  W \(rate(m.diskWriteMBps))") {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(volumes) { v in
                    Button { onVolume(v) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Image(systemName: v.isInternal ? "internaldrive" : "externaldrive").foregroundStyle(.secondary)
                                Text(v.name).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 8)
                                Text("\(bytesText(v.freeBytes)) free").monospacedDigit().foregroundStyle(.secondary)
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                            }
                            .font(.subheadline)
                            PanelBar(fraction: v.fraction, color: v.fraction > 0.9 ? .red : v.fraction > 0.8 ? .orange : .blue, height: 5)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .pointerStyle(.link)
                    .tip("\(bytesText(v.usedBytes)) used of \(bytesText(v.totalBytes)). Click for a breakdown.")
                }
            }
        }
    }

    private func loadColor(_ v: Double) -> Color { v >= 85 ? .red : v >= 60 ? .orange : .primary }
    private func pressureColor(_ level: Int) -> Color { level >= 4 ? .red : level >= 2 ? .orange : .green }
    private func percent(_ v: Double) -> String { String(format: "%.0f%%", v) }
    private func gb(_ v: Double) -> String { String(format: "%.1f GB", v) }
    private func mb(_ v: Double) -> String { v >= 1024 ? String(format: "%.1f GB", v / 1024) : String(format: "%.0f MB", v) }
    private func rate(_ v: Double) -> String { v >= 1 ? String(format: "%.1f MB/s", v) : String(format: "%.0f KB/s", v * 1000) }
}
