//
//  HiveView.swift
//  DevDash
//
//  The home page: a greeting and a honeycomb. Each cell is something DevDash runs or tracks.
//  A cluster per module sits around its header cell; DevDash is the centre cell.
//  Lit cells are working (running services and containers, high memory). Clicking a cell opens its module.
//  Pulses use SwiftUI repeat animations only (no timers); data comes from the modules' shared state.
//

import SwiftUI

// MARK: - Cell model

private enum HiveKind {
    case header, running, container, ec2, item, off, warn, empty

    var edge: Color {
        switch self {
        case .header: return Color.white.opacity(0.35)
        case .running: return .green
        case .container: return .blue
        case .ec2: return Color.orange.opacity(0.75)
        case .item: return Color.blue.opacity(0.35)
        case .off: return Color.white.opacity(0.14)
        case .warn: return .orange
        case .empty: return HiveStyle.emptyEdge
        }
    }

    var fill: Color {
        switch self {
        case .header: return Color(red: 0.14, green: 0.15, blue: 0.18)
        case .running: return Color(red: 0.14, green: 0.27, blue: 0.21)
        case .container: return Color(red: 0.11, green: 0.18, blue: 0.27)
        case .ec2: return Color(red: 0.18, green: 0.15, blue: 0.11)
        case .item: return Color(red: 0.11, green: 0.13, blue: 0.17)
        case .off: return Color(red: 0.106, green: 0.11, blue: 0.125)
        case .warn: return Color(red: 0.23, green: 0.17, blue: 0.10)
        case .empty: return HiveStyle.emptyFill
        }
    }

    var pulses: Bool { self == .running || self == .container || self == .warn }
}

private struct HiveCell: Identifiable {
    let id: String
    var title: String
    var detail: String = ""
    var kind: HiveKind
    var module: String?
    var tip: String?
}

private struct Cluster {
    let header: HiveCell
    let members: [HiveCell]
}

/// Offset-row hex grid position (odd rows shifted right by half a cell).
private struct Slot: Hashable { let r: Int; let c: Int }

// MARK: - View

struct HiveView: View {
    let onSelectModule: (String) -> Void

    @ObservedObject private var services = ServiceManagerState.shared
    @ObservedObject private var docker = DockerManagerState.shared
    @ObservedObject private var ec2 = EC2ManagerState.shared
    @ObservedObject private var repos = RepositoriesState.shared
    @ObservedObject private var db = DBExplorerState.shared
    @ObservedObject private var monitor = ResourceMonitorState.shared.monitor

    private static let rows = 9
    private static let cols = 11
    private static let center = Slot(r: 4, c: 5)
    /// Header cells, one per cluster, in cluster order.
    private static let headers: [Slot] = [
        Slot(r: 2, c: 3), Slot(r: 2, c: 7), Slot(r: 4, c: 9),
        Slot(r: 6, c: 7), Slot(r: 6, c: 3), Slot(r: 4, c: 1),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(greeting)
                .font(.system(size: 28, weight: .semibold))
                .padding(.horizontal, 32)
                .padding(.top, 28)
            GeometryReader { geo in
                hive(in: geo.size)
            }
            .padding(24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(red: 0.078, green: 0.082, blue: 0.098))
    }

    private var greeting: String {
        let h = Calendar.current.component(.hour, from: Date())
        let part = h < 12 ? "Good morning" : h < 18 ? "Good afternoon" : "Good evening"
        let first = NSFullUserName().split(separator: " ").first.map(String.init) ?? NSUserName()
        return "\(part), \(first)"
    }

    // MARK: Layout

