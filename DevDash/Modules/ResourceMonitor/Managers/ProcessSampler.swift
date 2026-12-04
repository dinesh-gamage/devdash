//
//  ProcessSampler.swift
//  DevDash
//
//  One reading of every process: memory (the "Memory" Activity Monitor shows), CPU, disk I/O and threads.
//  CPU and disk are rates, so they come from the difference with the previous reading.
//  Also sorts processes into: apps you opened (with their helpers), background processes you started,
//  DevDash's own, and macOS's (never offered for quitting).
//

import AppKit
import Darwin

struct ProcRow: Identifiable, Hashable, Sendable {
    let id: Int32
    let ppid: Int32
    let uid: uid_t
    let name: String
    let path: String
    let memMB: Double
    let cpu: Double          // percent of one core; over 100 means several cores
    let diskMBps: Double     // read + write
    let threads: Int
}

/// Reads processes. Keeps the previous reading for rates. Safe to call from a background task.
final class ProcessSampler: @unchecked Sendable {
    private var prev: [Int32: (cpuNs: UInt64, disk: UInt64, t: Double)] = [:]
    private let lock = NSLock()

    private static let timebase: mach_timebase_info_data_t = {
        var i = mach_timebase_info_data_t(); mach_timebase_info(&i); return i
    }()

    func sample() -> [ProcRow] {
        lock.lock(); defer { lock.unlock() }
        var pids = [pid_t](repeating: 0, count: 4096)
        let n = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        let now = Date().timeIntervalSince1970
        var next: [Int32: (UInt64, UInt64, Double)] = [:]
        var out: [ProcRow] = []
        out.reserveCapacity(n)

        for pid in pids.prefix(max(0, n)) where pid > 0 {
            var bsd = proc_bsdinfo()
            let bsdSize = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, bsdSize) == bsdSize else { continue }

            var buf = [CChar](repeating: 0, count: 4096)
            let path = proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 ? String(cString: buf) : ""
            let comm = withUnsafeBytes(of: bsd.pbi_name) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
            let name = path.isEmpty ? comm : (path as NSString).lastPathComponent

            var memMB = 0.0, cpuNs: UInt64 = 0, disk: UInt64 = 0, threads = 0
            var ru = rusage_info_v4()
            let ok = withUnsafeMutablePointer(to: &ru) { p in
                p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
            } == 0
            if ok {
                memMB = Double(ru.ri_phys_footprint) / 1_048_576
                cpuNs = (ru.ri_user_time + ru.ri_system_time) * UInt64(Self.timebase.numer) / UInt64(Self.timebase.denom)
                disk = ru.ri_diskio_bytesread + ru.ri_diskio_byteswritten
            }
            var task = proc_taskinfo()
            let taskSize = Int32(MemoryLayout<proc_taskinfo>.size)
            if proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, taskSize) == taskSize {
                threads = Int(task.pti_threadnum)
                if !ok {
                    memMB = Double(task.pti_resident_size) / 1_048_576
                    cpuNs = (task.pti_total_user + task.pti_total_system) * UInt64(Self.timebase.numer) / UInt64(Self.timebase.denom)
                }
            }

            var cpu = 0.0, diskRate = 0.0
            if let p = prev[pid], now > p.t {
                let dt = now - p.t
                cpu = Double(cpuNs &- min(cpuNs, p.cpuNs)) / 1e9 / dt * 100
                diskRate = Double(disk &- min(disk, p.disk)) / 1_048_576 / dt
            }
            next[pid] = (cpuNs, disk, now)
            out.append(ProcRow(id: pid, ppid: Int32(bsd.pbi_ppid), uid: bsd.pbi_uid, name: name, path: path,
                               memMB: memMB, cpu: cpu, diskMBps: diskRate, threads: threads))
        }
        prev = next.mapValues { (cpuNs: $0.0, disk: $0.1, t: $0.2) }
        return out
    }
}

// MARK: - Sorting processes into kinds

/// An app you opened, with every helper process it runs (Chrome's renderers, VS Code's language servers…).
struct AppGroup: Identifiable, Hashable {
    let id: Int32                 // the app's own pid
    let name: String
    let bundlePath: String
    let pids: [Int32]
    let memMB: Double
    let cpu: Double
}

enum ProcessKinds {
    /// macOS needs these; quitting them logs you out, freezes the screen or comes straight back.
    static let critical: Set<String> = [
        "kernel_task", "launchd", "WindowServer", "loginwindow", "Dock", "Finder", "SystemUIServer", "ControlCenter",
        "NotificationCenter", "coreaudiod", "cfprefsd", "distnoted", "UserEventAgent", "mds", "mds_stores", "mdworker",
        "mdworker_shared", "Spotlight", "WallpaperAgent", "universalaccessd", "TextInputMenuAgent", "sharingd",
        "bluetoothd", "airportd", "coreservicesd", "trustd", "secd", "securityd", "opendirectoryd", "powerd",
        "logd", "syslogd", "configd", "watchdogd", "AirPlayUIAgent", "corespotlightd", "lsd", "pboard",
    ]

