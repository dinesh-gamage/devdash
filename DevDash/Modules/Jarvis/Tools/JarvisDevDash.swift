//
//  JarvisDevDash.swift
//  DevDash
//
//  What Jarvis can do inside DevDash. Adapted from Bee (branch bumblebee).
//  Read only, run at once: status of services, containers, VMs, stacks and tunnels; system load; EC2 IPs and health.
//  Changes, only after a yes: start, stop, restart (service, container, VM, tunnel, stack); a Route 53 update.
//  Never touched: credentials, AWS Vault, databases, deletes, cleanups. Never read: env vars, commands, logs.
//

import AppKit

/// One thing Jarvis can name.
struct JarvisTarget: Equatable {
    enum Kind: String { case service, container, vm, tunnel, stack, ec2Group, ec2Instance, dnsRecord }
    let kind: Kind
    let name: String
    let id: String
    var parentID: UUID? = nil      // EC2 group for instances and tunnels, hosted zone for DNS records

    var label: String {
        switch kind {
        case .service: "service"
        case .container: "container"
        case .vm: "VM"
        case .tunnel: "tunnel"
        case .stack: "stack"
        case .ec2Group: "server group"
        case .ec2Instance: "server"
        case .dnsRecord: "DNS record"
        }
    }
}

@MainActor
enum JarvisDevDash {
    static let pages: [String: String] = [
        "services": "service-manager", "stacks": "service-manager", "ec2": "ec2-manager", "servers": "ec2-manager",
        "dns": "route53-manager", "route 53": "route53-manager", "docker": "docker-manager", "containers": "docker-manager",
        "vms": "vm-manager", "resources": "resource-monitor", "system": "resource-monitor", "storage": "storage-manager",
        "repositories": "repositories", "jarvis": "jarvis", "settings": "settings",
    ]

    // MARK: Names

    static func targets() -> [JarvisTarget] {
        var t: [JarvisTarget] = []
        t += ServiceManagerState.shared.manager.servicesList.map { .init(kind: .service, name: $0.name, id: $0.id.uuidString) }
        t += StackManager.shared.stacks.map { .init(kind: .stack, name: $0.name, id: $0.id.uuidString) }
        t += DockerManagerState.shared.manager.containersList.map { .init(kind: .container, name: $0.name, id: $0.id.uuidString) }
        t += VMManagerState.shared.manager.vms.map { .init(kind: .vm, name: $0.name, id: $0.id) }
        for g in EC2ManagerState.shared.manager.groups {
            t.append(.init(kind: .ec2Group, name: g.name, id: g.id.uuidString))
            t += g.instances.map { .init(kind: .ec2Instance, name: "\(g.name) \($0.name)", id: $0.id.uuidString, parentID: g.id) }
            t += g.tunnels.map { .init(kind: .tunnel, name: $0.name, id: $0.id.uuidString, parentID: g.id) }
        }
        for z in Route53ManagerState.shared.manager.zones {
            t += z.records.map { .init(kind: .dnsRecord, name: $0.name, id: $0.id.uuidString, parentID: z.id) }
        }
        return t
    }

    static func normalize(_ s: String) -> String {
        String(s.lowercased().map { $0.isLetter || $0.isNumber || $0 == "'" ? $0 : " " }).split(separator: " ").joined(separator: " ")
    }

    nonisolated static func match_normalize(_ s: String) -> String {
        String(s.lowercased().map { $0.isLetter || $0.isNumber || $0 == "'" ? $0 : " " }).split(separator: " ").joined(separator: " ")
    }

    /// Exact name first, then every spoken word found at the start of a word in the name.
    nonisolated static func match(_ spoken: String, in names: [String]) -> [Int] {
        func norm(_ s: String) -> String {
            String(s.lowercased().map { $0.isLetter || $0.isNumber || $0 == "'" ? $0 : " " }).split(separator: " ").joined(separator: " ")
        }
        let s = norm(spoken)
        guard !s.isEmpty else { return [] }
        let n = names.map(norm)
        let exact = n.indices.filter { n[$0] == s }
        if !exact.isEmpty { return exact }
        let skip: Set<String> = ["the", "my", "server", "servers", "service", "services", "instance", "stack", "container",
                                 "vm", "tunnel", "record"]
        let words = s.split(separator: " ").map(String.init).filter { !skip.contains($0) }
        guard !words.isEmpty else { return [] }
        return n.indices.filter { i in words.allSatisfy { w in n[i].split(separator: " ").contains { $0.hasPrefix(w) } } }
    }

