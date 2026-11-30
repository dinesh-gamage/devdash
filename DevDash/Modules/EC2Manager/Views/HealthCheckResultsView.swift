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
        VStack(spacing: 0) {
            header
            Divider()
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 14) {
                    tiles
                    if let d = diagnostics { StatChips(d: d) }
                    if !currentFindings.isEmpty { DiagnosisCard(findings: currentFindings) }
                    events
                    Spacer(minLength: 0)
                }
                .frame(width: 640)
                if hasIssues { ConsolePanel(d: diagnostics) }
            }
            .padding(20)
        }
        .frame(width: hasIssues ? 1240 : 680, height: hasIssues ? 720 : nil)
    }

    // MARK: Header

    private var header: some View {
        let (label, color) = overall
        return HStack(spacing: 12) {
            Image(systemName: "server.rack").font(.title2).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(instance.name).font(.title2.weight(.semibold))
                Text([instance.instanceId, status?["AvailabilityZone"] as? String].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Text(label)
                .font(.callout.weight(.semibold))
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(color.opacity(0.18), in: Capsule())
                .foregroundStyle(color)
            Spacer()
            Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
        }
        .padding(20)
    }

    private var overall: (String, Color) {
        guard let status else { return ("No data", .secondary) }
        let states = ["SystemStatus", "InstanceStatus", "AttachedEbsStatus"].compactMap { (status[$0] as? [String: Any])?["Status"] as? String }
        if states.contains("impaired") || diagnostics?.findings.contains(where: \.severe) == true { return ("Needs attention", .red) }
        if states.contains("initializing") { return ("Starting", .orange) }
        if (status["InstanceState"] as? [String: Any])?["Name"] as? String != "running" { return ("Not running", .secondary) }
        return ("Healthy", .green)
    }

    // MARK: Status tiles

    private var tiles: some View {
        HStack(spacing: 10) {
            tile("Instance", "power", (status?["InstanceState"] as? [String: Any])?["Name"] as? String, since: nil)
            tile("AWS system", "cloud", check("SystemStatus").0, since: check("SystemStatus").1)
            tile("Operating system", "cpu", check("InstanceStatus").0, since: check("InstanceStatus").1)
            tile("Disk (EBS)", "internaldrive", check("AttachedEbsStatus").0, since: check("AttachedEbsStatus").1)
        }
    }

    /// Status of one AWS check and when it started failing.
    private func check(_ key: String) -> (String?, String?) {
        let s = status?[key] as? [String: Any]
        let since = (s?["Details"] as? [[String: Any]])?.compactMap { $0["ImpairedSince"] as? String }.first
        return (s?["Status"] as? String, since)
    }

    private func tile(_ title: String, _ icon: String, _ value: String?, since: String?) -> some View {
        let v = value ?? "—"
        let color = statusColor(v)
        // Neutral when fine; only a failing check gets a coloured background.
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Image(systemName: color == .green ? "checkmark.circle.fill" : color == .red ? "xmark.octagon.fill" : "circle.dashed")
                    .foregroundStyle(color)
                Text(title).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text(v.capitalized).fontWeight(.medium).foregroundStyle(color == .green ? .primary : color)
            }
            .font(.callout)
            if let since { Text("since " + Self.ago(since)).font(.caption2).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(color == .red ? Color.red.opacity(0.12) : Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
    }

    private func statusColor(_ v: String) -> Color {
        switch v.lowercased() {
        case "ok", "passed", "running": .green
        case "impaired", "failed", "insufficient-data": .red
        case "initializing", "pending", "stopping": .orange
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
            Label(title, systemImage: icon).font(.headline)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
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

/// Disk, memory and CPU as three chips: a status word, the percentage, and the real sizes.
private struct StatChips: View {
    let d: HealthDiagnostics

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                disk
                memory
                cpu
            }
            if d.memTotal == nil, let e = d.sshError {
                Label("Live numbers need SSH: \(e)", systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }

    private var disk: some View {
        // The root disk; CloudWatch percentage when SSH is down; size alone as a last resort.
        if let root = d.disks.first(where: { $0.mount == "/" }) ?? d.disks.max(by: { $0.totalBytes < $1.totalBytes }) {
            let free = 1 - root.fraction
            return chip("Disk", "internaldrive", free > 0.2 ? "Good" : free > 0.1 ? "Low" : "Almost full",
                        free > 0.2 ? .green : free > 0.1 ? .orange : .red,
                        String(format: "%.0f%% free", free * 100), "\(bytes(root.totalBytes - root.usedBytes)) of \(bytes(root.totalBytes))",
                        fraction: root.fraction, center: String(format: "%.0f%%", root.fraction * 100))
        }
        if let v = d.volumes.first, let pct = d.rootUsedPercent {
            let free = 1 - pct / 100, total = Int64(v.sizeGB) * 1_000_000_000
            return chip("Disk", "internaldrive", free > 0.2 ? "Good" : free > 0.1 ? "Low" : "Almost full",
                        free > 0.2 ? .green : free > 0.1 ? .orange : .red,
                        String(format: "%.0f%% free", free * 100), "\(bytes(Int64(Double(total) * free))) of \(v.sizeGB) GB",
                        fraction: pct / 100, center: String(format: "%.0f%%", pct))
        }
        return chip("Disk", "internaldrive", "Unknown", .secondary, "—", d.volumes.first.map { "\($0.sizeGB) GB disk" } ?? "")
    }

    private var memory: some View {
        guard let t = d.memTotal, let u = d.memUsed, t > 0 else { return chip("Memory", "memorychip", "Unknown", .secondary, "—", "") }
        let f = Double(u) / Double(t)
        return chip("Memory", "memorychip", f < 0.8 ? "Good" : f < 0.9 ? "High" : "Critical", f < 0.8 ? .green : f < 0.9 ? .orange : .red,
                    String(format: "%.0f%% used", f * 100), "\(bytes(u)) of \(bytes(t))",
                    fraction: f, center: String(format: "%.0f%%", f * 100))
    }

    private var cpu: some View {
        guard let l = d.load1, let c = d.cpus, c > 0 else { return chip("CPU", "cpu", "Unknown", .secondary, "—", "") }
        let r = l / Double(c)
        return chip("CPU", "cpu", r < 0.7 ? "Good" : r < 1.5 ? "Busy" : "Overloaded", r < 0.7 ? .green : r < 1.5 ? .orange : .red,
                    String(format: "load %.2f", l), "\(c) CPUs",
                    fraction: min(1, r), center: String(format: "%.0f%%", min(1, r) * 100))
    }

    /// A ring of how full it is, the number in the middle, the state and sizes beside it. Colour only on the ring.
    private func chip(_ title: String, _ icon: String, _ state: String, _ color: Color, _ value: String, _ detail: String,
                      fraction: Double? = nil, center: String = "") -> some View {
        HStack(spacing: 12) {
            Ring(fraction: fraction ?? 0, color: color, line: 6) {
                Text(center).font(.callout.weight(.semibold).monospacedDigit())
            }
            .frame(width: 64, height: 64)
            VStack(alignment: .leading, spacing: 3) {
                Label(title, systemImage: icon).font(.caption).foregroundStyle(.secondary)
                Text(state).font(.callout.weight(.semibold)).foregroundStyle(color == .green ? .primary : color)
                Text(value).font(.caption.monospacedDigit())
                Text(detail.isEmpty ? " " : detail).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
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
                Label("Console log", systemImage: "terminal").font(.headline)
                Text("last \(lines.count) lines").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(d?.consoleTail ?? "", forType: .string)
                } label: { Label("Copy", systemImage: "doc.on.doc") }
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
