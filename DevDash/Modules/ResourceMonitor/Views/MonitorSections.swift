//
//  MonitorSections.swift
//  DevDash
//
//  The Resource Monitor pages:
//  - Overview: groups of hexagons. CPU and Memory are linked through Processes (what uses them); Power and
//    Network & Disk sit below. Menu bar settings are here too.
//  - CPU, Memory, System: charts first, with Clean Up and All Processes sliding in from the right.
//  Readings come from the shared monitor; who-uses-what from the shared process reader (on while shown).
//

import SwiftUI
import Charts

// MARK: - Flower layout

/// A hexagon with up to six around it: top right, right, bottom right, bottom left, left, top left.
struct FlowerLayout: Layout {
    var cellHeight: CGFloat
    var gap: CGFloat = 6
    private var w: CGFloat { cellHeight * 0.866 }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: 3 * w + 2 * gap, height: 2.5 * cellHeight + 2 * gap)
    }

    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let cx = b.midX - w / 2, cy = b.midY - cellHeight / 2
        let dx = w + gap, dy = cellHeight * 0.75 + gap
        let spots: [CGPoint] = [.zero, CGPoint(x: dx / 2, y: -dy), CGPoint(x: dx, y: 0), CGPoint(x: dx / 2, y: dy),
                                CGPoint(x: -dx / 2, y: dy), CGPoint(x: -dx, y: 0), CGPoint(x: -dx / 2, y: -dy)]
        for (i, s) in subviews.enumerated() where i < spots.count {
            s.place(at: CGPoint(x: cx + spots[i].x, y: cy + spots[i].y), proposal: ProposedViewSize(width: w, height: cellHeight))
        }
    }
}

/// A group: the flower and its name under it.
private struct Cluster<Content: View>: View {
    let title: String
    let size: CGFloat
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(spacing: 8) {
            FlowerLayout(cellHeight: size) { content() }
            Text(title.uppercased()).font(.caption.weight(.semibold)).tracking(1.5).foregroundColor(.secondary)
        }
    }
}

/// A moving dashed link between two groups.
private struct Link: View {
    let color: Color
    @State private var phase: CGFloat = 0
    var body: some View {
        Canvas { ctx, size in
            var p = Path()
            p.move(to: CGPoint(x: 0, y: size.height / 2))
            p.addLine(to: CGPoint(x: size.width, y: size.height / 2))
            ctx.stroke(p, with: .color(color.opacity(0.6)), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [4, 6], dashPhase: phase))
        }
        .frame(height: 10)
        .onAppear { withAnimation(.linear(duration: 1.2).repeatForever(autoreverses: false)) { phase = -20 } }
    }
}

// MARK: - Overview

/// One honeycomb, like the home page: the groups sit on a fixed grid, tinted cells link Processes to CPU,
/// Memory, Power and Network & Disk, each group's name is in the cell under it, and the rest are empty cells.
struct MonitorOverview: View {
    @ObservedObject private var model = MonitorModel.shared
    @ObservedObject private var monitor = ResourceMonitorState.shared.monitor
    @ObservedObject private var docker = DockerManagerState.shared
    @AppStorage(StatusItemController.enabledKey) private var menuBarOn = true
    @State private var style = StatusItemController.shared.currentStyle
    @State private var battery: BatteryInfo?
    @State private var boot: VolumeInfo?

    private struct Slot: Hashable { let r: Int; let c: Int }
    /// Rows -1…8 (the first is a margin of empty cells), 13 columns.
    private static let firstRow = -1, lastRow = 8, cols = 13

