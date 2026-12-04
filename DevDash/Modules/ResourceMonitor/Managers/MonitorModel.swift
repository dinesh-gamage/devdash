//
//  MonitorModel.swift
//  DevDash
//
//  State for the Resource Monitor pages: which page is open, the latest process reading (every 3 s while the
//  module is on screen), the apps and background processes that can be quit, and quitting them.
//

import AppKit
import Combine
import Darwin
import SwiftUI

enum MonitorSection: String, CaseIterable, Identifiable, Hashable {
    case overview, cpu, memory, system, devdash
    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: "Overview"; case .cpu: "CPU"; case .memory: "Memory"; case .system: "System"; case .devdash: "DevDash"
        }
    }

    var icon: String {
        switch self {
        case .overview: "hexagon"; case .cpu: "cpu"; case .memory: "memorychip"
        case .system: "network"; case .devdash: "hexagon"
        }
    }

    var color: Color {
        switch self {
        case .overview: .orange; case .cpu: .blue; case .memory: .purple; case .system: .teal; case .devdash: .cyan
        }
    }
}

/// What slides in over a page: the clean-up list or every process.
enum MonitorOverlay: Equatable { case cleanup, processes }

enum ProcSort: String, CaseIterable, Identifiable {
    case memory = "Memory", cpu = "CPU", disk = "Disk", threads = "Threads", name = "Name"
    var id: String { rawValue }
}

@MainActor
final class MonitorModel: ObservableObject {
    static let shared = MonitorModel()

    @Published var section: MonitorSection = .overview
    @Published var processSort: ProcSort = .memory
    @Published var overlay: MonitorOverlay?
    @Published private(set) var rows: [ProcRow] = []
    @Published private(set) var apps: [AppGroup] = []
    @Published private(set) var background: [ProcRow] = []
    /// The process whose details are open on the right, on any page.
    @Published var selectedPID: Int32?
    @Published var message: String?

    /// Load of each CPU core, 0–100. Read when the shared monitor takes its reading (only while the Overview shows).
    @Published private(set) var cores: [Double] = []
    /// DevDash and what it started: total CPU and memory, one point per process reading (last 100).
    @Published private(set) var devdashHistory: [(cpu: Double, memMB: Double)] = []
    private var prevTicks: [[UInt32]] = []

    /// Performance and efficiency core counts (Apple silicon).
    static let coreKinds: (performance: Int, efficiency: Int) = {
        func n(_ k: String) -> Int { var v: Int32 = 0; var s = MemoryLayout<Int32>.size; return sysctlbyname(k, &v, &s, nil, 0) == 0 ? Int(v) : 0 }
        return (n("hw.perflevel0.logicalcpu"), n("hw.perflevel1.logicalcpu"))
    }()

    /// Per-core load from the kernel's tick counters, against the previous call. Costs microseconds.
    func readCores() {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount) == KERN_SUCCESS,
              let info else { return }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride)) }
        let states = Int(CPU_STATE_MAX)
        let ticks: [[UInt32]] = (0..<Int(count)).map { i in (0..<states).map { UInt32(bitPattern: info[i * states + $0]) } }
        if prevTicks.count == ticks.count {
            cores = zip(ticks, prevTicks).map { now, old in
                let d = (0..<states).map { Double(now[$0] &- old[$0]) }
                let total = d.reduce(0, +)
                return total > 0 ? (total - d[Int(CPU_STATE_IDLE)]) / total * 100 : 0
            }
        } else {
            cores = Array(repeating: 0, count: ticks.count)
        }
        prevTicks = ticks
    }

    private let sampler = ProcessSampler()
    private var timer: Timer?
    private var users = 0

    var metrics: SystemMetricsMonitor { ResourceMonitorState.shared.monitor }

    func start() {
        users += 1
        guard timer == nil else { return }
        metrics.startMonitoring()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in
            Task { @MainActor in MonitorModel.shared.refresh() }
        }
    }

    func stop() {
        users = max(0, users - 1)
        guard users == 0 else { return }
        timer?.invalidate(); timer = nil
        metrics.stopMonitoring()
    }

    func refresh() {
        let sampler = self.sampler
        Task.detached(priority: .utility) {
            let rows = sampler.sample()
            await MainActor.run {
                let apps = ProcessKinds.apps(rows)
                self.rows = rows
                self.apps = apps
                self.background = ProcessKinds.background(rows, apps: apps)
                let dd = ProcessKinds.devdashFamily(rows)
                let mine = rows.filter { dd.contains($0.id) }
                self.devdashHistory.append((mine.reduce(0) { $0 + $1.cpu }, mine.reduce(0) { $0 + $1.memMB }))
                if self.devdashHistory.count > 100 { self.devdashHistory.removeFirst(self.devdashHistory.count - 100) }
            }
        }
    }

    func row(_ pid: Int32) -> ProcRow? { rows.first { $0.id == pid } }
    func app(_ pid: Int32) -> AppGroup? { apps.first { $0.id == pid } }

    /// The app a process belongs to, if any.
    func owningApp(_ pid: Int32) -> AppGroup? { apps.first { $0.pids.contains(pid) } }

    /// Who uses the most: each app counted with its helpers, everything else one by one.
    struct Consumer: Identifiable { let id: Int32; let name: String; let cpu: Double; let memMB: Double; let isApp: Bool }

    func consumers() -> [Consumer] {
        let inApps = Set(apps.flatMap(\.pids))
        return apps.map { Consumer(id: $0.id, name: $0.name, cpu: $0.cpu, memMB: $0.memMB, isApp: true) }
            + rows.filter { !inApps.contains($0.id) }
                .map { Consumer(id: $0.id, name: ProcessKinds.displayName($0), cpu: $0.cpu, memMB: $0.memMB, isApp: false) }
    }

    func top(by key: KeyPath<ProcRow, Double>, _ n: Int) -> [ProcRow] {
        Array(rows.sorted { $0[keyPath: key] > $1[keyPath: key] }.prefix(n))
    }

    // MARK: Quitting

    /// Asks an app to quit, like Cmd-Q: it can save work or ask first. Force skips that.
    func quit(app pid: Int32, force: Bool) {
        guard let a = NSRunningApplication(processIdentifier: pid) else { return }
        let name = a.localizedName ?? "App"
        _ = force ? a.forceTerminate() : a.terminate()
        message = force ? "Force quit \(name)." : "Asked \(name) to quit."
        after()
    }

    /// SIGTERM lets a process clean up; SIGKILL stops it at once. Only for processes that are yours.
    func stop(process pid: Int32, force: Bool) {
        guard let r = row(pid), ProcessKinds.canStop(r) else {
            message = "Not stopped: macOS needs that process."
            return
        }
        let rc = Darwin.kill(pid, force ? SIGKILL : SIGTERM)
        message = rc == 0 ? "\(force ? "Force stopped" : "Stopped") \(r.name)." : "Could not stop \(r.name): \(String(cString: strerror(errno)))"
        after()
    }

    private func after() {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5)); refresh()
            try? await Task.sleep(for: .seconds(3)); refresh()
        }
    }
}
