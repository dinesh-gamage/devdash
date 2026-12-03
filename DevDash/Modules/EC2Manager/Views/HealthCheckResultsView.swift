//
//  HealthCheckResultsView.swift
//  DevDash
//
//  The health check window: a quick "is it OK?" view. AWS checks, then disk, memory and CPU as three chips.
//  Problems and the console log only show up when something is wrong right now.
//

import SwiftUI
import AppKit

struct HealthCheckResultsView: View {
    @Environment(\.dismiss) private var dismiss
    let instance: EC2Instance
    let healthData: [String: Any]?
    var diagnostics: HealthDiagnostics? = nil

    private var status: [String: Any]? { (healthData?["InstanceStatuses"] as? [[String: Any]])?.first }

    /// Problems happening now. Old log lines (marked "earlier") don't count.
    private var currentFindings: [HealthDiagnostics.Finding] { diagnostics?.findings.filter { !$0.past } ?? [] }
    private var hasIssues: Bool {
        let awsBad = ["SystemStatus", "InstanceStatus", "AttachedEbsStatus"].contains { check($0).0.map { $0 != "ok" } ?? false }
        return awsBad || !currentFindings.isEmpty
    }

    var body: some View {
        let (label, color) = overall
        SheetForm("Health of \(instance.name)",
                  subtitle: [instance.instanceId, status?["AvailabilityZone"] as? String].compactMap { $0 }.joined(separator: " · "),
                  width: hasIssues ? 1240 : 700) {
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 16) {
                    tiles
                    if let d = diagnostics { StatChips(d: d, running: instanceState == "running") }
                    if !currentFindings.isEmpty { DiagnosisCard(findings: currentFindings) }
                    events
                    Spacer(minLength: 0)
                }
                .frame(width: 640)
                if hasIssues { ConsolePanel(d: diagnostics) }
            }
        } footer: {
            Label(label, systemImage: color == .green ? "checkmark.circle.fill" : color == .red ? "xmark.octagon.fill" : "info.circle")
                .font(.callout.weight(.semibold)).foregroundStyle(color)
            Spacer()
            Button("Done") { dismiss() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
        }
        .frame(height: hasIssues ? 760 : nil)
    }

    private var instanceState: String? { (status?["InstanceState"] as? [String: Any])?["Name"] as? String }

    private var overall: (String, Color) {
        guard let status else { return ("No data", .secondary) }
        let states = ["SystemStatus", "InstanceStatus", "AttachedEbsStatus"].compactMap { (status[$0] as? [String: Any])?["Status"] as? String }
        if states.contains("impaired") || diagnostics?.findings.contains(where: \.severe) == true { return ("Needs attention", .red) }
        if states.contains("initializing") { return ("Starting", .orange) }
        if (status["InstanceState"] as? [String: Any])?["Name"] as? String != "running" { return ("Not running", .secondary) }
        return ("Healthy", .green)
    }

    // MARK: Status tiles

    /// The four AWS checks as one list: state icon, name, value on the right, and since when if failing.
    private var tiles: some View {
        InfoBox {
            checkRow("Instance", "power", instanceState, since: nil)
            Divider()
            checkRow("AWS system", "cloud", check("SystemStatus").0, since: check("SystemStatus").1)
            Divider()
            checkRow("Operating system", "cpu", check("InstanceStatus").0, since: check("InstanceStatus").1)
            Divider()
            checkRow("Disk (EBS)", "internaldrive", check("AttachedEbsStatus").0, since: check("AttachedEbsStatus").1)
        }
    }

    /// Status of one AWS check and when it started failing.
    private func check(_ key: String) -> (String?, String?) {
        let s = status?[key] as? [String: Any]
        let since = (s?["Details"] as? [[String: Any]])?.compactMap { $0["ImpairedSince"] as? String }.first
        return (s?["Status"] as? String, since)
    }

    /// "not-applicable" (a stopped instance) reads as "Not checked"; nothing at all as "No data".
    private func label(_ v: String?) -> String {
        guard let v else { return "No data" }
        switch v.lowercased() {
        case "not-applicable": return "Not checked"
        case "insufficient-data": return "Not enough data"
        default: return v.replacingOccurrences(of: "-", with: " ").capitalized
        }
    }

    private func checkRow(_ title: String, _ icon: String, _ value: String?, since: String?) -> some View {
        let color = statusColor(value ?? "")
        return HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(.secondary).frame(width: 18)
            Text(title).font(.callout)
            Spacer(minLength: 12)
            if let since { Text("since " + Self.ago(since)).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            Image(systemName: color == .green ? "checkmark.circle.fill" : color == .red ? "xmark.octagon.fill"
                  : color == .orange ? "clock.fill" : "minus.circle")
                .foregroundStyle(color)
            Text(label(value)).font(.callout.weight(.medium)).foregroundStyle(color == .secondary ? .secondary : .primary)
                .frame(minWidth: 96, alignment: .leading)
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .frame(minHeight: 40)
    }

    private func statusColor(_ v: String) -> Color {
        switch v.lowercased() {
        case "ok", "passed", "running": .green
        case "impaired", "failed": .red
        case "initializing", "pending", "stopping", "insufficient-data": .orange
        default: .secondary
        }
    }

    // MARK: Events

    @ViewBuilder private var events: some View {
        if let events = status?["Events"] as? [[String: Any]], !events.isEmpty {
            Card(title: "Scheduled events", icon: "calendar") {
                ForEach(Array(events.enumerated()), id: \.offset) { _, e in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(e["Code"] as? String ?? "event").font(.callout.weight(.medium))
                        if let d = e["Description"] as? String { Text(d).font(.caption).foregroundStyle(.secondary) }
                        if let nb = e["NotBefore"] as? String { Text("Not before " + Self.ago(nb)).font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
        }
    }

    /// "2026-11-30T05:12:00.000Z" → "29 Nov 2026 at 05:36 (1 day ago)".
    static func ago(_ iso: String) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let date = f.date(from: iso) ?? ISO8601DateFormatter().date(from: iso) else { return iso }
        return "\(date.formatted(date: .abbreviated, time: .shortened)) (\(RelativeDateTimeFormatter().localizedString(for: date, relativeTo: Date())))"
    }
}

// MARK: - Cards

private struct Card<Content: View>: View {
    let title: String
    let icon: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: icon).font(.callout.weight(.semibold))
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
    }
}