    /// CPU and Memory side by side in the middle, Processes under them, Power left, Network & Disk right.
    private static let cpuAt = Slot(r: 1, c: 4), memAt = Slot(r: 1, c: 8), procAt = Slot(r: 5, c: 6)
    private static let powerAt = Slot(r: 4, c: 2), netAt = Slot(r: 4, c: 11)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header.padding(.horizontal, 24).padding(.top, 20)
            GeometryReader { g in
                if let m = monitor.history.last { hive(m, in: g.size) } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            }
            .padding(.horizontal, 16).padding(.bottom, 16)
        }
        .onAppear { model.start(); boot = VolumeInfo.all().first(where: \.isBoot) }
        .onDisappear { model.stop() }
        .onReceive(monitor.$history) { _ in battery = BatteryInfo.read() }
    }

    private var header: some View {
        PageHeader(title: PageTitle(icon: "hexagon", title: "Overview", line: "Readings every 2 seconds.")) {
            HStack(spacing: 10) {
                Text("Show in menu bar").font(.callout).foregroundColor(.secondary)
                Toggle("Show in menu bar", isOn: $menuBarOn)
                    .toggleStyle(.switch).labelsHidden().controlSize(.small)
                    .onChange(of: menuBarOn) { _, _ in StatusItemController.shared.apply() }
                Text("|").foregroundColor(.secondary.opacity(0.5))
                Picker("Style", selection: $style) {
                    ForEach(StatusItemController.Style.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.menu).labelsHidden().fixedSize()
                .disabled(!menuBarOn)
                .onChange(of: style) { _, s in StatusItemController.shared.setStyle(s) }
            }
        }
    }

    // MARK: Grid

    /// Wide: the linked layout. When its cells would be smaller than `minR`, the groups wrap: as many per row
    /// as fit, one row of groups under the other, and the page scrolls.
    @ViewBuilder
    private func hive(_ m: SystemMetrics, in size: CGSize) -> some View {
        let sqrt3 = 3.0.squareRoot()
        let minR: CGFloat = 42
        let wideRows = Self.lastRow - Self.firstRow + 1
        let rWide = min(size.width / (CGFloat(Self.cols) * sqrt3 + sqrt3 / 2),
                        size.height / (CGFloat(wideRows - 1) * 1.5 + 2), 90)
        if rWide >= minR {
            render(placed(m), first: Self.firstRow, last: Self.lastRow, cols: Self.cols, r: rWide, size: size)
        } else {
            let r = max(minR, min(66, size.width / (8 * sqrt3)))
            let w = sqrt3 * r
            let visible = Int(size.width / w)
            let perRow = max(1, min(5, (visible - 1) / 4))
            let blocks = Int(ceil(5.0 / Double(perRow)))
            let cols = Int(ceil(size.width / w)) + 2
            let last = blocks * 5
            let height = CGFloat(last) * 1.5 * r + 2 * r
            ScrollView {
                render(stacked(m, perRow: perRow, cols: cols), first: 0, last: last, cols: cols, r: r,
                       size: CGSize(width: size.width, height: height))
                    .frame(height: height)
            }
        }
    }

    private func render(_ cells: [Slot: AnyView], first: Int, last: Int, cols: Int, r: CGFloat, size: CGSize) -> some View {
        let sqrt3 = 3.0.squareRoot()
        let w = sqrt3 * r, h = 2 * r
        let gridW = CGFloat(cols) * w + w / 2, gridH = CGFloat(last - first) * 1.5 * r + h
        let ox = (size.width - gridW) / 2, oy = max(0, (size.height - gridH) / 2)
        return ZStack(alignment: .topLeading) {
            ForEach(first...last, id: \.self) { row in
                ForEach(0..<cols, id: \.self) { col in
                    (cells[Slot(r: row, c: col)] ?? AnyView(EmptyHex()))
                        .frame(width: w, height: h)
                        .offset(x: ox + CGFloat(col) * w + (abs(row) % 2 == 1 ? w / 2 : 0), y: oy + CGFloat(row - first) * 1.5 * r)
                }
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipped()
        .mask(EdgeFade(horizontal: 0.05, vertical: 0.05))
    }

    /// Groups in rows of `perRow`, each row centred: CPU, Memory, Processes, Power, Network & Disk.
    private func stacked(_ m: SystemMetrics, perRow: Int, cols: Int) -> [Slot: AnyView] {
        let groups: [(String, Color, [AnyView])] = [
            ("CPU", .blue, cpu(m)), ("Memory", .purple, memory(m)), ("Processes", .orange, processes),
            ("Power", .green, power), ("Network & Disk", .teal, network(m)),
        ]
        var out: [Slot: AnyView] = [:]
        for (i, g) in groups.enumerated() {
            let block = i / perRow, j = i % perRow
            let inBlock = min(perRow, groups.count - block * perRow)
            let start = (cols - (4 * inBlock - 1)) / 2
            addGroup(&out, Slot(r: 1 + block * 5, c: start + j * 4 + 1), g.0, g.1, g.2)
        }
        return out
    }

    private func addGroup(_ out: inout [Slot: AnyView], _ at: Slot, _ title: String, _ color: Color, _ cells: [AnyView]) {
        guard let first = cells.first else { return }
        out[at] = first
        for (slot, v) in zip(Self.petals(at), cells.dropFirst()) { out[slot] = v }
        out[Slot(r: at.r + 2, c: at.c)] = AnyView(LabelHex(title: title, color: color))
    }

    /// Neighbours in flower order: top right, right, bottom right, bottom left, left, top left.
    private static func petals(_ s: Slot) -> [Slot] {
        let d = abs(s.r) % 2 == 1 ? 0 : -1
        return [Slot(r: s.r - 1, c: s.c + d + 1), Slot(r: s.r, c: s.c + 1), Slot(r: s.r + 1, c: s.c + d + 1),
                Slot(r: s.r + 1, c: s.c + d), Slot(r: s.r, c: s.c - 1), Slot(r: s.r - 1, c: s.c + d)]
    }

    private func placed(_ m: SystemMetrics) -> [Slot: AnyView] {
        var out: [Slot: AnyView] = [:]
        addGroup(&out, Self.cpuAt, "CPU", .blue, cpu(m))
        addGroup(&out, Self.procAt, "Processes", .orange, processes)
        addGroup(&out, Self.memAt, "Memory", .purple, memory(m))
        addGroup(&out, Self.powerAt, "Power", .green, power)
        addGroup(&out, Self.netAt, "Network & Disk", .teal, network(m))
        // Links: CPU to Memory, both down to Processes, Processes out to Power and Network & Disk.
        out[Slot(r: 1, c: 6)] = AnyView(LinkHex(from: .blue, to: .purple))
        out[Slot(r: 3, c: 5)] = AnyView(LinkHex(from: .blue, to: .orange))
        out[Slot(r: 3, c: 7)] = AnyView(LinkHex(from: .orange, to: .purple))
        out[Slot(r: 4, c: 4)] = AnyView(LinkHex(from: .green, to: .orange))
        out[Slot(r: 4, c: 5)] = AnyView(LinkHex(from: .green, to: .orange))
        out[Slot(r: 4, c: 8)] = AnyView(LinkHex(from: .orange, to: .teal))
        out[Slot(r: 4, c: 9)] = AnyView(LinkHex(from: .orange, to: .teal))
        return out
    }

    // MARK: Groups

    private func cpu(_ m: SystemMetrics) -> [AnyView] {
        let cores = model.cores
        let busiest = cores.max() ?? 0
        let busy = cores.filter { $0 >= 50 }.count
        let load = loadAverage()
        let top = model.consumers().max { $0.cpu < $1.cpu }
        return [
            AnyView(HexGauge(icon: "cpu", title: "CPU", value: pct(m.cpuUsagePercent), fraction: m.cpuUsagePercent / 100,
                             color: heat(m.cpuUsagePercent, .blue))),
            AnyView(HexGauge(icon: "flame", title: "Busiest core", value: pct(busiest), fraction: busiest / 100, color: heat(busiest, .blue))),
            AnyView(HexGauge(icon: "square.grid.3x3.fill", title: "Busy cores", value: "\(busy) of \(cores.count)",
                             fraction: cores.isEmpty ? 0 : Double(busy) / Double(cores.count), color: .blue)),
            AnyView(HexGauge(icon: "chart.line.uptrend.xyaxis", title: "Load 1 min", value: String(format: "%.1f", load.0),
                             fraction: min(1, load.0 / Double(max(1, cores.count))), color: .blue)),
            AnyView(HexGauge(icon: "chart.line.flattrend.xyaxis", title: "Load 5 min", value: String(format: "%.1f", load.1),
                             fraction: min(1, load.1 / Double(max(1, cores.count))), color: .blue)),
            AnyView(HexGauge(icon: "clock", title: "Up", value: uptime(), color: .blue)),
            AnyView(HexGauge(icon: "app.badge", title: "Top", value: top.map { pct($0.cpu) } ?? "–", detail: top?.name, color: .blue)),
        ]
    }

    private var processes: [AnyView] {
        let byMem = model.consumers().sorted { $0.memMB > $1.memMB }
        var cells = [AnyView(HexGauge(icon: "square.stack.3d.up", title: "Processes", value: model.rows.isEmpty ? "–" : String(model.rows.count),
                                      detail: "\(model.apps.count) apps", color: .orange))]
        // Petal order puts Clean Up at the bottom right, nearest the links down.
        let tops = byMem.prefix(5).map { c in
            AnyView(HexGauge(icon: c.isApp ? "app" : "gearshape", title: c.name, value: MonitorFormat.mem(c.memMB),
                             detail: pct(c.cpu) + " CPU", color: .orange))
        }
        cells += tops.prefix(2)
        cells.append(AnyView(HexGauge(icon: "paintbrush.fill", title: "Clean Up", value: MonitorFormat.mem(cleanable), detail: "you can free",
                                      color: .green)))
        cells += tops.dropFirst(2)
        return cells
    }

    private func memory(_ m: SystemMetrics) -> [AnyView] {
        let pc: Color = m.memoryPressure >= 4 ? .red : m.memoryPressure >= 2 ? .orange : .purple
        let free = max(0, m.memoryTotalGB - m.memoryUsedGB)
        return [
            AnyView(HexGauge(icon: "memorychip", title: "Memory", value: gb(m.memoryUsedGB), detail: String(format: "of %.0f GB", m.memoryTotalGB),
                             fraction: m.memoryUsedGB / max(1, m.memoryTotalGB), color: pc)),
            AnyView(HexGauge(icon: "gauge.with.needle", title: "Pressure", value: m.memoryPressure >= 4 ? "Critical" : m.memoryPressure >= 2 ? "High" : "Normal",
                             fraction: Double(m.memoryPressure) / 4, color: pc)),
            AnyView(HexGauge(icon: "rectangle.compress.vertical", title: "Compressed", value: gb(m.memoryCompressedGB),
                             fraction: m.memoryCompressedGB / max(1, m.memoryTotalGB), color: .purple)),
            AnyView(HexGauge(icon: "lock", title: "Wired", value: gb(m.memoryWiredGB), fraction: m.memoryWiredGB / max(1, m.memoryTotalGB),
                             color: .purple)),
            AnyView(HexGauge(icon: "arrow.left.arrow.right", title: "Swap", value: gb(m.swapUsedGB), fraction: m.swapUsedGB / max(0.1, m.swapTotalGB),
                             color: m.swapUsedGB > 2 ? .red : .purple)),
            AnyView(HexGauge(icon: "circle.dashed", title: "Free", value: gb(free), fraction: free / max(1, m.memoryTotalGB), color: .purple)),
            AnyView(HexGauge(icon: "doc.on.doc", title: "Apps", value: MonitorFormat.mem(model.apps.reduce(0) { $0 + $1.memMB }),
                             detail: "\(model.apps.count) open", color: .purple)),
        ]
    }

    private var power: [AnyView] {
        let (thermal, tColor, tf) = Self.thermal
        guard let b = battery else {
            return [AnyView(HexGauge(icon: "powerplug", title: "Power", value: "AC", color: .green)),
                    AnyView(HexGauge(icon: "thermometer.medium", title: "Thermal", value: thermal, fraction: tf, color: tColor))]
        }
        return [
            AnyView(HexGauge(icon: b.charging ? "battery.100percent.bolt" : "battery.75percent", title: "Battery", value: "\(b.percent)%",
                             fraction: Double(b.percent) / 100, color: b.percent <= 20 ? .orange : .green)),
            AnyView(HexGauge(icon: "thermometer.medium", title: "Thermal", value: thermal, fraction: tf, color: tColor)),
            AnyView(HexGauge(icon: "bolt", title: b.watts ?? 0 < 0 ? "Draw" : "Power in", value: b.watts.map { String(format: "%.1f W", abs($0)) } ?? "–",
                             color: .green)),
            AnyView(HexGauge(icon: "heart", title: "Health", value: b.healthPercent.map { "\($0)%" } ?? "–",
                             fraction: Double(b.healthPercent ?? 0) / 100, color: .green)),
            AnyView(HexGauge(icon: "arrow.triangle.2.circlepath", title: "Cycles", value: b.cycles.map(String.init) ?? "–", color: .green)),
            AnyView(HexGauge(icon: "clock", title: b.charging ? "To full" : b.onAC ? "On power" : "Left",
                             value: b.minutesLeft.map { String(format: "%d:%02d", $0 / 60, $0 % 60) } ?? (b.onAC ? "AC" : "–"), color: .green)),
            AnyView(HexGauge(icon: "thermometer.sun", title: "Battery temp", value: b.temperatureC.map { String(format: "%.0f °C", $0) } ?? "–",
                             color: .green)),
        ]
    }

    private func network(_ m: SystemMetrics) -> [AnyView] {
        let running = docker.manager.containersList.filter { $0.status == .running }.count
        var cells = [
            AnyView(HexGauge(icon: "network", title: "Download", value: MonitorFormat.rate(m.networkDownloadMBps), color: .teal)),
            AnyView(HexGauge(icon: "arrow.up.circle", title: "Upload", value: MonitorFormat.rate(m.networkUploadMBps), color: .teal)),
            AnyView(HexGauge(icon: "arrow.down.doc", title: "Disk read", value: MonitorFormat.rate(m.diskReadMBps), color: .indigo)),
            AnyView(HexGauge(icon: "square.and.arrow.down", title: "Disk write", value: MonitorFormat.rate(m.diskWriteMBps), color: .indigo)),
        ]
        if let v = boot {
            cells.append(AnyView(HexGauge(icon: "internaldrive", title: "Free space", value: bytesText(v.freeBytes), fraction: v.fraction,
                                          color: v.fraction > 0.9 ? .red : .indigo)))
        }
        cells.append(AnyView(HexGauge(icon: "shippingbox", title: "Containers", value: String(running), color: running > 0 ? .green : .gray)))
        return cells
    }

    // MARK: Helpers

    private var cleanable: Double { model.apps.reduce(0) { $0 + $1.memMB } + model.background.reduce(0) { $0 + $1.memMB } }

    static var thermal: (String, Color, Double) {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: ("Normal", .green, 0.25)
        case .fair: ("Fair", .yellow, 0.5)
        case .serious: ("Serious", .orange, 0.75)
        default: ("Critical", .red, 1)
        }
    }

    private func loadAverage() -> (Double, Double) {
        var l = [Double](repeating: 0, count: 3)
        return getloadavg(&l, 3) == 3 ? (l[0], l[1]) : (0, 0)
    }

    private func uptime() -> String {
        let s = Int(ProcessInfo.processInfo.systemUptime)
        return s >= 86_400 ? "\(s / 86_400)d \(s % 86_400 / 3600)h" : "\(s / 3600)h \(s % 3600 / 60)m"
    }
}

/// A cell with nothing in it, like the home page's.
struct EmptyHex: View {
    var body: some View {
        ZStack {
            HexagonShape().fill(HiveStyle.emptyEdge)
            HexagonShape().fill(HiveStyle.emptyFill).padding(2)
        }
    }
}

/// A cell that joins two groups: their colours on the edge, with a slow glow.
private struct LinkHex: View {
    let from: Color
    let to: Color
    @State private var glow = false
    var body: some View {
        ZStack {
            HexagonShape().fill(LinearGradient(colors: [from.opacity(0.55), to.opacity(0.55)], startPoint: .leading, endPoint: .trailing))
            HexagonShape().fill(LinearGradient(colors: [from.opacity(0.14), to.opacity(0.14)], startPoint: .leading, endPoint: .trailing))
                .background(HexagonShape().fill(HiveStyle.emptyFill))
                .padding(2)
        }
        .opacity(glow ? 1 : 0.6)
        .onAppear { withAnimation(.easeInOut(duration: 2.4).repeatForever()) { glow = true } }
    }
}

/// The group's name, in the cell under it, like the home page's headers.
private struct LabelHex: View {
    let title: String
    let color: Color
    var body: some View {
        GeometryReader { g in
            ZStack {
                HexagonShape().fill(Color.white.opacity(0.35))
                HexagonShape().fill(Color(red: 0.14, green: 0.15, blue: 0.18)).padding(2)
                Text(title.uppercased())
                    .font(.system(size: g.size.height * 0.1, weight: .bold)).tracking(0.8)
                    .foregroundColor(color)
                    .multilineTextAlignment(.center)
                    .lineLimit(2).minimumScaleFactor(0.7)
                    .padding(.horizontal, g.size.width * 0.12)
            }
        }
    }
}

private func pct(_ v: Double) -> String { String(format: "%.0f%%", v) }
private func gb(_ v: Double) -> String { String(format: "%.1f GB", v) }
private func heat(_ v: Double, _ base: Color) -> Color { v >= 85 ? .red : v >= 60 ? .orange : base }

// MARK: - Top users chart

/// Horizontal bars of who uses the most (apps counted with their helpers). Drawn by hand so each name sits
/// on its own bar: icon and name, a bar against the largest, the value.
struct TopBars: View {
    let title: String
    let items: [MonitorModel.Consumer]
    let value: (MonitorModel.Consumer) -> Double
    let label: (MonitorModel.Consumer) -> String
    let color: Color

    var body: some View {
        let largest = max(0.0001, items.map(value).max() ?? 1)
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.subheadline.weight(.semibold))
            ForEach(Array(items.enumerated()), id: \.offset) { _, c in
                HStack(spacing: 12) {
                    HStack(spacing: 8) {
                        ProcIcon(pid: c.id, path: "").frame(width: 18, height: 18)
                        Text(c.name).lineLimit(1).truncationMode(.middle)
                    }
                    .frame(width: 240, alignment: .leading)
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.05))
                            Capsule()
                                .fill(LinearGradient(colors: [color.opacity(c.isApp ? 0.95 : 0.6), color.opacity(c.isApp ? 0.6 : 0.35)],
                                                     startPoint: .leading, endPoint: .trailing))
                                .frame(width: max(6, g.size.width * value(c) / largest))
                                .animation(.easeOut(duration: 0.5), value: value(c))
                        }
                    }
                    .frame(height: 12)
                    Text(label(c)).font(.callout.monospacedDigit()).foregroundColor(.secondary).frame(width: 90, alignment: .trailing)
                }
                .font(.callout)
                .frame(height: 22)
            }
        }
        .padding(14)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
    }
}