    /// The one target a spoken name means, or why not (spoken back by the model).
    static func resolve(_ spoken: String, kinds: Set<JarvisTarget.Kind>) -> Result<JarvisTarget, JarvisError> {
        let all = targets().filter { kinds.contains($0.kind) }
        var hits = match(spoken, in: all.map(\.name)).map { all[$0] }
        // A server group beats its own servers when both match.
        if let g = hits.first(where: { $0.kind == .ec2Group }) {
            hits.removeAll { $0.kind == .ec2Instance && $0.parentID?.uuidString == g.id }
        }
        switch hits.count {
        case 1: return .success(hits[0])
        case 0:
            let names = all.prefix(12).map(\.name).joined(separator: ", ")
            return .failure(JarvisError("Nothing called \(spoken) in DevDash. Known: \(names)."))
        default:
            return .failure(JarvisError("\(spoken) matches \(hits.prefix(5).map { "\($0.name) (\($0.label))" }.joined(separator: ", ")). Ask which one."))
        }
    }

    // MARK: Read

    /// What is running in DevDash. Services are the individual processes; a stack is only a named group of
    /// services (and container engines) started and stopped together. `kind`: all, services, stacks, containers,
    /// vms, tunnels, ec2, dns. `runningOnly` drops what is stopped.
    static func status(kind: String = "all", runningOnly: Bool = false) -> [String: Any] {
        let services = ServiceManagerState.shared.manager.servicesList
        let containers = DockerManagerState.shared.manager.containersList
        let vms = VMManagerState.shared.manager.vms
        let stacks = StackManager.shared
        let ec2 = EC2ManagerState.shared.manager
        let want = kind.lowercased()
        func include(_ k: String) -> Bool { want.isEmpty || want == "all" || want == k || want == k.dropLast() + "" }

        // Which stacks each service is in.
        var inStacks: [UUID: [String]] = [:]
        for st in stacks.stacks {
            for m in st.members { if case .service(let id) = m { inStacks[id, default: []].append(st.name) } }
        }
        func state(_ s: ServiceInfo) -> (String, Bool) {
            if s.isRunning { return ("running", true) }
            if s.isExternallyManaged { return ("running outside DevDash", true) }
            if s.hasPortConflict { return ("port in use by something else", false) }
            return ("stopped", false)
        }
        var out: [String: Any] = [
            "about": "Services are individual processes. A stack is only a named group of services and container engines started together; it is not a service.",
        ]
        if include("services") {
            out["services"] = services.compactMap { s -> String? in
                let (text, up) = state(s)
                if runningOnly && !up { return nil }
                let groups = inStacks[s.id].map { " (in stack \($0.joined(separator: ", ")))" } ?? ""
                return "\(s.name): \(text)\(groups)"
            }
        }
        if include("stacks") {
            out["stacks"] = stacks.stacks.compactMap { st -> String? in
                let svc = st.members.compactMap { m -> (String, Bool)? in
                    if case .service = m { return (stacks.name(of: m), stacks.isRunning(m)) } else { return nil }
                }
                let engines = st.members.compactMap { m -> String? in
                    if case .engine = m { return "engine \(stacks.name(of: m)) \(stacks.isRunning(m) ? "running" : "stopped")" } else { return nil }
                }
                let up = svc.filter(\.1).count
                if runningOnly && up == 0 { return nil }
                let running = svc.filter(\.1).map(\.0)
                return "\(st.name): services \(up) of \(svc.count) running" + (running.isEmpty ? "" : " (\(running.joined(separator: ", ")))")
                    + (engines.isEmpty ? "" : "; " + engines.joined(separator: ", "))
            }
        }
        if include("containers") {
            out["containers"] = containers.compactMap { c in
                runningOnly && c.status != .running ? nil : "\(c.name): \(c.status.rawValue)"
            }
        }
        if include("vms") { out["vms"] = vms.compactMap { runningOnly && !$0.isRunning ? nil : "\($0.name): \($0.status)" } }
        if include("tunnels") {
            out["tunnels"] = ec2.groups.flatMap { g in g.tunnels.compactMap { t -> String? in
                let up = ec2.getTunnelRuntime(tunnelId: t.id)?.isConnected == true
                return runningOnly && !up ? nil : "\(t.name): \(up ? "up" : "down")"
            } }
        }
        if include("ec2") && !runningOnly {
            out["ec2"] = ec2.groups.flatMap { g in g.instances.map { "\(g.name) \($0.name): \($0.lastKnownIP ?? "no IP yet")" } }
        }
        if include("dns") && !runningOnly {
            out["dns"] = Route53ManagerState.shared.manager.zones.flatMap { z in z.records.map { "\($0.name) → \($0.lastKnownIP ?? "unknown")" } }
        }
        return out
    }