/// What's wrong, in plain words, with the log line that shows it.
private struct DiagnosisCard: View {
    let findings: [HealthDiagnostics.Finding]

    var body: some View {
        Card(title: "What's wrong", icon: "stethoscope") {
            ForEach(findings) { f in
                let color: Color = f.past ? .secondary : f.severe ? .red : .orange
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: f.past ? "clock.arrow.circlepath" : "exclamationmark.triangle.fill").foregroundStyle(color)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(f.title).font(.callout.weight(.semibold)).foregroundStyle(color)
                            if let note = f.note { Text(note).font(.caption).foregroundStyle(.secondary) }
                        }
                        Text(f.evidence).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(3).textSelection(.enabled)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }
}

/// Disk, memory and CPU. With live numbers: a ring each. Without any: one plain box that says why,
/// with what is still known (disk size), instead of three empty rings.
private struct StatChips: View {
    let d: HealthDiagnostics
    let running: Bool

    private var rootDisk: HealthDiagnostics.Disk? {
        d.disks.first(where: { $0.mount == "/" }) ?? d.disks.max(by: { $0.totalBytes < $1.totalBytes })
    }
    private var hasDisk: Bool { rootDisk != nil || (d.volumes.first != nil && d.rootUsedPercent != nil) }
    private var hasAny: Bool { hasDisk || d.memTotal != nil || d.load1 != nil }

    /// Why there are no live numbers, in plain words.
    private var reason: String {
        if !running { return "The instance is not running, so there are no live numbers." }
        guard let e = d.sshError else { return "No live numbers." }
        if e.localizedCaseInsensitiveContains("timed out") { return "Could not reach it over SSH (timed out). Live numbers need SSH." }
        if e.localizedCaseInsensitiveContains("permission denied") { return "SSH refused the key. Live numbers need SSH." }
        if e.localizedCaseInsensitiveContains("not set up") { return "SSH is not set up for this instance. Live numbers need SSH." }
        return "Live numbers need SSH: " + e.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        if hasAny {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 10) {
                    disk
                    memory
                    cpu
                }
                if d.memTotal == nil || d.load1 == nil {
                    Label(reason, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } else {
            InfoBox {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: running ? "wifi.exclamationmark" : "moon.zzz").foregroundStyle(.secondary).frame(width: 18)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Disk, memory and CPU").font(.callout.weight(.semibold))
                        Text(reason).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(14)
                if !d.volumes.isEmpty {
                    Divider()
                    ForEach(Array(d.volumes.enumerated()), id: \.element.id) { i, v in
                        if i > 0 { Divider() }
                        infoLine("Disk \(v.device)", "\(v.sizeGB) GB \(v.type)", mono: true)
                    }
                }
            }
        }
    }

