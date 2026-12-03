//
//  StackManager.swift
//  DevDash
//
//  Stacks: start members in order and wait for each, stop in reverse. A member still used by another running
//  stack is left running. An engine (Colima) stops when the last stack using it stops and no container is left,
//  so its memory goes back to macOS.
//  Idle auto-stop: one 5-minute timer, alive only while a stack with an idle time is up. This is the second
//  allowed timer after the Resource Monitor's (see CLAUDE.md).
//

import Foundation
import Combine
import UserNotifications

@MainActor
final class StackManager: ObservableObject {
    static let shared = StackManager()

    @Published private(set) var stacks: [Stack] = []
    @Published private(set) var infos: [StackInfo] = []
    /// Pinned stacks only. Set only when it changes, so the menu bar panel doesn't redraw for nothing.
    @Published private(set) var pinnedInfos: [StackInfo] = []

    /// Stacks brought up by DevDash and not stopped since. Kept across launches.
    private var upIDs: Set<UUID> = []
    private var lastActive: [UUID: Date] = [:]
    private var working: [UUID: String] = [:]
    private var idleTimer: Timer?
    private var cancellables = Set<AnyCancellable>()
    private weak var toastQueue: ToastQueue?
    private weak var alertQueue: AlertQueue?

    private static let stacksKey = "stacks"
    private static let upKey = "stacks.up"
    private static let tick: TimeInterval = 300

    private var services: ServiceManager { ServiceManagerState.shared.manager }
    private var docker: DockerManagerState { DockerManagerState.shared }

    private init() {}

    /// Called once by ServiceManagerState, which owns the toast and alert queues.
    func attach(toastQueue: ToastQueue, alertQueue: AlertQueue) {
        guard self.toastQueue == nil else { return }
        self.toastQueue = toastQueue
        self.alertQueue = alertQueue
        stacks = StorageManager.shared.load(forKey: Self.stacksKey) ?? []
        upIDs = Set((UserDefaults.standard.stringArray(forKey: Self.upKey) ?? []).compactMap(UUID.init))
        let now = Date()
        for id in upIDs { lastActive[id] = now }   // after a relaunch, count from now
        services.$servicesList.receive(on: RunLoop.main).sink { [weak self] _ in self?.refresh() }.store(in: &cancellables)
        docker.$engineInfo.receive(on: RunLoop.main).sink { [weak self] _ in self?.refresh() }.store(in: &cancellables)
        refresh()
        updateIdleTimer()
        Task { await checkEngines() }
    }

    /// Engine status is only read on demand. Stacks need it for their status.
    func checkEngines() async {
        let used = Set(stacks.flatMap(\.members).compactMap { m -> ContainerEngine? in
            if case .engine(let raw) = m { return ContainerEngine(rawValue: raw) } else { return nil }
        })
        for e in used { await docker.engineRuntime(e).checkStatus() }
    }

    // MARK: CRUD

    func stack(_ id: UUID) -> Stack? { stacks.first { $0.id == id } }
    func stack(named name: String) -> Stack? { stacks.first { $0.name.caseInsensitiveCompare(name) == .orderedSame } }

    func upsert(_ stack: Stack) {
        if let i = stacks.firstIndex(where: { $0.id == stack.id }) { stacks[i] = stack } else { stacks.append(stack) }
        save()
        toastQueue?.enqueue(message: "'\(stack.name)' saved")
    }

    func delete(_ id: UUID) {
        stacks.removeAll { $0.id == id }
        upIDs.remove(id)
        save()
    }

    func setPinned(_ id: UUID, _ pinned: Bool) {
        guard let i = stacks.firstIndex(where: { $0.id == id }) else { return }
        stacks[i].pinned = pinned ? true : nil
        save()
    }

    private func save() {
        StorageManager.shared.save(stacks, forKey: Self.stacksKey)
        UserDefaults.standard.set(upIDs.map(\.uuidString), forKey: Self.upKey)
        refresh()
        updateIdleTimer()
    }