    static func systemLoad() async -> [String: Any] {
        let monitor = ResourceMonitorState.shared.monitor
        var started = false
        if monitor.currentMetrics == nil { monitor.startMonitoring(); started = true; try? await Task.sleep(for: .seconds(2)) }
        defer { if started { monitor.stopMonitoring() } }
        guard let m = monitor.currentMetrics else { return ["error": "System numbers are not available."] }
        let top = monitor.getTopProcesses(sortBy: .cpu, limit: 3).map { String(format: "%@ %.0f%%", $0.name, $0.cpuPercent) }
        return [
            "cpu": String(format: "%.0f%%", m.cpuUsagePercent),
            "memory": String(format: "%.1f of %.0f GB", m.memoryUsedGB, m.memoryTotalGB),
            "diskFree": String(format: "%.0f GB", m.diskFreeGB),
            "topCPU": top,
        ]
    }

    /// The servers a spoken name means: a whole group, or one server.
    private static func instances(_ spoken: String) -> Result<[(InstanceGroup, EC2Instance)], JarvisError> {
        resolve(spoken, kinds: [.ec2Group, .ec2Instance]).flatMap { t in
            let gid = t.kind == .ec2Group ? UUID(uuidString: t.id) : t.parentID
            guard let g = EC2ManagerState.shared.manager.groups.first(where: { $0.id == gid }) else {
                return .failure(JarvisError("That server group is gone."))
            }
            let list = t.kind == .ec2Group ? g.instances : g.instances.filter { $0.id.uuidString == t.id }
            return .success(list.map { (g, $0) })
        }
    }

    static func ec2IP(_ spoken: String) async -> [String: Any] {
        switch instances(spoken) {
        case .failure(let e): return ["error": e.text]
        case .success(let list):
            var out: [String] = []
            for (g, i) in list {
                let r = await EC2ManagerState.shared.manager.refreshPublicIP(group: g, instance: i)
                out.append("\(i.name): \(r.ip ?? "no IP (\(r.error ?? "stopped?"))")")
            }
            return ["ok": true, "ips": out]
        }
    }

    static func ec2Health(_ spoken: String) async -> [String: Any] {
        switch instances(spoken) {
        case .failure(let e): return ["error": e.text]
        case .success(let list):
            let ec2 = EC2ManagerState.shared.manager
            var out: [String] = []
            for (g, i) in list {
                let status = await withCheckedContinuation { c in ec2.checkInstanceHealth(group: g, instance: i) { c.resume(returning: $0) } }
                out.append(healthSummary(i.name, status: status, diag: ec2.instanceDiagnostics[i.id]))
            }
            return ["ok": true, "health": out]
        }
    }

    static func healthSummary(_ name: String, status: [String: Any]?, diag: HealthDiagnostics?) -> String {
        var parts: [String] = []
        if let s = (status?["InstanceStatuses"] as? [[String: Any]])?.first {
            let state = (s["InstanceState"] as? [String: Any])?["Name"] as? String ?? "unknown"
            let sys = (s["SystemStatus"] as? [String: Any])?["Status"] as? String
            let ins = (s["InstanceStatus"] as? [String: Any])?["Status"] as? String
            let ok = [sys, ins].compactMap { $0 }.allSatisfy { $0 == "ok" }
            parts.append(state + (ok ? ", checks ok" : ", checks \(sys ?? "?")/\(ins ?? "?")"))
        } else {
            parts.append("status unavailable")
        }
        if let d = diag {
            if let m = d.memFraction { parts.append(String(format: "memory %.0f%%", m * 100)) }
            if let worst = d.disks.max(by: { $0.fraction < $1.fraction }) {
                parts.append(String(format: "disk %@ %.0f%%", worst.mount, worst.fraction * 100))
            }
            let now = d.findings.filter { !$0.past }.map(\.title)
            if !now.isEmpty { parts.append("problems: " + now.prefix(3).joined(separator: ", ")) }
            if d.sshError != nil { parts.append("SSH failed") }
        }
        return "\(name): " + parts.joined(separator: ", ")
    }

