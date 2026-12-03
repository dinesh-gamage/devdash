//
//  ControlCommands.swift
//  DevDash
//
//  The commands of the `devdash` CLI, run inside the app. Exit codes:
//  0 ok, 1 failed, 2 usage, 3 DevDash locked, 4 denied, 5 not found.
//

import Foundation

@MainActor
enum ControlCommands {
    static let usage = """
    devdash — control DevDash from the terminal

      devdash status [--json]                       stacks and services
      devdash stack list
      devdash stack <name> up|down|restart|status
      devdash service list
      devdash service <name> start|stop|restart|status
      devdash service <name> logs [-n LINES]
      devdash script list
      devdash script run <name> [args…]             runs in DevDash, output streams here
      devdash secret get <title> [--project P] [--field F]
      devdash secret env <service|script|repo>      prints export lines for its variables

    Names ignore case, spaces, - and _. Secrets need Touch ID once per program per secret (1 hour).

    """

    static func run(_ req: ControlRequest, caller: CallerInfo, conn: ControlConnection) async -> Int32 {
        let a = req.args
        let code: Int32
        switch a.first {
        case nil, "help", "-h", "--help": conn.out(usage); code = 0
        case "status": code = status(json: a.contains("--json"), conn)
        case "stack": code = await stack(Array(a.dropFirst()), conn)
        case "service": code = await service(Array(a.dropFirst()), conn)
        case "script": code = await script(Array(a.dropFirst()), caller: caller, conn)
        case "secret": code = await secret(Array(a.dropFirst()), caller: caller, conn)
        default: conn.err("Unknown command '\(a[0])'.\n\n" + usage); code = 2
        }
        SecretConsent.shared.record(caller: caller, args: a, result: code == 0 ? "ok" : "exit \(code)")
        return code
    }

    // MARK: Helpers

    private static func norm(_ s: String) -> String {
        s.lowercased().filter { !" -_".contains($0) }
    }

    private static var services: ServiceManager { ServiceManagerState.shared.manager }

    private static func findService(_ name: String) -> ServiceInfo? {
        services.servicesList.first { norm($0.name) == norm(name) }
    }

    private static func findStack(_ name: String) -> Stack? {
        StackManager.shared.stacks.first { norm($0.name) == norm(name) }
    }

    private static func findScript(_ name: String) -> LibraryScript? {
        ScriptLibrary.shared.all.first { norm($0.name) == norm(name) }
    }

    private static func waitFor(_ seconds: Double, _ done: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if done() { return true }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        return done()
    }

    private static func pad(_ s: String, _ n: Int) -> String { s.count >= n ? s + " " : s + String(repeating: " ", count: n - s.count) }

    // MARK: status

