//
//  HealthDiagnostics.swift
//  DevDash
//
//  Explains a failed health check: reads the instance's console log (works even when it is unreachable)
//  and, when SSH is set up and the host answers, its live memory, disk and load.
//

import Foundation

struct HealthDiagnostics {
    struct Finding: Identifiable {
        let id = UUID()
        var title: String      // e.g. "Ran out of memory"
        let evidence: String   // the log line that shows it
        var severe: Bool
        var kernelTime: Double? = nil   // seconds since boot, from the "[  123.456]" prefix
        var note: String? = nil         // e.g. "7 days ago · disk has space now"
        var past = false                // happened before, not a problem now
    }
    struct Disk: Identifiable {
        var id: String { mount }
        let mount: String
        let totalBytes: Int64
        let usedBytes: Int64
        var inodeFraction: Double? = nil   // share of file slots used; a disk can be "full" with bytes free
        var fraction: Double { totalBytes > 0 ? Double(usedBytes) / Double(totalBytes) : 0 }
    }

    struct Volume: Identifiable {
        var id: String { device }
        let device: String
        let sizeGB: Int
        let type: String
    }

    var findings: [Finding] = []
    var volumes: [Volume] = []      // EBS disks from AWS: size only, free space needs SSH
    var rootUsedPercent: Double?    // from the CloudWatch agent, when installed; works while SSH is down
    var consoleTail = ""
    var consoleError: String?

    // Live numbers over SSH. All nil when SSH is not set up or the host does not answer.
    var memTotal: Int64?
    var memUsed: Int64?
    var swapTotal: Int64?
    var swapUsed: Int64?
    var disks: [Disk] = []
    var load1: Double?
    var cpus: Int?
    var uptime: String?
    var uptimeSeconds: Double?
    var topMemory: [(name: String, percent: Double)] = []
    var sshError: String?

    var memFraction: Double? { memTotal.flatMap { t in memUsed.map { t > 0 ? Double($0) / Double(t) : 0 } } }

    // MARK: Console log