// MARK: - Honeycomb strip

/// A strip of honeycomb across the page, like the home page: the cells in the middle, empty cells around.
struct HiveBand: View {
    let rows: [[AnyView]]
    var cellHeight: CGFloat = 118
    var padRows = 1

    private struct Key: Hashable { let r: Int; let c: Int }

    /// Rows that make a rounded group: 7 → 2·3·2, 10 → 3·4·3.
    static func blob(_ cells: [AnyView]) -> [[AnyView]] {
        let n = cells.count
        let rc = n <= 5 ? 1 : n <= 12 ? 3 : 5
        var sizes = Array(repeating: n / rc, count: rc)
        let order = (0..<rc).sorted { abs($0 - rc / 2) < abs($1 - rc / 2) }
        for i in 0..<(n % rc) { sizes[order[i]] += 1 }
        var out: [[AnyView]] = [], k = 0
        for z in sizes { out.append(Array(cells[k..<k + z])); k += z }
        return out
    }

    /// Fill the height given (rows of empty cells above and below) instead of a fixed strip.
    var fillHeight = false
    /// Half cells above and below instead of whole rows. Wraps when the row does not fit.
    var halfEdges = false
    var minCell: CGFloat = 84
    @State private var width: CGFloat = 1000

    /// Cell size and rows for the width: as big as `cellHeight`, as small as `minCell`, then more rows.
    private func strip(_ width: CGFloat) -> (rows: [[AnyView]], h: CGFloat) {
        let items = rows.flatMap { $0 }
        let n = max(1, items.count)
        let h = min(cellHeight, max(minCell, width / (CGFloat(n) + 1) / 0.866))
        let fit = max(1, Int(width / (h * 0.866)) - 1)
        let rowCount = Int(ceil(Double(n) / Double(fit)))
        let per = Int(ceil(Double(n) / Double(rowCount)))
        let out = stride(from: 0, to: items.count, by: per).map { Array(items[$0..<min(items.count, $0 + per)]) }
        return (out.isEmpty ? [[]] : out, h)
    }