    static func openPage(_ spoken: String) -> [String: Any] {
        let key = normalize(spoken)
        guard let id = pages[key] ?? pages.first(where: { key.contains($0.key) })?.value else {
            return ["error": "No DevDash page called \(spoken). Pages: \(pages.keys.sorted().joined(separator: ", "))."]
        }
        UserDefaults.standard.set(id, forKey: "layout.selectedModuleId")
        NSApp.activate(ignoringOtherApps: true)
        NSApp.windows.first { !($0 is NSPanel) && $0.canBecomeMain }?.makeKeyAndOrderFront(nil)
        return ["ok": true, "opened": spoken]
    }

    // MARK: Changes (each returns a plan; the plan runs only after a yes)

    enum Op: String { case start, stop, restart }

    static func planControl(_ opText: String, _ spoken: String) -> Result<JarvisPlan, JarvisError> {
        guard let op = Op(rawValue: opText.lowercased()) else { return .failure(JarvisError("Action must be start, stop or restart.")) }
        return resolve(spoken, kinds: [.service, .container, .vm, .tunnel, .stack]).map { t in
            JarvisPlan(question: "\(op.rawValue.capitalized) the \(t.label) \(t.name)?") { await control(op, t) }
        }
    }

    private static func control(_ op: Op, _ t: JarvisTarget) async -> [String: Any] {
        switch t.kind {
        case .service:
            guard let id = UUID(uuidString: t.id), let r = ServiceManagerState.shared.manager.getRuntime(id: id) else { return ["error": "Service not found."] }
            switch op { case .start: r.start(); case .stop: r.stop(); case .restart: r.restart() }
        case .container:
            guard let id = UUID(uuidString: t.id), let r = DockerManagerState.shared.manager.getRuntime(id: id) else { return ["error": "Container not found."] }
            switch op { case .start: r.start(); case .stop: r.stop(); case .restart: r.restart() }
        case .vm:
            let m = VMManagerState.shared.manager
            guard let vm = m.vms.first(where: { $0.id == t.id }) else { return ["error": "VM not found."] }
            switch op {
            case .start: await m.start(vm)
            case .stop: await m.stop(vm)
            case .restart: await m.stop(vm); await m.start(vm)
            }
        case .tunnel:
            let ec2 = EC2ManagerState.shared.manager
            guard let g = ec2.groups.first(where: { $0.id == t.parentID }),
                  let tun = g.tunnels.first(where: { $0.id.uuidString == t.id }) else { return ["error": "Tunnel not found."] }
            if op != .start { ec2.stopTunnel(tunnelId: tun.id) }
            if op != .stop { ec2.startTunnel(tunnel: tun, group: g) }
        case .stack:
            guard let id = UUID(uuidString: t.id) else { return ["error": "Stack not found."] }
            switch op {
            case .start: await StackManager.shared.up(id)
            case .stop: await StackManager.shared.down(id, reason: "Jarvis")
            case .restart: await StackManager.shared.restart(id)
            }
        default:
            return ["error": "Jarvis can't \(op.rawValue) a \(t.label)."]
        }
        return ["ok": true, "done": "\(op.rawValue) \(t.label) \(t.name)"]
    }

    /// Point a DNS record at its linked EC2 server's current IP. Reads both first; the change runs after a yes.
    static func planDNSUpdate(_ spoken: String) async -> Result<JarvisPlan, JarvisError> {
        let r53 = Route53ManagerState.shared.manager
        switch resolve(spoken, kinds: [.dnsRecord]) {
        case .failure(let e): return .failure(e)
        case .success(let t):
            guard let zone = r53.zones.first(where: { $0.id == t.parentID }),
                  let record = zone.records.first(where: { $0.id.uuidString == t.id }) else { return .failure(JarvisError("Record not found.")) }
            guard record.link != nil else {
                return .failure(JarvisError("\(record.name) has no linked EC2 server. Set the IP on the DNS page."))
            }
            guard let change = await r53.prepareChangeFromEC2(zone: zone, record: record) else {
                return .failure(JarvisError("No change made. Either \(record.name) already points at the server, or DevDash could not read it. DevDash shows the reason."))
            }
            return .success(JarvisPlan(question: "Point \(record.name) from \(change.oldIP) to \(change.newIP)?") {
                await r53.apply(change)
                let now = r53.zones.first { $0.id == zone.id }?.records.first { $0.id == record.id }
                if let err = now?.error { return ["error": err] }
                return ["ok": true, "done": "\(record.name) → \(change.newIP). Live in about a minute."]
            })
        }
    }
}

struct JarvisError: Error {
    let text: String
    init(_ text: String) { self.text = text }
}

/// A change waiting for the user's yes.
struct JarvisPlan {
    let question: String
    let perform: @MainActor () async -> [String: Any]
}