    private func hive(in size: CGSize) -> some View {
        let cells = placedCells()
        // Pointy-top hexes: width = √3·r, row step = 1.5·r.
        let sqrt3 = 3.0.squareRoot()
        let rFromW = size.width / (CGFloat(Self.cols) * sqrt3 + sqrt3 / 2)
        let rFromH = size.height / (CGFloat(Self.rows - 1) * 1.5 + 2)
        let r = max(20, min(rFromW, rFromH, 72))
        let w = sqrt3 * r, h = 2 * r
        let gridW = CGFloat(Self.cols) * w + w / 2
        let gridH = CGFloat(Self.rows - 1) * 1.5 * r + h
        let ox = (size.width - gridW) / 2, oy = (size.height - gridH) / 2

        return ZStack(alignment: .topLeading) {
            ForEach(cells, id: \.0) { slot, cell in
                let x = ox + CGFloat(slot.c) * w + (slot.r % 2 == 1 ? w / 2 : 0)
                let y = oy + CGFloat(slot.r) * 1.5 * r
                Group {
                    if slot == Self.center {
                        HiveCenterCell(size: r)
                    } else {
                        HiveCellView(cell: cell, radius: r) {
                            if let m = cell.module { onSelectModule(m) }
                        }
                    }
                }
                .frame(width: w, height: h)
                .offset(x: x, y: y)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .mask(EdgeFade(horizontal: 0.05, vertical: 0.06))
    }

    /// Every grid slot with its cell: clusters around their headers, the rest empty.
    private func placedCells() -> [(Slot, HiveCell)] {
        var taken: [Slot: HiveCell] = [Self.center: HiveCell(id: "center", title: "DevDash", kind: .header)]
        for (i, cluster) in clusters().enumerated() where i < Self.headers.count {
            let head = Self.headers[i]
            taken[head] = cluster.header
            var free = Self.neighbours(head).filter { taken[$0] == nil && Self.inGrid($0) }
            // Second ring when a cluster has more than its free neighbours.
            if cluster.members.count > free.count {
                let ring2 = free.flatMap(Self.neighbours).filter { taken[$0] == nil && $0 != head && !free.contains($0) && Self.inGrid($0) }
                var seen = Set<Slot>()
                free += ring2.filter { seen.insert($0).inserted }
            }
            for (slot, member) in zip(free, cluster.members) { taken[slot] = member }
        }
        var out: [(Slot, HiveCell)] = []
        for r in 0..<Self.rows {
            for c in 0..<Self.cols {
                let s = Slot(r: r, c: c)
                out.append((s, taken[s] ?? HiveCell(id: "e\(r)-\(c)", title: "", kind: .empty)))
            }
        }
        return out
    }

    private static func inGrid(_ s: Slot) -> Bool { s.r >= 0 && s.r < rows && s.c >= 0 && s.c < cols }

    private static func neighbours(_ s: Slot) -> [Slot] {
        let d = s.r % 2 == 1 ? 0 : -1
        return [Slot(r: s.r, c: s.c - 1), Slot(r: s.r, c: s.c + 1),
                Slot(r: s.r - 1, c: s.c + d), Slot(r: s.r - 1, c: s.c + d + 1),
                Slot(r: s.r + 1, c: s.c + d), Slot(r: s.r + 1, c: s.c + d + 1)]
    }

    // MARK: Data

    /// Up to `cap` cells; when there are more, the last cell says how many are left.
    private func capped(_ cells: [HiveCell], cap: Int, module: String, prefix: String) -> [HiveCell] {
        guard cells.count > cap else { return cells }
        return Array(cells.prefix(cap - 1)) + [HiveCell(id: "\(prefix)-more", title: "+ \(cells.count - cap + 1)", detail: "more", kind: .item, module: module)]
    }

    private func clusters() -> [Cluster] {
        var out: [Cluster] = []

        // Services: running first, then pinned, then the rest.
        let list = services.manager.servicesList
        let sorted = list.filter(\.isRunning) + list.filter { !$0.isRunning && $0.isPinned } + list.filter { !$0.isRunning && !$0.isPinned }
        let svcCells = sorted.map { s in
            HiveCell(id: "s-\(s.id)", title: s.name, detail: s.isRunning ? (s.port.map { ":\(String($0))" } ?? "running") : "",
                     kind: s.isRunning ? .running : .off, module: "service-manager",
                     tip: "\(s.name) · \(s.isRunning ? "running" : "stopped")")
        }
        out.append(Cluster(header: HiveCell(id: "h-svc", title: "SERVICES", detail: "\(list.filter(\.isRunning).count) of \(list.count)", kind: .header, module: "service-manager"),
                           members: capped(svcCells, cap: 10, module: "service-manager", prefix: "s")))

        // Containers (Docker engine only, like the sidebar).
        let engineOn = docker.isRunning(.docker)
        let containers = docker.manager.containersList.filter { $0.engine == .docker }
        var cCells = [HiveCell(id: "c-engine", title: "Colima", detail: engineOn ? "engine on" : "engine off",
                               kind: engineOn ? .container : .off, module: "docker-manager")]
        cCells += containers.map { c in
            HiveCell(id: "c-\(c.id)", title: c.name, detail: c.status == .running ? "running" : "",
                     kind: c.status == .running ? .running : .off, module: "docker-manager",
                     tip: "\(c.name) · \(c.image)")
        }
        out.append(Cluster(header: HiveCell(id: "h-con", title: "CONTAINERS", detail: "\(containers.filter { $0.status == .running }.count) running", kind: .header, module: "docker-manager"),
                           members: capped(cCells, cap: 6, module: "docker-manager", prefix: "c")))

        // Databases.
        let conns = db.manager.connections
        let dCells = conns.map { HiveCell(id: "d-\($0.id)", title: $0.name, kind: .item, module: "db-explorer", tip: "\($0.host):\(String($0.port))") }
        out.append(Cluster(header: HiveCell(id: "h-db", title: "DATABASES", detail: String(conns.count), kind: .header, module: "db-explorer"),
                           members: capped(dCells, cap: 6, module: "db-explorer", prefix: "d")))

        // EC2.
        let instances = ec2.manager.groups.flatMap { g in g.instances.map { (g.name, $0) } }
        let eCells = instances.map { g, i in
            HiveCell(id: "e-\(i.id)", title: i.name, detail: i.lastKnownIP ?? "no IP", kind: i.lastKnownIP == nil ? .off : .ec2,
                     module: "ec2-manager", tip: "\(g) · \(i.lastKnownIP ?? "no IP")")
        }
        out.append(Cluster(header: HiveCell(id: "h-ec2", title: "EC2", detail: String(instances.count), kind: .header, module: "ec2-manager"),
                           members: capped(eCells, cap: 10, module: "ec2-manager", prefix: "e")))

        // Repositories.
        let rlist = repos.manager.repos
        let rCells = rlist.map { HiveCell(id: "r-\($0.id)", title: $0.name, kind: .item, module: "repositories", tip: $0.origin) }
        out.append(Cluster(header: HiveCell(id: "h-repo", title: "REPOS", detail: String(rlist.count), kind: .header, module: "repositories"),
                           members: capped(rCells, cap: 6, module: "repositories", prefix: "r")))

        // This Mac.
        var mac: [HiveCell] = []
        if let m = monitor.history.last {
            let memHigh = m.memoryPressure >= 2 || m.memoryUsagePercent >= 80
            mac.append(HiveCell(id: "m-cpu", title: "CPU", detail: "\(Int(m.cpuUsagePercent))%", kind: m.cpuUsagePercent >= 85 ? .warn : .running, module: "resource-monitor"))
            mac.append(HiveCell(id: "m-mem", title: "Memory", detail: "\(Int(m.memoryUsagePercent))%", kind: memHigh ? .warn : .item, module: "resource-monitor",
                                tip: String(format: "%.1f of %.1f GB", m.memoryUsedGB, m.memoryTotalGB)))
            mac.append(HiveCell(id: "m-swap", title: "Swap", detail: String(format: "%.1f GB", m.swapUsedGB), kind: m.swapUsedGB >= 2 ? .warn : .item, module: "resource-monitor"))
            mac.append(HiveCell(id: "m-disk", title: "Disk", detail: String(format: "%.0f GB free", m.diskFreeGB), kind: m.diskFreeGB < 20 ? .warn : .item, module: "storage-manager"))
        }
        out.append(Cluster(header: HiveCell(id: "h-mac", title: "THIS MAC", kind: .header, module: "resource-monitor"), members: mac))
        return out
    }
}

// MARK: - Cells

private struct Hexagon: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        var p = Path()
        p.move(to: CGPoint(x: w / 2, y: 0))
        p.addLine(to: CGPoint(x: w, y: h * 0.25))
        p.addLine(to: CGPoint(x: w, y: h * 0.75))
        p.addLine(to: CGPoint(x: w / 2, y: h))
        p.addLine(to: CGPoint(x: 0, y: h * 0.75))
        p.addLine(to: CGPoint(x: 0, y: h * 0.25))
        p.closeSubpath()
        return p.offsetBy(dx: rect.minX, dy: rect.minY)
    }
}