    var body: some View {
        let h = cellHeight, w = h * 0.866, step = h * 0.75
        if fillHeight {
            GeometryReader { g in
                let total = Int(ceil(g.size.height / step)) + 2
                let top = (total - rows.count) / 2
                let oy = (g.size.height - (CGFloat(total - 1) * step + h)) / 2
                grid(size: g.size, total: total, top: top, oy: oy, w: w, h: h, step: step)
            }
            .clipped()
            .mask(EdgeFade())
        } else if halfEdges {
            // Cells shrink to fit the width, down to `minCell`, then wrap into more rows.
            // Half cells run above and below.
            let lay = strip(width)
            let sh = lay.h, sw = sh * 0.866, sstep = sh * 0.75
            GeometryReader { g in
                grid(size: g.size, rows: lay.rows, total: lay.rows.count + 2, top: 1, oy: -sh / 4, w: sw, h: sh, step: sstep)
            }
            .frame(height: CGFloat(lay.rows.count - 1) * sstep + sh * 2)
            .clipped()
            .mask(EdgeFade(horizontal: 0.08, vertical: 0.22))
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        } else {
            let total = rows.count + 2 * padRows
            GeometryReader { g in
                grid(size: g.size, total: total, top: padRows, oy: 0, w: w, h: h, step: step)
            }
            .frame(height: CGFloat(total - 1) * step + h)
            .clipped()
        }
    }