    // MARK: Status

    func isRunning(_ m: StackMember) -> Bool {
        switch m {
        case .service(let id): services.servicesList.first { $0.id == id }?.isRunning == true
        case .engine(let raw): ContainerEngine(rawValue: raw).map { docker.isRunning($0) } ?? false
        }
    }

    func name(of m: StackMember) -> String {
        switch m {
        case .service(let id): services.servicesList.first { $0.id == id }?.name ?? "Missing service"
        case .engine(let raw): ContainerEngine(rawValue: raw)?.hostName ?? raw
        }
    }

    private func refresh() {
        let new = stacks.map { s -> StackInfo in
            let running = s.members.filter(isRunning).count
            let status: StackStatus = working[s.id].map { .working($0) }
                ?? (s.members.isEmpty || running == 0 ? .down : running == s.members.count ? .up : .partial)
            let stopsAt = (s.idleMinutes != nil && upIDs.contains(s.id))
                ? lastActive[s.id].map { $0.addingTimeInterval(TimeInterval(s.idleMinutes! * 60)) } : nil
            return StackInfo(id: s.id, name: s.name, status: status, running: running, total: s.members.count,
                             isPinned: s.pinned == true, idleMinutes: s.idleMinutes, stopsAt: stopsAt)
        }
        if new != infos { infos = new }
        let pinned = new.filter(\.isPinned)
        if pinned != pinnedInfos { pinnedInfos = pinned }
    }

    // MARK: Up / down

    func up(_ id: UUID) async {
        guard let stack = stack(id), working[id] == nil else { return }
        setWorking(id, "Starting…")
        defer { setWorking(id, nil) }
        await checkEngines()
        for m in stack.members where !isRunning(m) {
            setWorking(id, "Starting \(name(of: m))…")
            guard await start(m) else {
                alertQueue?.enqueue(title: "\(stack.name) didn't start",
                                    message: "\(name(of: m)) did not start. Open it in Service Manager for its logs. Members after it were not started.")
                return
            }
        }
        upIDs.insert(id)
        lastActive[id] = Date()
        save()
        toastQueue?.enqueue(message: "'\(stack.name)' is up")
    }

    func down(_ id: UUID, reason: String? = nil) async {
        guard let stack = stack(id), working[id] == nil else { return }
        setWorking(id, "Stopping…")
        defer { setWorking(id, nil) }
        upIDs.remove(id)
        save()
        let shared = Set(stacks.filter { upIDs.contains($0.id) }.flatMap(\.members))
        var engines: [ContainerEngine] = []
        for m in stack.members.reversed() where !shared.contains(m) {
            switch m {
            case .engine(let raw): if let e = ContainerEngine(rawValue: raw) { engines.append(e) }
            case .service:
                guard isRunning(m) else { continue }
                setWorking(id, "Stopping \(name(of: m))…")
                await stop(m)
            }
        }
        if stack.stopEngineWhenEmpty {
            for e in engines where docker.isRunning(e) {
                if await containersRunning(on: e) {
                    toastQueue?.enqueue(message: "\(e.hostName) left running: containers outside this stack still run")
                    continue
                }
                setWorking(id, "Stopping \(e.hostName)…")
                docker.engineRuntime(e).stop()
                await waitFor(seconds: 60) { !self.docker.isRunning(e) && self.docker.engineRuntime(e).processingAction == nil }
            }
        }
        toastQueue?.enqueue(message: reason ?? "'\(stack.name)' stopped")
    }

    func restart(_ id: UUID) async {
        await down(id)
        await up(id)
    }

    private func setWorking(_ id: UUID, _ text: String?) {
        working[id] = text
        refresh()
    }