    private static func status(json: Bool, _ conn: ControlConnection) -> Int32 {
        let stacks = StackManager.shared.infos
        let svcs = services.servicesList
        if json {
            let obj: [String: Any] = [
                "stacks": stacks.map { ["name": $0.name, "status": $0.status.label, "running": $0.running, "total": $0.total] },
                "services": svcs.map { s -> [String: Any] in
                    var d: [String: Any] = ["name": s.name, "running": s.isRunning]
                    if let p = s.port { d["port"] = p }
                    return d
                },
            ]
            let data = (try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])) ?? Data()
            conn.out(String(decoding: data, as: UTF8.self) + "\n")
            return 0
        }
        var out = "STACKS\n"
        for s in stacks { out += "  \(pad(s.name, 16))\(pad(s.status.label, 16))\(s.running)/\(s.total)\n" }
        out += "\nSERVICES\n"
        for s in svcs { out += "  \(pad(s.name, 26))\(pad(s.isRunning ? "running" : "stopped", 10))\(s.port.map { ":\($0)" } ?? "")\n" }
        conn.out(out)
        return 0
    }

    // MARK: stack

    private static func stack(_ a: [String], _ conn: ControlConnection) async -> Int32 {
        let mgr = StackManager.shared
        if a.first == "list" || a.isEmpty {
            for s in mgr.infos { conn.out("\(pad(s.name, 16))\(s.status.label) \(s.running)/\(s.total)\n") }
            return 0
        }
        guard let st = findStack(a[0]) else { conn.err("No stack '\(a[0])'. Try: devdash stack list\n"); return 5 }
        func line() -> String {
            guard let i = mgr.infos.first(where: { $0.id == st.id }) else { return "" }
            var s = "\(st.name): \(i.status.label) (\(i.running)/\(i.total))\n"
            for m in st.members { s += "  \(mgr.isRunning(m) ? "●" : "○") \(mgr.name(of: m))\n" }
            return s
        }
        switch a.count > 1 ? a[1] : "status" {
        case "status":
            conn.out(line())
            return 0
        case "up", "start":
            conn.out("Starting \(st.name)…\n")
            await mgr.up(st.id)
            conn.out(line())
            return mgr.infos.first { $0.id == st.id }?.status == .up ? 0 : 1
        case "down", "stop":
            conn.out("Stopping \(st.name)…\n")
            await mgr.down(st.id)
            conn.out(line())
            return 0
        case "restart":
            conn.out("Restarting \(st.name)…\n")
            await mgr.restart(st.id)
            conn.out(line())
            return mgr.infos.first { $0.id == st.id }?.status == .up ? 0 : 1
        default:
            conn.err("Use: devdash stack <name> up|down|restart|status\n")
            return 2
        }
    }

    // MARK: service

    private static func service(_ a: [String], _ conn: ControlConnection) async -> Int32 {
        if a.first == "list" || a.isEmpty {
            for s in services.servicesList { conn.out("\(pad(s.name, 26))\(s.isRunning ? "running" : "stopped")\n") }
            return 0
        }
        guard let info = findService(a[0]), let rt = services.getRuntime(id: info.id) else {
            conn.err("No service '\(a[0])'. Try: devdash service list\n"); return 5
        }
        let state = { "\(rt.config.name): \(rt.isRunning ? "running" : "stopped")\n" }
        switch a.count > 1 ? a[1] : "status" {
        case "status":
            await rt.checkStatus()
            conn.out(state())
            return rt.isRunning ? 0 : 1
        case "start":
            if rt.isRunning { conn.out(state()); return 0 }
            rt.start()
            _ = await waitFor(240) { rt.isRunning || (rt.processingAction == nil && !rt.hasLiveProcess && rt.startFailed) }
            conn.out(state())
            return rt.isRunning ? 0 : 1
        case "stop":
            rt.stop()
            _ = await waitFor(60) { !rt.isRunning && rt.processingAction == nil }
            conn.out(state())
            return rt.isRunning ? 1 : 0
        case "restart":
            rt.restart()
            _ = await waitFor(240) { rt.processingAction == nil }
            conn.out(state())
            return rt.isRunning ? 0 : 1
        case "logs":
            var n = 100
            if let i = a.firstIndex(of: "-n"), i + 1 < a.count, let v = Int(a[i + 1]) { n = v }
            let lines = rt.logs.split(separator: "\n", omittingEmptySubsequences: false).suffix(n)
            conn.out(lines.joined(separator: "\n") + "\n")
            return 0
        default:
            conn.err("Use: devdash service <name> start|stop|restart|status|logs\n")
            return 2
        }
    }

    // MARK: script

    private static func script(_ a: [String], caller: CallerInfo, _ conn: ControlConnection) async -> Int32 {
        let lib = ScriptLibrary.shared
        lib.reload()
        if a.first == "list" || a.isEmpty {
            for s in lib.all {
                let d = lib.meta(for: s).description
                conn.out(pad(s.name, 24) + d + "\n")
            }
            return 0
        }
        guard a[0] == "run", a.count > 1 else { conn.err("Use: devdash script run <name> [args…]\n"); return 2 }
        guard let s = findScript(a[1]) else { conn.err("No script '\(a[1])'. Try: devdash script list\n"); return 5 }
        // A script with secret variables could print them, so it needs the same consent as reading them.
        let refs = Array(lib.meta(for: s).secretEnv.values)
        if !refs.isEmpty {
            switch await SecretConsent.shared.request(refs, caller: caller, purpose: "script \(s.name)") {
            case .allowed: break
            case .locked: conn.err(SecretResolver.Failure.locked.localizedDescription + "\n"); return 3
            case .denied: conn.err("Denied.\n"); return 4
            }
        }
        let run = ScriptRun(script: s, args: Array(a.dropFirst(2)))
        return await withCheckedContinuation { (cont: CheckedContinuation<Int32, Never>) in
            run.onOutput = { conn.out($0) }
            run.onExit = { code in
                _ = run   // keep the run alive until it ends
                cont.resume(returning: code)
            }
            run.start()
        }
    }

    // MARK: secret

    private static func secret(_ a: [String], caller: CallerInfo, _ conn: ControlConnection) async -> Int32 {
        switch a.first {
        case "get":
            guard a.count > 1 else { conn.err("Use: devdash secret get <title> [--project P] [--field F]\n"); return 2 }
            var project: String?, field = "password"
            if let i = a.firstIndex(of: "--project"), i + 1 < a.count { project = a[i + 1] }
            if let i = a.firstIndex(of: "--field"), i + 1 < a.count { field = a[i + 1] }
            let ref = SecretRef(title: a[1], project: project, field: field)
            return await reveal([ref], caller: caller, purpose: "secret get", conn) { conn.out($0[0] + "\n") }
        case "env":
            guard a.count > 1 else { conn.err("Use: devdash secret env <service-or-script>\n"); return 2 }
            let env: SecretEnv
            if let info = findService(a[1]), let rt = services.getRuntime(id: info.id) {
                var e = rt.config.secretEnv ?? [:]
                if let path = rt.config.script?.path, let s = ScriptLibrary.shared.script(at: path) {
                    e.merge(ScriptLibrary.shared.meta(for: s).secretEnv) { cur, _ in cur }
                }
                env = e
            } else if let s = findScript(a[1]) {
                env = ScriptLibrary.shared.meta(for: s).secretEnv
            } else if let r = RepositoriesState.shared.manager.repos.first(where: { norm($0.name) == norm(a[1]) }) {
                // Plain repository variables need no approval.
                for k in r.env.keys.sorted() { conn.out("export \(k)='\(r.env[k]!.replacingOccurrences(of: "'", with: "'\\''"))'\n") }
                env = r.secretEnv
            } else {
                conn.err("No service, script or repository '\(a[1])'.\n"); return 5
            }
            let names = env.keys.sorted()
            if names.isEmpty { return 0 }
            return await reveal(names.map { env[$0]! }, caller: caller, purpose: "secret env \(a[1])", conn) { values in
                for (n, v) in zip(names, values) { conn.out("export \(n)='\(v.replacingOccurrences(of: "'", with: "'\\''"))'\n") }
            }
        default:
            conn.err("Use: devdash secret get|env …\n")
            return 2
        }
    }

    private static func reveal(_ refs: [SecretRef], caller: CallerInfo, purpose: String, _ conn: ControlConnection,
                               _ emit: ([String]) -> Void) async -> Int32 {
        switch await SecretConsent.shared.request(refs, caller: caller, purpose: purpose) {
        case .locked: conn.err(SecretResolver.Failure.locked.localizedDescription + "\n"); return 3
        case .denied: conn.err("Denied.\n"); return 4
        case .allowed: break
        }
        do {
            emit(try refs.map(SecretResolver.value))
            return 0
        } catch {
            conn.err(error.localizedDescription + "\n")
            return 5
        }
    }
}