    private func grid(size: CGSize, rows: [[AnyView]]? = nil, total: Int, top: Int, oy: CGFloat, w: CGFloat, h: CGFloat, step: CGFloat) -> some View {
        let cols = Int(ceil(size.width / w)) + 2
        let ox = (size.width - CGFloat(cols) * w - w / 2) / 2
        let placed = place(rows ?? self.rows, width: size.width, w: w, ox: ox, top: top)
        return ZStack(alignment: .topLeading) {
            ForEach(0..<total, id: \.self) { r in
                ForEach(0..<cols, id: \.self) { c in
                    (placed[Key(r: r, c: c)] ?? AnyView(EmptyHex()))
                        .frame(width: w, height: h)
                        .offset(x: ox + CGFloat(c) * w + (r % 2 == 1 ? w / 2 : 0), y: oy + CGFloat(r) * step)
                }
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    /// Each row centred on the page.
    private func place(_ rows: [[AnyView]], width: CGFloat, w: CGFloat, ox: CGFloat, top: Int) -> [Key: AnyView] {
        var out: [Key: AnyView] = [:]
        for (i, items) in rows.enumerated() {
            let r = i + top
            let shift: CGFloat = r % 2 == 1 ? w / 2 : 0
            let start = Int(((width / 2 - ox - shift - w / 2) / w - CGFloat(items.count - 1) / 2).rounded())
            for (k, v) in items.enumerated() { out[Key(r: r, c: start + k)] = v }
        }
        return out
    }
}

// MARK: - CPU

struct CPUPage: View {
    @ObservedObject private var model = MonitorModel.shared
    @ObservedObject private var monitor = ResourceMonitorState.shared.monitor

    var body: some View {
        let k = MonitorModel.coreKinds
        FillPage {
                PageHeader(title: PageTitle(icon: "cpu", title: "CPU", line: k.performance > 0
                                            ? "\(model.cores.count) cores: \(k.performance) performance, \(k.efficiency) efficiency."
                                            : "\(model.cores.count) cores.")) {
                    MonitorActions(processesSort: .cpu)
                }
                HiveBand(rows: [model.cores.enumerated().map { i, v in
                    AnyView(HexGauge(icon: "cpu", title: "Core \(i + 1)", value: pct(v), fraction: v / 100, color: heat(v, .blue)))
                }], cellHeight: 160, halfEdges: true)
                HistoryChart(title: "CPU, last 2 minutes", unit: "%", maxY: 100,
                             series: [("CPU", .blue, monitor.history.map(\.cpuUsagePercent))], height: nil)
                    .frame(minHeight: 170, maxHeight: 260)
                TopBars(title: "Using the most CPU", items: Array(model.consumers().sorted { $0.cpu > $1.cpu }.prefix(10)),
                        value: \.cpu, label: { pct($0.cpu) }, color: .blue)
        }
        .onAppear { model.start() }
        .onDisappear { model.stop() }
    }
}

// MARK: - Memory

struct MemoryPage: View {
    @ObservedObject private var model = MonitorModel.shared
    @ObservedObject private var monitor = ResourceMonitorState.shared.monitor

    var body: some View {
        let h = monitor.history
        FillPage {
                PageHeader(title: PageTitle(icon: "memorychip", title: "Memory",
                                            line: "macOS keeps spare memory as cache, so a full bar is fine. Pressure is what matters.")) {
                    MonitorActions(processesSort: .memory)
                }
                if let m = h.last { HiveBand(rows: [cells(m)], cellHeight: 160, halfEdges: true) }
                ChartPair(a: HistoryChart(title: "Used and compressed", unit: "GB", maxY: h.last?.memoryTotalGB,
                                          series: [("Used", .purple, h.map(\.memoryUsedGB)), ("Compressed", .pink, h.map(\.memoryCompressedGB))],
                                          height: nil).frame(minHeight: 170, maxHeight: 260),
                          b: HistoryChart(title: "Swap", unit: "GB", maxY: nil, series: [("Swap", .orange, h.map(\.swapUsedGB))], height: nil)
                            .frame(minHeight: 170, maxHeight: 260))
                TopBars(title: "Using the most memory", items: Array(model.consumers().sorted { $0.memMB > $1.memMB }.prefix(10)),
                        value: \.memMB, label: { MonitorFormat.mem($0.memMB) }, color: .purple)
        }
        .onAppear { model.start() }
        .onDisappear { model.stop() }
    }

    private func cells(_ m: SystemMetrics) -> [AnyView] {
        let pc: Color = m.memoryPressure >= 4 ? .red : m.memoryPressure >= 2 ? .orange : .purple
        let free = max(0, m.memoryTotalGB - m.memoryUsedGB)
        let t = max(1, m.memoryTotalGB)
        return [
            AnyView(HexGauge(icon: "gauge.with.needle", title: "Pressure", value: m.memoryPressure >= 4 ? "Critical" : m.memoryPressure >= 2 ? "High" : "Normal",
                             fraction: Double(m.memoryPressure) / 4, color: pc)),
            AnyView(HexGauge(icon: "doc.on.doc", title: "Apps", value: MonitorFormat.mem(model.apps.reduce(0) { $0 + $1.memMB }),
                             detail: "\(model.apps.count) open", color: .purple)),
            AnyView(HexGauge(icon: "rectangle.compress.vertical", title: "Compressed", value: gb(m.memoryCompressedGB),
                             fraction: m.memoryCompressedGB / t, color: .purple)),
            AnyView(HexGauge(icon: "memorychip", title: "Used", value: gb(m.memoryUsedGB), detail: String(format: "of %.0f GB", m.memoryTotalGB),
                             fraction: m.memoryUsedGB / t, color: pc)),
            AnyView(HexGauge(icon: "lock", title: "Wired", value: gb(m.memoryWiredGB), fraction: m.memoryWiredGB / t, color: .purple)),
            AnyView(HexGauge(icon: "arrow.left.arrow.right", title: "Swap", value: gb(m.swapUsedGB),
                             fraction: m.swapUsedGB / max(0.1, m.swapTotalGB), color: m.swapUsedGB > 2 ? .red : .purple)),
            AnyView(HexGauge(icon: "circle.dashed", title: "Free", value: gb(free), fraction: free / t, color: .purple)),
        ]
    }
}

// MARK: - System

struct SystemPage: View {
    let openVolume: (VolumeInfo) -> Void
    @ObservedObject private var monitor = ResourceMonitorState.shared.monitor
    @ObservedObject private var docker = DockerManagerState.shared
    @State private var volumes: [VolumeInfo] = []
    @State private var battery: BatteryInfo?

    var body: some View {
        let h = monitor.history
        FillPage {
                PageTitle(icon: "network", title: "System", line: "Network, disks, power and containers.")
                HiveBand(rows: [cells], cellHeight: 160, halfEdges: true)
                ChartPair(a: HistoryChart(title: "Network", unit: "MB/s", maxY: nil,
                                          series: [("Down", .teal, h.map(\.networkDownloadMBps)), ("Up", .mint, h.map(\.networkUploadMBps))], height: nil)
                            .frame(minHeight: 170, maxHeight: 260),
                          b: HistoryChart(title: "Disk", unit: "MB/s", maxY: nil,
                                          series: [("Read", .indigo, h.map(\.diskReadMBps)), ("Write", .orange, h.map(\.diskWriteMBps))], height: nil)
                            .frame(minHeight: 170, maxHeight: 260))
        }
        .onAppear { volumes = VolumeInfo.all(); battery = BatteryInfo.read() }
        .onReceive(monitor.$history) { _ in battery = BatteryInfo.read() }
    }

    private var cells: [AnyView] {
        var out: [AnyView] = volumes.map { v in
            AnyView(HexGauge(icon: v.isInternal ? "internaldrive" : "externaldrive", title: v.name, value: bytesText(v.freeBytes),
                             detail: "free", fraction: v.fraction,
                             color: v.fraction > 0.9 ? .red : v.fraction > 0.8 ? .orange : .indigo))
        }
        let t = MonitorOverview.thermal
        out.append(AnyView(HexGauge(icon: "thermometer.medium", title: "Thermal", value: t.0, detail: "slows down from Serious", fraction: t.2, color: t.1)))
        if let b = battery {
            out.append(AnyView(HexGauge(icon: b.charging ? "battery.100percent.bolt" : "battery.75percent", title: "Battery", value: "\(b.percent)%",
                                        detail: b.charging ? "charging" : b.onAC ? "on power" : "on battery",
                                        fraction: Double(b.percent) / 100, color: b.percent <= 20 ? .orange : .green)))
            out.append(AnyView(HexGauge(icon: "heart", title: "Battery health", value: b.healthPercent.map { "\($0)%" } ?? "–",
                                        detail: b.cycles.map { "\($0) cycles" }, fraction: Double(b.healthPercent ?? 0) / 100, color: .green)))
        }
        for e in ContainerEngine.allCases {
            let on = docker.engineInfo[e]?.isRunning == true
            let n = docker.manager.containersList.filter { $0.engine == e && $0.status == .running }.count
            out.append(AnyView(HexGauge(icon: "shippingbox", title: e.hostName, value: on ? "\(n) running" : "Off", color: on ? .green : .gray)))
        }
        return out
    }
}