private struct HiveCellView: View {
    let cell: HiveCell
    let radius: CGFloat
    let open: () -> Void
    @State private var hover = false
    @State private var lit = false

    var body: some View {
        ZStack {
            Hexagon().fill(cell.kind.edge)
            Hexagon().fill(cell.kind.fill).padding(2)
            if cell.kind != .empty {
                VStack(spacing: 3) {
                    Text(cell.title)
                        .font(.system(size: max(9, radius * 0.2), weight: cell.kind == .header ? .bold : .medium))
                        .tracking(cell.kind == .header ? 0.8 : 0)
                        .foregroundColor(cell.kind == .off ? .secondary : .primary)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                    if !cell.detail.isEmpty {
                        Text(verbatim: cell.detail)
                            .font(.system(size: max(8, radius * 0.16)).monospacedDigit())
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                }
                .padding(.horizontal, radius * 0.25)
            }
        }
        .opacity(cell.kind.pulses ? (lit ? 1 : 0.6) : 1)
        .scaleEffect(hover && cell.module != nil ? 1.06 : 1)
        .animation(.easeOut(duration: 0.12), value: hover)
        .contentShape(Hexagon())
        .onHover { hover = $0 }
        .onTapGesture(perform: open)
        .pointerStyle(cell.module == nil ? nil : .link)
        .tip(cell.kind == .empty ? nil : (cell.tip ?? cell.title))
        .onAppear {
            guard cell.kind.pulses else { return }
            withAnimation(.easeInOut(duration: cell.kind == .warn ? 1.6 : 2.4).repeatForever(autoreverses: true)) { lit = true }
        }
    }
}

private struct HiveCenterCell: View {
    let size: CGFloat
    @State private var glow = false

    var body: some View {
        ZStack {
            Hexagon().fill(Color.blue)
            Hexagon().fill(Color(red: 0.09, green: 0.2, blue: 0.35)).padding(3)
            VStack(spacing: 6) {
                Image("DevDashLogo").resizable().aspectRatio(contentMode: .fit).frame(width: size * 0.5, height: size * 0.5)
                Text("DEVDASH").font(.system(size: max(8, size * 0.15), weight: .bold)).tracking(1.6).foregroundColor(Color(red: 0.81, green: 0.89, blue: 1))
            }
        }
        .shadow(color: Color.blue.opacity(glow ? 0.9 : 0.4), radius: glow ? 22 : 10)
        .onAppear { withAnimation(.easeInOut(duration: 3).repeatForever(autoreverses: true)) { glow = true } }
    }
}