    /// Starts one member and waits until it runs. A one-shot command (e.g. start-dbs) counts once its check passes.
    private func start(_ m: StackMember) async -> Bool {
        switch m {
        case .service(let sid):
            guard let rt = services.getRuntime(id: sid) else { return false }
            rt.start()
            return await waitFor(seconds: 240) {
                if rt.isRunning { return true }
                // Gave up: nothing starting, no process of ours alive, check says stopped.
                return rt.processingAction == nil && !rt.hasLiveProcess && rt.startFailed
            } && rt.isRunning
        case .engine(let raw):
            guard let e = ContainerEngine(rawValue: raw) else { return false }
            await docker.engineRuntime(e).checkStatus()
            if docker.isRunning(e) { return true }
            docker.engineRuntime(e).start()
            return await waitFor(seconds: 180) {
                self.docker.engineRuntime(e).processingAction == nil && self.docker.engineRuntime(e).isRunning
            }
        }
    }

    private func stop(_ m: StackMember) async {
        guard case .service(let sid) = m, let rt = services.getRuntime(id: sid) else { return }
        rt.stop()
        await waitFor(seconds: 60) { !rt.isRunning && rt.processingAction == nil }
    }

    /// Polls `done` every 0.5 s during a start/stop, up to `seconds`. Returns whether it became true.
    @discardableResult
    private func waitFor(seconds: Double, _ done: @escaping () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if done() { return true }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        return done()
    }

    private func containersRunning(on e: ContainerEngine) async -> Bool {
        guard e == .docker else { return true }   // ponytail: only Colima/docker is counted; Apple engine is never auto-stopped
        let env = await Task.detached { ProcessEnvironment.shared.getEnvironment() }.value
        let r = await ShellCommand.run("docker", ["ps", "-q"], env: env)
        return r.exitCode != 0 || !r.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: Idle

    /// Something used a service on `port` (e.g. a DB Explorer query on 1433). Stacks with that service stay up.
    func noteActivity(port: Int) {
        let ids = Set(services.servicesList.filter { $0.port == port }.map(\.id))
        for s in stacks where upIDs.contains(s.id) && s.members.contains(where: { if case .service(let id) = $0 { ids.contains(id) } else { false } }) {
            lastActive[s.id] = Date()
        }
        refresh()
    }

    private func updateIdleTimer() {
        let needed = stacks.contains { upIDs.contains($0.id) && $0.idleMinutes != nil }
        if needed, idleTimer == nil {
            idleTimer = Timer.scheduledTimer(withTimeInterval: Self.tick, repeats: true) { _ in
                Task { @MainActor in await StackManager.shared.checkIdle() }
            }
            idleTimer?.tolerance = 30
        } else if !needed {
            idleTimer?.invalidate()
            idleTimer = nil
        }
    }

    private func checkIdle() async {
        for s in stacks where upIDs.contains(s.id) && working[s.id] == nil {
            guard let minutes = s.idleMinutes else { continue }
            let since = lastActive[s.id] ?? .distantPast
            guard Date().timeIntervalSince(since) >= TimeInterval(minutes * 60) else { continue }
            if await isActive(s, minutes: minutes) {
                lastActive[s.id] = Date()
                continue
            }
            await down(s.id, reason: "'\(s.name)' was idle for \(minutes) min and was stopped")
            notify("\(s.name) stopped", "Idle for \(minutes) min. Start it again from DevDash or with: devdash stack \(s.name) up")
        }
        refresh()
    }

    /// Runs the stack's activity script. Exit 0 = in use. No script = idle once the time is up.
    private func isActive(_ s: Stack, minutes: Int) async -> Bool {
        guard let name = s.activityScript, let script = ScriptLibrary.shared.script(named: name) else { return false }
        var env = await Task.detached { ProcessEnvironment.shared.getEnvironment() }.value
        env["DEVDASH_SCRIPTS"] = ScriptLibrary.folderURL.path
        env["DEVDASH_IDLE_MIN"] = String(minutes)
        env["DEVDASH_STACK"] = s.name
        let r = await ShellCommand.run("/bin/bash", [script.url.path], env: env)
        return r.exitCode == 0
    }

    private func notify(_ title: String, _ body: String) {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }
}
