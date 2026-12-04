//
//  DBDependencies.swift
//  DevDash
//
//  A connection can depend on a DevDash service, container or stack (for example the SQL Server container). When it
//  is not running, the explorer offers to start it, waits until the server's port answers, then connects. Like the
//  VPN link in Repositories.
//

import Foundation
import Network

@MainActor
enum DBDependencies {
    struct Option: Identifiable, Hashable {
        let dep: DBDependency
        let title: String
        let detail: String
        var id: String { title + detail }
    }

    /// Everything a connection can depend on, for the picker.
    static func options() -> [Option] {
        let services = ServiceManagerState.shared.manager.servicesList.map {
            Option(dep: .service($0.id), title: $0.name, detail: "Service")
        }
        let containers = DockerManagerState.shared.manager.containersList.map {
            Option(dep: .container($0.id), title: $0.name, detail: "Container")
        }
        let stacks = StackManager.shared.stacks.map { Option(dep: .stack($0.id), title: $0.name, detail: "Stack") }
        return services + containers + stacks
    }

    static func name(_ d: DBDependency) -> String {
        switch d {
        case .service(let id): ServiceManagerState.shared.manager.servicesList.first { $0.id == id }?.name ?? "Missing service"
        case .container(let id): DockerManagerState.shared.manager.containersList.first { $0.id == id }?.name ?? "Missing container"
        case .stack(let id): StackManager.shared.stack(id)?.name ?? "Missing stack"
        }
    }

    static func kind(_ d: DBDependency) -> String {
        switch d { case .service: "service"; case .container: "container"; case .stack: "stack" }
    }

    static func isRunning(_ d: DBDependency) -> Bool {
        switch d {
        case .service(let id):
            guard let s = ServiceManagerState.shared.manager.servicesList.first(where: { $0.id == id }) else { return false }
            return s.isRunning || s.isExternallyManaged
        case .container(let id):
            // An unknown status is not "stopped": callers then check the server's port instead.
            return DockerManagerState.shared.manager.containersList.first { $0.id == id }?.status == .running
        case .stack(let id):
            guard let st = StackManager.shared.stack(id) else { return false }
            return st.members.allSatisfy { StackManager.shared.isRunning($0) }
        }
    }

    /// Re-checks the real state (container or service status), so a stale list never says "stopped".
    static func refresh(_ d: DBDependency) async {
        switch d {
        case .service(let id): await ServiceManagerState.shared.manager.getRuntime(id: id)?.checkStatus()
        case .container: await DockerManagerState.shared.manager.refreshContainersList()
        case .stack:
            await DockerManagerState.shared.manager.refreshContainersList()
            ServiceManagerState.shared.manager.checkAllServices()
        }
    }

    /// True when the server's port answers, or the dependency runs (checked live, not from a saved list). A
    /// running container whose server is still starting counts as ready: connecting then says what is wrong,
    /// instead of offering to start something that already runs.
    static func ready(_ d: DBDependency, host: String, port: Int) async -> Bool {
        if await portOpen(host: host, port: port) { return true }
        await refresh(d)
        return isRunning(d)
    }

    static func start(_ d: DBDependency) async {
        switch d {
        case .service(let id): ServiceManagerState.shared.manager.getRuntime(id: id)?.start()
        case .container(let id): DockerManagerState.shared.manager.getRuntime(id: id)?.start()
        case .stack(let id): await StackManager.shared.up(id)
        }
    }

    /// Starts the dependency, then waits up to `timeout` seconds for host:port to accept a connection.
    static func startAndWait(_ d: DBDependency, host: String, port: Int, timeout: Double = 90) async -> Bool {
        await start(d)
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if await portOpen(host: host, port: port) { return true }
            try? await Task.sleep(for: .seconds(1.5))
        }
        return false
    }

    /// True when a TCP connection to host:port opens within 2 seconds.
    nonisolated static func portOpen(host: String, port: Int) async -> Bool {
        guard let p = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { return false }
        final class Once: @unchecked Sendable {
            let lock = NSLock(); var done = false
            func take() -> Bool { lock.withLock { if done { return false }; done = true; return true } }
        }
        return await withCheckedContinuation { cont in
            let conn = NWConnection(host: NWEndpoint.Host(host), port: p, using: .tcp)
            let once = Once()
            func finish(_ ok: Bool) { if once.take() { conn.cancel(); cont.resume(returning: ok) } }
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(true)
                case .failed, .cancelled: finish(false)
                case .waiting: finish(false)
                default: break
                }
            }
            conn.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { finish(false) }
        }
    }
}