    @ViewBuilder private var disk: some View {
        // The root disk; CloudWatch percentage when SSH is down; size alone as a last resort.
        if let root = rootDisk {
            let free = 1 - root.fraction
            card("Disk", "internaldrive", free > 0.2 ? "Good" : free > 0.1 ? "Low" : "Almost full",
                 free > 0.2 ? .green : free > 0.1 ? .orange : .red,
                 String(format: "%.0f%% free", free * 100), "\(bytes(root.totalBytes - root.usedBytes)) free of \(bytes(root.totalBytes))",
                 fraction: root.fraction, center: String(format: "%.0f%%", root.fraction * 100))
        } else if let v = d.volumes.first, let pct = d.rootUsedPercent {
            let free = 1 - pct / 100
            card("Disk", "internaldrive", free > 0.2 ? "Good" : free > 0.1 ? "Low" : "Almost full",
                 free > 0.2 ? .green : free > 0.1 ? .orange : .red,
                 String(format: "%.0f%% free", free * 100), "of \(v.sizeGB) GB (CloudWatch)",
                 fraction: pct / 100, center: String(format: "%.0f%%", pct))
        } else {
            card("Disk", "internaldrive", "No data", .secondary, "—", d.volumes.first.map { "\($0.sizeGB) GB disk" } ?? "")
        }
    }

    @ViewBuilder private var memory: some View {
        if let t = d.memTotal, let u = d.memUsed, t > 0 {
            let f = Double(u) / Double(t)
            card("Memory", "memorychip", f < 0.8 ? "Good" : f < 0.9 ? "High" : "Critical", f < 0.8 ? .green : f < 0.9 ? .orange : .red,
                 String(format: "%.0f%% used", f * 100), "\(bytes(u)) of \(bytes(t))",
                 fraction: f, center: String(format: "%.0f%%", f * 100))
        } else {
            card("Memory", "memorychip", "No data", .secondary, "—", "")
        }
    }

    @ViewBuilder private var cpu: some View {
        if let l = d.load1, let c = d.cpus, c > 0 {
            let r = l / Double(c)
            card("CPU", "cpu", r < 0.7 ? "Good" : r < 1.5 ? "Busy" : "Overloaded", r < 0.7 ? .green : r < 1.5 ? .orange : .red,
                 String(format: "load %.2f", l), "\(c) CPU\(c == 1 ? "" : "s")",
                 fraction: min(1, r), center: String(format: "%.0f%%", min(1, r) * 100))
        } else {
            card("CPU", "cpu", "No data", .secondary, "—", "")
        }
    }

    /// Ring with the number inside, then title, state and sizes. A card without data gets a dashed ring.
    private func card(_ title: String, _ icon: String, _ state: String, _ color: Color, _ value: String, _ detail: String,
                      fraction: Double? = nil, center: String = "") -> some View {
        HStack(alignment: .top, spacing: 12) {
            Group {
                if fraction != nil {
                    Ring(fraction: fraction ?? 0, color: color, line: 6) {
                        Text(center).font(.callout.weight(.semibold).monospacedDigit())
                    }
                } else {
                    Circle().strokeBorder(Color.secondary.opacity(0.35), style: StrokeStyle(lineWidth: 2, dash: [4, 4]))
                        .overlay(Text("—").foregroundStyle(.secondary))
                }
            }
            .frame(width: 56, height: 56)
            VStack(alignment: .leading, spacing: 3) {
                Label(title, systemImage: icon).font(.caption).foregroundStyle(.secondary)
                Text(state).font(.callout.weight(.semibold)).foregroundStyle(color == .green || color == .secondary ? .primary : color)
                if value != "—" { Text(value).font(.caption.monospacedDigit()) }
                if !detail.isEmpty {
                    Text(detail).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
    }

    private func bytes(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }
}

/// The instance's console log, full height, newest at the bottom. Lines behind a finding are highlighted.
private struct ConsolePanel: View {
    let d: HealthDiagnostics?

    var body: some View {
        let lines = d?.consoleTail.components(separatedBy: "\n") ?? []
        let flagged = Set(d?.findings.map(\.evidence) ?? [])
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Console log", systemImage: "terminal").font(.callout.weight(.semibold))
                Text("last \(lines.count) lines").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(d?.consoleTail ?? "", forType: .string)
                } label: { Label("Copy", systemImage: "doc.on.doc") }
                .controlSize(.regular)
                .disabled(lines.isEmpty)
            }
            if lines.isEmpty {
                Text(d?.consoleError ?? "No console output.").font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                                let hit = flagged.contains(line.trimmingCharacters(in: .whitespaces))
                                Text(line.isEmpty ? " " : line)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(hit ? .red : .primary)
                                    .fixedSize(horizontal: false, vertical: true)   // wrap long lines
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 4)
                                    .background(hit ? Color.red.opacity(0.12) : .clear)
                                    .id(i)
                            }
                        }
                        .textSelection(.enabled)
                        .padding(8)
                    }
                    .onAppear { proxy.scrollTo(lines.count - 1, anchor: .bottom) }
                }
                .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