    static let systemPrefixes = ["/System/", "/usr/", "/sbin/", "/bin/", "/Library/Apple/", "/private/",
                                 "/Library/PrivilegedHelperTools/", "/Library/Application Support/"]

    static func isSystem(_ p: ProcRow) -> Bool {
        p.uid != getuid() || p.path.isEmpty || critical.contains(p.name)
            || systemPrefixes.contains { p.path.hasPrefix($0) }
    }

    /// Yours and not part of macOS. DevDash itself is left out.
    static func canStop(_ p: ProcRow) -> Bool {
        !isSystem(p) && p.id != ProcessInfo.processInfo.processIdentifier
    }

    /// DevDash and everything it started (those are managed in Service Manager).
    static func devdashFamily(_ rows: [ProcRow]) -> Set<Int32> {
        descendants(of: ProcessInfo.processInfo.processIdentifier, in: children(rows))
    }

    static func children(_ rows: [ProcRow]) -> [Int32: [Int32]] {
        Dictionary(grouping: rows, by: \.ppid).mapValues { $0.map(\.id) }
    }

    static func descendants(of root: Int32, in kids: [Int32: [Int32]]) -> Set<Int32> {
        var out: Set<Int32> = [root], stack = [root]
        while let p = stack.popLast() {
            for c in kids[p] ?? [] where out.insert(c).inserted { stack.append(c) }
        }
        return out
    }

    /// Apps in the Dock (regular apps), each with its helpers: child processes and anything run from inside its bundle.
    @MainActor
    static func apps(_ rows: [ProcRow]) -> [AppGroup] {
        let byPID = Dictionary(rows.map { ($0.id, $0) }) { a, _ in a }
        let kids = children(rows)
        let own = ProcessInfo.processInfo.processIdentifier
        var claimed = Set<Int32>()
        var out: [AppGroup] = []
        let running = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != own }
        for app in running {
            let bundle = app.bundleURL?.path ?? ""
            guard !bundle.hasPrefix("/System/"), app.localizedName != "Finder" else { continue }
            var set = descendants(of: app.processIdentifier, in: kids)
            if !bundle.isEmpty { for r in rows where r.path.hasPrefix(bundle + "/") { set.insert(r.id) } }
            set.subtract(claimed)
            claimed.formUnion(set)
            let members = set.compactMap { byPID[$0] }
            out.append(AppGroup(id: app.processIdentifier, name: app.localizedName ?? (bundle as NSString).lastPathComponent,
                                bundlePath: bundle, pids: members.map(\.id),
                                memMB: members.reduce(0) { $0 + $1.memMB }, cpu: members.reduce(0) { $0 + $1.cpu }))
        }
        return out.sorted { $0.memMB > $1.memMB }
    }

    /// Your own background processes: not macOS, not an app (or its helpers), not DevDash's. Small ones are left out.
    static func background(_ rows: [ProcRow], apps: [AppGroup], minMB: Double = 30) -> [ProcRow] {
        let inApps = Set(apps.flatMap(\.pids))
        let dd = devdashFamily(rows)
        return rows.filter { !inApps.contains($0.id) && !dd.contains($0.id) && !isSystem($0) && $0.memMB >= minMB }
            .sorted { $0.memMB > $1.memMB }
    }

    /// A readable name: some tools run as a bare version number ("2.1.335").
    static func displayName(_ p: ProcRow) -> String {
        if p.path.contains("/claude/versions/") { return "Claude Code" }
        if p.name.first?.isNumber == true, p.name.allSatisfy({ $0.isNumber || $0 == "." }) {
            let parts = p.path.split(separator: "/")
            if parts.count >= 3 { return String(parts[parts.count - 3]).capitalized }
        }
        return p.name
    }

    /// A word of warning for processes whose stop has side effects.
    static func warning(_ p: ProcRow) -> String? {
        if p.path.contains("/claude/versions/") { return "A Claude Code session. Stopping it ends that session." }
        let n = p.name.lowercased()
        if ["limactl", "colima", "qemu-system-aarch64", "qemu-system-x86_64", "vfkit", "com.docker.backend", "docker"]
            .contains(where: { n.hasPrefix($0) }) { return "Runs Docker. Stopping it stops every container." }
        if n.hasPrefix("ollama") { return "Local AI models. Stopping it unloads them." }
        if n.hasPrefix("postgres") || n.hasPrefix("mongod") || n.hasPrefix("redis-server") || n.hasPrefix("mysqld") {
            return "A database. Stop it from Service Manager instead, so it shuts down cleanly."
        }
        return nil
    }
}

// MARK: - Formatting

enum MonitorFormat {
    static func mem(_ mb: Double) -> String {
        mb >= 1024 ? String(format: "%.1f GB", mb / 1024) : String(format: "%.0f MB", mb)
    }
    static func rate(_ mbps: Double) -> String {
        if mbps >= 1 { return String(format: "%.1f MB/s", mbps) }
        let kb = mbps * 1024
        return kb >= 1 ? String(format: "%.0f KB/s", kb) : "0 KB/s"
    }
    static func bytes(_ b: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(b), countStyle: .file)
    }
    static func cpu(_ p: Double) -> String { String(format: p >= 10 ? "%.0f%%" : "%.1f%%", p) }
}
