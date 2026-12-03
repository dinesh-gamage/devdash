//
//  ControlServer.swift
//  DevDash
//
//  The `devdash` command line tool talks to the running app over a Unix socket:
//  ~/Library/Application Support/DevDash/control.sock (0600, same user only).
//
//  Protocol: the client sends one JSON line {"args": ["stack", "iviva", "up"], "cwd": "..."}.
//  The app answers with JSON lines {"out": "..."} / {"err": "..."} and ends with {"exit": N}.
//

import Foundation
import Darwin

final class ControlServer: @unchecked Sendable {
    static let shared = ControlServer()

    static let socketURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("DevDash/control.sock")

    private var listenFD: Int32 = -1
    private var source: DispatchSourceRead?
    private let queue = DispatchQueue(label: "devdash.control.accept")

    private init() {}

    func start() {
        guard listenFD < 0 else { return }
        let path = Self.socketURL.path
        try? FileManager.default.createDirectory(at: Self.socketURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        unlink(path)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { close(fd); return }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            buf.copyBytes(from: bytes)
            buf[bytes.count] = 0
        }
        // Created owner-only: no other user can even connect.
        let oldMask = umask(0o177)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        umask(oldMask)
        guard bound == 0, listen(fd, 16) == 0 else { close(fd); return }
        chmod(path, 0o600)
        listenFD = fd

        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        src.setEventHandler { [weak self] in self?.acceptOne() }
        src.resume()
        source = src
    }

    func stop() {
        source?.cancel()
        source = nil
        if listenFD >= 0 { close(listenFD) }
        listenFD = -1
        unlink(Self.socketURL.path)
    }

    private func acceptOne() {
        let client = accept(listenFD, nil, nil)
        guard client >= 0 else { return }
        var on: Int32 = 1
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))

        // Same user only (the socket mode already enforces this; this is a second check).
        var uid: uid_t = 0, gid: gid_t = 0
        guard getpeereid(client, &uid, &gid) == 0, uid == getuid() else { close(client); return }
        var pid: pid_t = 0
        var len = socklen_t(MemoryLayout<pid_t>.size)
        getsockopt(client, SOL_LOCAL, LOCAL_PEERPID, &pid, &len)

        Thread.detachNewThread { Self.serve(client, peerPID: pid) }
    }

    private static func serve(_ fd: Int32, peerPID: pid_t) {
        let conn = ControlConnection(fd: fd)
        guard let line = conn.readLine(max: 1 << 20),
              let req = try? JSONDecoder().decode(ControlRequest.self, from: Data(line.utf8)) else {
            conn.send(["err": "Bad request.\n"]); conn.finish(2); return
        }
        let caller = CallerInfo.find(from: peerPID)
        Task { @MainActor in
            let code = await ControlCommands.run(req, caller: caller, conn: conn)
            conn.finish(code)
        }
    }
}

struct ControlRequest: Decodable {
    let args: [String]
    let cwd: String?
}

/// One client. Writes are serialized; a closed client just drops output.
final class ControlConnection: @unchecked Sendable {
    private let fd: Int32
    private let lock = NSLock()
    private var closed = false

    init(fd: Int32) { self.fd = fd }

    func readLine(max: Int) -> String? {
        var data = Data()
        var byte: UInt8 = 0
        while data.count < max {
            let n = read(fd, &byte, 1)
            if n <= 0 { break }
            if byte == 10 { break }
            data.append(byte)
        }
        return data.isEmpty ? nil : String(data: data, encoding: .utf8)
    }

    func out(_ s: String) { send(["out": s]) }
    func err(_ s: String) { send(["err": s]) }

    func send(_ obj: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: obj) else { return }
        data.append(10)
        lock.lock(); defer { lock.unlock() }
        guard !closed else { return }
        data.withUnsafeBytes { buf in
            var off = 0
            while off < buf.count {
                let n = write(fd, buf.baseAddress! + off, buf.count - off)
                if n <= 0 { closed = true; return }
                off += n
            }
        }
    }

    func finish(_ code: Int32) {
        send(["exit": Int(code)])
        lock.lock(); defer { lock.unlock() }
        if !closed { close(fd) }
        closed = true
    }
}

// MARK: - Caller

/// Who is asking: the nearest ancestor of the CLI process that is not a shell or wrapper
/// (e.g. `claude`, `lio`, `iTerm2`). Identified by pid + start time so a reused pid is a different caller.
struct CallerInfo: Hashable {
    let pid: pid_t
    let start: Int
    let name: String
    /// Process names from the CLI up to the caller, e.g. "devdash ← zsh ← claude".
    let chain: String
    /// The caller is DevDash itself (a script or service it started).
    var isDevDash: Bool { pid == getpid() }

    var key: String { "\(pid):\(start)" }

    private static let passThrough: Set<String> = [
        "devdash", "zsh", "bash", "sh", "fish", "dash", "login", "sudo", "env", "xargs", "timeout", "time", "nohup", "script",
    ]

    static func find(from pid: pid_t) -> CallerInfo {
        var names: [String] = []
        var cur = pid
        for _ in 0..<32 {
            guard cur > 1, let info = procInfo(cur) else { break }
            names.append(info.name)
            if cur == getpid() || !passThrough.contains(info.name.lowercased()) {
                return CallerInfo(pid: cur, start: info.start, name: info.name, chain: names.joined(separator: " ← "))
            }
            cur = info.ppid
        }
        let info = procInfo(pid)
        return CallerInfo(pid: pid, start: info?.start ?? 0, name: info?.name ?? "unknown", chain: names.joined(separator: " ← "))
    }

    private static func procInfo(_ pid: pid_t) -> (name: String, ppid: pid_t, start: Int)? {
        var kp = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &kp, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let name: String
        if proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 {
            name = URL(fileURLWithPath: String(cString: buf)).lastPathComponent
        } else {
            name = withUnsafeBytes(of: kp.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        }
        let tv = kp.kp_proc.p_starttime
        return (name, kp.kp_eproc.e_ppid, Int(tv.tv_sec) * 1_000_000 + Int(tv.tv_usec))
    }
}
