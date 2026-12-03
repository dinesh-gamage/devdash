//
//  StatsPanelView.swift
//  DevDash
//
//  Cards in the menu bar stats panel. The view is rebuilt on every open and dropped on close (StatsPanel).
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
    @State private var battery: BatteryInfo?
    @State private var volumes: [VolumeInfo] = []
    @State private var breakdown: VolumeInfo?
    @AppStorage("menuBar.panelTab") private var tab: Tab = .readings
    private let tick = Timer.publish(every: 3, on: .main, in: .common).autoconnect()

    enum Tab: String, CaseIterable { case readings = "Readings", controls = "Controls" }

    var body: some View {
        if let v = breakdown {
            DiskBreakdownView(volume: v) { breakdown = nil }
        } else {
            VStack(spacing: 0) {
                HStack {
                    Picker(selection: $tab) {
                        ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    } label: { EmptyView() }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    Spacer()
                    Button(action: onClose) { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.plain)
                        .pointerStyle(.link)
                        .tip("Close")
                }
                .padding([.horizontal, .top], 14)
                .padding(.bottom, 4)
                switch tab {
                case .readings: cards
                case .controls: ServiceControlsView()
                }
            }
        }
    }

    private var cards: some View {
        let m = monitor.history.last
        return ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if let m {
                    card("CPU", value: percent(m.cpuUsagePercent)) {
                        spark(\.cpuUsagePercent, max: 100, color: .blue)
                        thermal
                    }
                    card("Memory", value: "\(gb(m.memoryUsedGB)) of \(gb(m.memoryTotalGB))", valueColor: pressureColor(m.memoryPressure)) {
                        spark(\.memoryUsagePercent, max: 100, color: pressureColor(m.memoryPressure))
                        row("Pressure", m.memoryPressure >= 4 ? "Critical" : m.memoryPressure >= 2 ? "Warning" : "Normal")
                        row("Wired", gb(m.memoryWiredGB))
                        row("Compressed", gb(m.memoryCompressedGB))
                    }
                    if m.swapUsedGB >= 0.05 { swapCard(m) }
                    card("Network", value: "↓ \(rate(m.networkDownloadMBps))  ↑ \(rate(m.networkUploadMBps))") {
                        spark(\.networkDownloadMBps, max: nil, color: .green)
                    }
                    if let battery { batteryCard(battery) }
                    disksCard(m)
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
        .onAppear(perform: refresh)
        .onReceive(tick) { _ in refresh() }
    }

    /// Process lists are the costly part, so they only refresh while the panel is open.
    private func refresh() {
        guard tab == .readings else { return }
        battery = BatteryInfo.read()
        volumes = VolumeInfo.all()
        topCPU = monitor.getTopProcesses(sortBy: .cpu, limit: 5)
        topMemory = monitor.getTopProcesses(sortBy: .memory, limit: 5)
    }

    private func card<C: View>(_ title: String, value: String, valueColor: Color = .primary, @ViewBuilder _ content: () -> C) -> some View {
        PanelCard(title, value: value, valueColor: valueColor, content: content)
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

    // MARK: Swap, battery, disks

    private func swapCard(_ m: SystemMetrics) -> some View {
        let color: Color = m.swapUsedGB > 2 ? .red : .blue
        return card("Swap", value: "\(gb(m.swapUsedGB)) of \(gb(m.swapTotalGB))", valueColor: m.swapUsedGB > 2 ? .red : .primary) {
            HStack(spacing: 12) {
                Ring(fraction: m.swapUsedGB / Swift.max(1, m.swapTotalGB), color: color, line: 5) {
                    Text(percent(m.swapUsagePercent)).font(.caption2.monospacedDigit())
                }
                .frame(width: 44, height: 44)
                spark(\.swapUsedGB, max: nil, color: color)
            }
        }
    }

    private func batteryCard(_ b: BatteryInfo) -> some View {
        let color: Color = b.charging ? .green : b.percent <= 10 ? .red : b.percent <= 20 ? .orange : .green
        let health = b.healthPercent ?? 0
        return card("Battery", value: b.charging ? "Charging" : b.onAC ? "On power" : "On battery") {
            HStack(spacing: 14) {
                Ring(fraction: Double(b.percent) / 100, color: color, line: 7) {
                    VStack(spacing: 0) {
                        if b.charging { Image(systemName: "bolt.fill").font(.caption2).foregroundStyle(.green) }
                        Text(verbatim: "\(b.percent)%").font(.callout.weight(.semibold).monospacedDigit())
                    }
                }
                .frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 5) {
                    stat("clock", b.minutesLeft.map { String(format: "%d:%02d", $0 / 60, $0 % 60) } ?? "—", b.charging ? "to full" : "left")
                    stat("arrow.triangle.2.circlepath", b.cycles.map(String.init) ?? "—", "cycles")
                    stat("bolt", b.watts.map { String(format: "%.1f W", abs($0)) } ?? "—", b.watts ?? 0 < 0 ? "draw" : "in")
                }
                Spacer(minLength: 0)
                if b.healthPercent != nil {
                    Ring(fraction: Double(health) / 100, color: health >= 80 ? .green : health >= 60 ? .orange : .red, line: 4) {
                        VStack(spacing: 0) {
                            Text(verbatim: "\(health)%").font(.caption.monospacedDigit())
                            Text("health").font(.system(size: 8)).foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 50, height: 50)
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
        return HStack(spacing: 4) {
            Image(systemName: "thermometer.medium").foregroundStyle(color)
            Text("Thermal").foregroundStyle(.secondary)
            Spacer()
            Text(text).foregroundStyle(color)
        }
        .font(.caption)
    }

    private func stat(_ icon: String, _ value: String, _ unit: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).frame(width: 14).foregroundStyle(.secondary)
            Text(value).monospacedDigit()
            Text(unit).foregroundStyle(.secondary)
        }
        .font(.caption)
    }

    private func disksCard(_ m: SystemMetrics) -> some View {
        card("Disks", value: "R \(rate(m.diskReadMBps))  W \(rate(m.diskWriteMBps))") {
            ForEach(volumes) { v in
                Button { breakdown = v } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Image(systemName: v.isInternal ? "internaldrive" : "externaldrive").foregroundStyle(.secondary)
                            Text(v.name).lineLimit(1)
                            Spacer()
                            Text("\(bytesText(v.freeBytes)) free").monospacedDigit().foregroundStyle(.secondary)
                            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                        }
                        .font(.caption)
                        ProgressView(value: v.fraction)
                            .tint(v.fraction > 0.9 ? .red : v.fraction > 0.8 ? .orange : .blue)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .tip("\(bytesText(v.usedBytes)) used of \(bytesText(v.totalBytes)). Click for a breakdown.")
            }
        }
    }

    private func pressureColor(_ level: Int) -> Color { level >= 4 ? .red : level >= 2 ? .orange : .green }
    private func percent(_ v: Double) -> String { String(format: "%.0f%%", v) }
    private func gb(_ v: Double) -> String { String(format: "%.1f GB", v) }
    private func mb(_ v: Double) -> String { v >= 1024 ? String(format: "%.1f GB", v / 1024) : String(format: "%.0f MB", v) }
    private func rate(_ v: Double) -> String { v >= 1 ? String(format: "%.1f MB/s", v) : String(format: "%.0f KB/s", v * 1000) }
}

/// A rounded card in the menu bar panel: title and value on top, content below.
struct PanelCard<Content: View>: View {
    let title: String
    let value: String
    var valueColor: Color = .primary
    let content: Content

    init(_ title: String, value: String, valueColor: Color = .primary, @ViewBuilder content: () -> Content) {
        self.title = title
        self.value = value
        self.valueColor = valueColor
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.subheadline.weight(.semibold))
                Spacer()
                Text(value).font(.subheadline.monospacedDigit()).foregroundStyle(valueColor)
            }
            content
        }
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }
}
