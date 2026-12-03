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
    /// CPU or Memory drill-down: the top processes for that reading.
    @State private var drill: ProcessSortOption?
    @AppStorage("menuBar.panelTab") private var tab: Tab = .readings
    private let tick = Timer.publish(every: 3, on: .main, in: .common).autoconnect()

    enum Tab: String, CaseIterable { case readings = "Readings", controls = "Controls" }

    var body: some View {
        Group {
            if let v = breakdown {
                DiskBreakdownView(volume: v) { breakdown = nil }
            } else if let d = drill {
                processDrill(d)
            } else {
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Picker(selection: $tab) {
                            ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        } label: { EmptyView() }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                        Spacer()
                        Button(action: onClose) {
                            Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .pointerStyle(.link)
                        .tip("Close")
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 14)
                    .padding(.bottom, 6)
                    switch tab {
                    case .readings: cards
                    case .controls: ServiceControlsView()
                    }
                }
            }
        }
        .controlSize(.regular)
    }

    private var cards: some View {
        let m = monitor.history.last
        return ScrollView {
            VStack(alignment: .leading, spacing: 10) {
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
            .padding(.horizontal, 14)
            .padding(.top, 6)
            .padding(.bottom, 14)
        }
        .onAppear(perform: refresh)
        .onReceive(tick) { _ in refresh() }
    }

    private func refresh() {
        guard tab == .readings else { return }
        battery = BatteryInfo.read()
        volumes = VolumeInfo.all()
    }

    /// Process lists are the costly part, so they are only read while a drill-down is open.
    private func refreshProcesses() {
        switch drill {
        case .cpu: topCPU = monitor.getTopProcesses(sortBy: .cpu, limit: 10)
        case .memory: topMemory = monitor.getTopProcesses(sortBy: .memory, limit: 10)
        default: break
        }
    }

    /// A "›" row at the bottom of a card that opens its drill-down.
    private func drillLink(_ title: String, _ sort: ProcessSortOption) -> some View {
        Button { drill = sort; refreshProcesses() } label: {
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

    private func processDrill(_ sort: ProcessSortOption) -> some View {
        let isCPU = sort == .cpu
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Button { drill = nil } label: {
                    Image(systemName: "chevron.left").font(.callout.weight(.semibold)).frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .tip("Back to readings")
                Image(systemName: isCPU ? "cpu" : "memorychip").font(.callout).foregroundStyle(.secondary)
                Text(isCPU ? "Top processes by CPU" : "Top processes by memory").font(.callout.weight(.semibold))
                Spacer()
            }
            ScrollView {
                Group {
                    if isCPU {
                        processRows(topCPU, amount: \.cpuPercent) { percent($0.cpuPercent) }
                    } else {
                        processRows(topMemory, amount: \.memoryMB) { mb($0.memoryMB) }
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
            }
            Text("Updates every 3 seconds while open.").font(.caption).foregroundStyle(.secondary)
        }
        .padding(14)
        .onReceive(tick) { _ in refreshProcesses() }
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

    /// Top processes: name left (cut in the middle), value right, a thin bar against the largest.
    private func processRows(_ list: [SystemProcess], amount: KeyPath<SystemProcess, Double>,
                             value: @escaping (SystemProcess) -> String) -> some View {
        let largest = Swift.max(0.001, list.map { $0[keyPath: amount] }.max() ?? 1)
        return VStack(alignment: .leading, spacing: 7) {
            ForEach(list) { p in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(p.name).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 8)
                        Text(value(p)).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .font(.subheadline)
                    PanelBar(fraction: p[keyPath: amount] / largest, color: .blue.opacity(0.6))
                }
                .tip("PID \(String(p.id))")
            }
        }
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
                    Button { breakdown = v } label: {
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

/// A card in the menu bar panel (InfoBox look): icon and title left, the key number right, content below.
struct PanelCard<Content: View>: View {
    let title: String
    let icon: String
    let value: String
    var valueColor: Color = .primary
    let content: Content

    init(_ title: String, icon: String, value: String, valueColor: Color = .primary, @ViewBuilder content: () -> Content) {
        self.title = title
        self.icon = icon
        self.value = value
        self.valueColor = valueColor
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.callout).foregroundStyle(.secondary).frame(width: 18)
                Text(title).font(.callout.weight(.semibold))
                Spacer(minLength: 8)
                Text(value).font(.callout.weight(.semibold).monospacedDigit()).foregroundStyle(valueColor).lineLimit(1)
            }
            content
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
    }
}

/// A thin rounded bar filled from the left.
struct PanelBar: View {
    let fraction: Double
    let color: Color
    var height: CGFloat = 3

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(color).frame(width: g.size.width * CGFloat(min(1, max(0, fraction))))
            }
        }
        .frame(height: height)
    }
}

private extension String {
    func ifEmpty(_ other: String) -> String { isEmpty ? other : self }
}