    /// Known failure signs in a Linux boot/kernel log. The last match of each kind is kept.
    static let patterns: [(title: String, regex: String, severe: Bool)] = [
        ("Ran out of memory", #"out of memory|oom-kill|oom_reaper|killed process"#, true),
        ("Disk is full", #"no space left on device"#, true),
        ("Kernel panic", #"kernel panic"#, true),
        ("Filesystem error", #"ext4-fs error|xfs.*(error|corrupt)|i/o error|remounting filesystem read-only|read-only file system"#, true),
        ("Booted into emergency mode", #"emergency mode|you are in emergency mode|give root password for maintenance"#, true),
        ("CPU stuck", #"soft lockup|hard lockup|rcu_sched self-detected stall"#, true),
        ("Process hung", #"blocked for more than \d+ seconds"#, false),
        ("Network failed to start", #"failed to start.*(network|netplan|systemd-networkd)|no network interfaces"#, true),
        ("cloud-init failed", #"cloud-init.*(failed|error)"#, false),
        ("Service failed to start", #"failed to start "#, false),
    ]

    static func findings(inConsole text: String) -> [Finding] {
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        return patterns.compactMap { p in
            guard let re = try? NSRegularExpression(pattern: p.regex, options: .caseInsensitive),
                  let line = lines.last(where: { re.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil })
            else { return nil }
            return Finding(title: p.title, evidence: line.trimmingCharacters(in: .whitespaces), severe: p.severe,
                           kernelTime: kernelTime(line))
        }
    }

    /// "[7925081.331992] ..." → 7925081.33
    static func kernelTime(_ line: String) -> Double? {
        guard let r = line.range(of: #"^\s*\[\s*\d+\.\d+\]"#, options: .regularExpression) else { return nil }
        return Double(line[r].filter { $0.isNumber || $0 == "." })
    }

    // MARK: Live stats over SSH

    /// Prints tagged lines, so parsing doesn't depend on the distro's column layout.
    static let remoteScript = """
    export LC_ALL=C; free -b | awk 'NR==2{print "mem",$2,$3} NR==3{print "swap",$2,$3}'; \
    timeout 5 df -lkP -x tmpfs -x devtmpfs -x squashfs -x overlay -x efivarfs 2>/dev/null | awk 'NR>1{print "disk",$6,$2,$3}'; \
    timeout 5 df -liP -x tmpfs -x devtmpfs -x squashfs -x overlay -x efivarfs 2>/dev/null | awk 'NR>1 && $2>0{print "inode",$6,$2,$3}'; \
    echo "boot $(cut -d' ' -f1 /proc/uptime)"; \
    echo "load $(cut -d' ' -f1 /proc/loadavg) $(nproc)"; \
    echo "up $(uptime -p 2>/dev/null)"; \
    ps -eo comm,%mem --sort=-%mem | awk 'NR>1 && NR<=6{print "top",$2,$1}'; \
    dmesg 2>/dev/null | grep -iE 'out of memory|killed process|no space left' | tail -3 | sed 's/^/log /'
    """

    mutating func parseRemote(_ out: String) {
        var logLines: [String] = []
        for line in out.split(whereSeparator: \.isNewline) {
            let f = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard let tag = f.first else { continue }
            switch tag {
            case "mem" where f.count >= 3: memTotal = Int64(f[1]); memUsed = Int64(f[2])
            case "swap" where f.count >= 3: swapTotal = Int64(f[1]); swapUsed = Int64(f[2])
            case "disk" where f.count >= 4:
                if let t = Int64(f[2]), let u = Int64(f[3]), t > 0 { disks.append(Disk(mount: f[1], totalBytes: t * 1024, usedBytes: u * 1024)) }
            case "load" where f.count >= 3: load1 = Double(f[1]); cpus = Int(f[2])
            case "inode" where f.count >= 4:
                if let t = Double(f[2]), let u = Double(f[3]), t > 0, let i = disks.firstIndex(where: { $0.mount == f[1] }) {
                    disks[i].inodeFraction = u / t
                }
            case "boot" where f.count >= 2: uptimeSeconds = Double(f[1])
            case "up": uptime = f.dropFirst().joined(separator: " ").replacingOccurrences(of: "up ", with: "")
            case "top" where f.count >= 3: if let p = Double(f[1]) { topMemory.append((f[2], p)) }
            case "log": logLines.append(f.dropFirst().joined(separator: " "))
            default: break
            }
        }
        // Problems seen live, added to what the console log showed.
        if let m = memFraction, m > 0.9, !findings.contains(where: { $0.title == "Ran out of memory" }) {
            findings.append(Finding(title: "Memory almost full", evidence: String(format: "%.0f%% of memory in use", m * 100), severe: m > 0.97))
        }
        for d in disks where (d.inodeFraction ?? 0) > 0.9 {
            findings.append(Finding(title: "Disk out of file slots: \(d.mount)",
                                    evidence: String(format: "%.0f%% of inodes used, so no new files even with space free", d.inodeFraction! * 100),
                                    severe: d.inodeFraction! > 0.97))
        }
        for d in disks where d.fraction > 0.9 {
            findings.append(Finding(title: "Disk almost full: \(d.mount)", evidence: String(format: "%.0f%% used", d.fraction * 100), severe: d.fraction > 0.97))
        }
        if let l = load1, let c = cpus, c > 0, l > Double(c) * 2 {
            findings.append(Finding(title: "CPU overloaded", evidence: String(format: "Load %.1f on %d CPUs", l, c), severe: false))
        }
        for f in Self.findings(inConsole: logLines.joined(separator: "\n"))
        where !findings.contains(where: { $0.evidence == f.evidence || ($0.title == f.title && $0.kernelTime ?? 0 >= f.kernelTime ?? 0) }) {
            findings.removeAll { $0.title == f.title }
            findings.append(f)
        }
        markPastFindings()
    }

    /// Log lines can be weeks old. With the live uptime we know when each happened,
    /// and with live numbers we know whether it still holds.
    mutating func markPastFindings() {
        guard let up = uptimeSeconds else { return }
        let diskFullNow = disks.contains { $0.fraction > 0.9 || ($0.inodeFraction ?? 0) > 0.9 }
        for i in findings.indices {
            guard let t = findings[i].kernelTime else { continue }
            let age = up - t
            let when = age < 0 ? "before the last restart"
                : RelativeDateTimeFormatter().localizedString(fromTimeInterval: -age)
            findings[i].note = when
            let past: Bool
            switch findings[i].title {
            case "Disk is full":
                past = !diskFullNow
                if past { findings[i].note = when + " · the disk has space now" }
            case "Ran out of memory":
                past = age < 0 || age > 3600
                if past, let m = memFraction { findings[i].note = when + String(format: " · memory is %.0f%% used now", m * 100) }
            default:
                past = age < 0 || age > 86_400
            }
            if past {
                findings[i].past = true
                findings[i].severe = false
                findings[i].title += " (earlier)"
            }
        }
        findings.sort { !$0.past && $1.past }
    }

    static func parseVolumes(_ text: String) -> [Volume] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let f = line.split(whereSeparator: { $0 == "\t" || $0 == " " }).map(String.init)
            guard f.count >= 3, let size = Int(f[1]) else { return nil }
            return Volume(device: f[0], sizeGB: size, type: f[2])
        }
    }

    // MARK: Gather

    static func gather(instanceId: String, region: String, env: [String: String],
                       ssh: (host: String, config: SSHConfig)?) async -> (HealthDiagnostics, log: String) {
        var d = HealthDiagnostics()
        var log = ""

        // Nitro instances support --latest (a fresh capture). Older types fall back to the cached log.
        var args = ["ec2", "get-console-output", "--instance-id", instanceId, "--region", region, "--latest", "--output", "text", "--query", "Output"]
        var r = await ShellCommand.run("aws", args, env: env)
        if r.exitCode != 0 {
            args.removeAll { $0 == "--latest" }
            r = await ShellCommand.run("aws", args, env: env)
        }
        log += ShellCommand.log("aws", args, r)
        if r.exitCode == 0, r.stdout != "None" {
            d.consoleTail = r.stdout.split(whereSeparator: \.isNewline).suffix(300).joined(separator: "\n")
            d.findings = findings(inConsole: r.stdout)
        } else {
            d.consoleError = r.exitCode == 0 ? "No console output yet" : r.stderr
        }

        let vArgs = ["ec2", "describe-volumes", "--region", region, "--filters", "Name=attachment.instance-id,Values=\(instanceId)",
                     "--query", "Volumes[].[Attachments[0].Device,Size,VolumeType]", "--output", "text"]
        let v = await ShellCommand.run("aws", vArgs, env: env)
        log += "\n" + ShellCommand.log("aws", vArgs, v)
        if v.exitCode == 0 { d.volumes = parseVolumes(v.stdout) }

        // The CloudWatch agent (if installed) reports disk use, so this works even when the instance is unreachable.
        let lArgs = ["cloudwatch", "list-metrics", "--region", region, "--namespace", "CWAgent", "--metric-name", "disk_used_percent",
                     "--dimensions", "Name=InstanceId,Value=\(instanceId)", "Name=path,Value=/", "--query", "Metrics[0].Dimensions", "--output", "json"]
        let l = await ShellCommand.run("aws", lArgs, env: env)
        log += "\n" + ShellCommand.log("aws", lArgs, l)
        if l.exitCode == 0, let data = l.stdout.data(using: .utf8),
           let dims = try? JSONSerialization.jsonObject(with: data) as? [[String: String]], !dims.isEmpty {
            let iso = ISO8601DateFormatter()
            let gArgs = ["cloudwatch", "get-metric-statistics", "--region", region, "--namespace", "CWAgent", "--metric-name", "disk_used_percent",
                         "--dimensions"] + dims.compactMap { d in d["Name"].flatMap { n in d["Value"].map { "Name=\(n),Value=\($0)" } } }
                + ["--start-time", iso.string(from: Date().addingTimeInterval(-6 * 3600)), "--end-time", iso.string(from: Date()),
                   "--period", "300", "--statistics", "Maximum", "--output", "json"]
            let g = await ShellCommand.run("aws", gArgs, env: env)
            log += "\n" + ShellCommand.log("aws", gArgs, g)
            if let data = g.stdout.data(using: .utf8),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let points = json["Datapoints"] as? [[String: Any]] {
                d.rootUsedPercent = points.max { ($0["Timestamp"] as? String ?? "") < ($1["Timestamp"] as? String ?? "") }?["Maximum"] as? Double
            }
        }

        if let ssh {
            let key = NSString(string: ssh.config.keyPath).expandingTildeInPath
            // No key set: let ssh use its default keys and agent instead of passing an empty -i.
            let sshArgs = (key.isEmpty ? [] : ["-i", key]) + ["-o", "BatchMode=yes", "-o", "ConnectTimeout=8",
                                                                   "-o", "ServerAliveInterval=5", "-o", "ServerAliveCountMax=2"]
                + ssh.config.customOptions.split(separator: " ").map(String.init)
                + ["--", "\(ssh.config.username)@\(ssh.host)", "timeout 10 sh"]
            // The script goes in on stdin, so no quoting of it is needed. The 10 s limit stops it on a stuck server.
            let s = await ShellCommand.run("ssh", sshArgs, env: env, input: Data(remoteScript.utf8))
            log += "\n" + ShellCommand.log("ssh", sshArgs + ["< stats script"], s)
            if s.exitCode == 0 { d.parseRemote(s.stdout) } else { d.sshError = s.stderr.isEmpty ? "SSH failed (exit \(s.exitCode))" : s.stderr }
        } else {
            d.sshError = "SSH not set up, so no live memory and disk numbers"
        }
        return (d, log)
    }
}
