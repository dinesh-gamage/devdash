//
//  ProcessListPanel.swift
//  DevDash
//
//  Created by Dinesh Gamage on 2026-02-25.
//
//  A process page: summary on the left, tiles on the right, optional metric cards,
//  then the process list. A row opens its details and actions in a side panel.
//

import SwiftUI
import AppKit
import Darwin

enum ProcessSource {
    case overall
    case devdash

    var emptyStateMessage: String {
        switch self {
        case .overall: return "No processes to show yet"
        case .devdash: return "No DevDash processes found"
        }
    }
}

/// Facts about one process that do not change while it runs. Read once, when its panel opens.
struct ProcessDetails: Equatable {
    var path: String?
    var parent: Int32?
    var user: String?
    var started: Date?

    static func read(_ pid: Int32) -> ProcessDetails {
        var d = ProcessDetails()
        var buffer = [CChar](repeating: 0, count: 4096)
        if proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 { d.path = String(cString: buffer) }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size {
            d.parent = Int32(info.pbi_ppid)
            d.started = Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec))
            if let pw = getpwuid(info.pbi_uid) { d.user = String(cString: pw.pointee.pw_name) }
        }
        return d
    }
}

struct ProcessesPage<Summary: View, Cards: View>: View {
    let source: ProcessSource
    let onRefresh: () -> Void
    let summary: () -> Summary
    let cards: () -> Cards

    init(source: ProcessSource, onRefresh: @escaping () -> Void = {},
         @ViewBuilder summary: @escaping () -> Summary, @ViewBuilder cards: @escaping () -> Cards) {
        self.source = source; self.onRefresh = onRefresh; self.summary = summary; self.cards = cards
    }

    private var monitor: SystemMetricsMonitor { ResourceMonitorState.shared.monitor }
    @AppStorage(StatusItemController.enabledKey) private var menuBarOn = true
    @State private var sort: ProcessSortOption = .memory
    @State private var processes: [SystemProcess] = []
    @State private var loaded = false
    @State private var refreshTimer: Timer?
    @State private var search = ""
    @State private var selected: Int32?
    @State private var picked: SystemProcess?
    @State private var details: ProcessDetails?
    @State private var killState: TaskState = .idle
    @State private var confirmKill = false
    @State private var force = false

    /// Network and disk per process are not measured yet (always 0), so only CPU and memory are offered.
    private static var sorts: [ProcessSortOption] { [.cpu, .memory] }
    private static var ownPID: Int32 { ProcessInfo.processInfo.processIdentifier }

    private var shown: [SystemProcess] {
        let q = search.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return processes }
        return processes.filter { $0.name.localizedCaseInsensitiveContains(q) || String($0.id).hasPrefix(q) }
    }

    var body: some View {
        HStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        header
                        cards()
                        listSection
                    }
                    .padding(.horizontal, 24).padding(.vertical, 20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .listKeys(move: move, enter: { if selected == nil { move(1) } }, escape: { select(nil) })
                .onChange(of: selected) { _, id in if let id { withAnimation { proxy.scrollTo(id, anchor: .center) } } }
            }
            if let p = picked, selected != nil {
                Divider()
                panel(p)
                    .frame(width: 460)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.15), value: selected)
        .background(Color(NSColor.windowBackgroundColor))
        .onAppear { startAutoRefresh() }
        .onDisappear { stopAutoRefresh() }
        .onChange(of: sort) { _, _ in fetchProcesses() }
        .confirmAlert(force ? "Force kill \(picked?.name ?? "process")?" : "Kill \(picked?.name ?? "process")?",
                      isPresented: $confirmKill,
                      message: force
                        ? "Stops PID \(picked.map { String($0.id) } ?? "") at once (SIGKILL). It gets no chance to save its work."
                        : "Asks PID \(picked.map { String($0.id) } ?? "") to quit (SIGTERM). Unsaved work in it may be lost.",
                      word: "kill", action: force ? "Force Kill" : "Kill") {
            if let p = picked { kill(p, force: force) }
        }
    }

    // MARK: Header

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 24) {
                summary().fixedSize()
                Spacer(minLength: 16)
                HStack(spacing: 10) { tiles }
            }
            VStack(alignment: .leading, spacing: 18) {
                summary()
                FlowLayout(spacing: 10) { tiles }
            }
        }
    }

    @ViewBuilder
    private var tiles: some View {
        ActionTile("Refresh", "arrow.clockwise") { fetchProcesses(); onRefresh() }
            .frame(width: 88)
        ActionTile("Menu Bar", "menubar.rectangle", tint: menuBarOn ? .accentColor : nil) {
            menuBarOn.toggle()
            StatusItemController.shared.apply()
        }
        .frame(width: 88)
        .background(menuBarOn ? Color.accentColor.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 10))
        .tip(menuBarOn ? "Stats show in the menu bar. Click to hide them." : "Show the stats in the menu bar")
    }

    // MARK: List

    private var listSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    Text(source == .overall ? "Top processes" : "Processes").font(.callout.weight(.semibold))
                    Text(String(shown.count)).font(.callout).foregroundColor(.secondary)
                }
                .fixedSize()
                Picker(selection: $sort) {
                    ForEach(Self.sorts, id: \.self) { Text("By \($0.rawValue)").tag($0) }
                } label: { EmptyView() }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                SearchBox(text: $search, prompt: "Find a process or PID", shortcut: true,
                          onMove: move, onSubmit: { if selected == nil { move(1) } }, onEscape: { select(nil) })
            }
            InfoBox {
                if shown.isEmpty {
                    Text(!loaded ? "Loading processes" : search.isEmpty ? source.emptyStateMessage : "No process matches")
                        .font(.callout).foregroundColor(.secondary)
                        .padding(.horizontal, 14).frame(minHeight: 48)
                }
                ForEach(Array(shown.enumerated()), id: \.element.id) { i, p in
                    if i > 0 { Divider().padding(.leading, 14) }
                    row(p).id(p.id)
                }
            }
        }
    }

    private func row(_ p: SystemProcess) -> some View {
        let isSelected = selected == p.id
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(p.name).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                Text(verbatim: "PID \(p.id)").font(.system(.caption, design: .monospaced)).foregroundColor(.secondary)
            }
            if p.id == Self.ownPID { ChipRow(chips: [("DevDash", .secondary)]) }
            Spacer(minLength: 12)
            Text(metric(p))
                .font(.system(.callout, design: .monospaced))
                .frame(minWidth: 90, alignment: .trailing)
            Image(systemName: "chevron.right").font(.caption).foregroundColor(.secondary)
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
        .frame(minHeight: 46)
        .background(isSelected ? Color.accentColor.opacity(0.1) : .clear)
        .contentShape(Rectangle())
        .pointerStyle(.link)
        .onTapGesture { select(isSelected ? nil : p) }
    }

    private func metric(_ p: SystemProcess) -> String {
        switch sort {
        case .cpu: return String(format: "%.1f%%", p.cpuPercent)
        case .memory: return p.memoryMB >= 1024 ? String(format: "%.2f GB", p.memoryMB / 1024) : String(format: "%.0f MB", p.memoryMB)
        case .network: return String(format: "%.1f MB/s", p.networkMBps)
        case .disk: return String(format: "%.1f MB/s", p.diskMBps)
        }
    }

    private func move(_ by: Int) {
        let rows = shown
        let i = selected.flatMap { id in rows.firstIndex { $0.id == id } }
        if let j = stepIndex(i, by: by, count: rows.count) { select(rows[j]) }
    }

    private func select(_ p: SystemProcess?) {
        killState = .idle
        picked = p
        details = p.map { ProcessDetails.read($0.id) }
        selected = p?.id
    }

    // MARK: Side panel

    private func panel(_ p: SystemProcess) -> some View {
        let inList = processes.contains { $0.id == p.id }
        let isSelf = p.id == Self.ownPID
        let canKill = !isSelf && p.id > 1
        return SidePanel(icon: "gearshape.2", color: .blue, title: p.name, subtitle: "PID \(String(p.id))",
                         close: { select(nil) }) {
            ChipRow(chips: [
                (sort == .cpu ? "CPU \(metric(p))" : "Memory \(metric(p))", .secondary),
                inList ? nil : ("Not in the list now", .orange),
                isSelf ? ("DevDash itself", .blue) : nil,
            ].compactMap { $0 })
            ActionTiles {
                ActionTile("Copy PID", "doc.on.doc") { copyToPasteboard(String(p.id)) }
                if let path = details?.path {
                    ActionTile("Reveal", "folder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
                }
                ActionTile("Kill", "xmark.octagon", tint: .red, disabled: !canKill) { force = false; confirmKill = true }
                ActionTile("Force Kill", "bolt.slash", tint: .red, disabled: !canKill) { force = true; confirmKill = true }
            }
            TaskStatusView(state: killState)
            if !canKill {
                Notice(isSelf ? "This is DevDash itself. Quit it from its menu instead." : "System processes cannot be killed here.",
                       color: .secondary, icon: "info.circle.fill")
            }
            InfoBox {
                infoLine("PID", String(p.id), mono: true)
                Divider()
                infoLine(sort == .cpu ? "CPU" : "Memory", metric(p), mono: true)
                Divider()
                infoLine("Parent PID", details?.parent.map { String($0) } ?? "Unknown", mono: true,
                         color: details?.parent == nil ? .secondary : .primary)
                Divider()
                infoLine("User", details?.user ?? "Unknown", color: details?.user == nil ? .secondary : .primary)
                Divider()
                infoLine("Started", details?.started?.formatted(date: .abbreviated, time: .shortened) ?? "Unknown",
                         color: details?.started == nil ? .secondary : .primary)
            }
            if let path = details?.path {
                InfoBox {
                    infoRow("Path") {
                        Text(path).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                            .lineLimit(1).truncationMode(.head)
                        Button { copyToPasteboard(path) } label: { Image(systemName: "doc.on.doc") }
                            .buttonStyle(.plain).foregroundColor(.secondary).pointerStyle(.link).tip("Copy path")
                    }
                }
            }
        }
    }

    private func kill(_ p: SystemProcess, force: Bool) {
        guard p.id > 1, p.id != Self.ownPID else { return }
        if Darwin.kill(p.id, force ? SIGKILL : SIGTERM) == 0 {
            killState = .done(force ? "Force killed \(p.name)" : "Asked \(p.name) to quit")
        } else {
            let code = errno
            let reason = code == EPERM ? "Not allowed. It belongs to another user or the system."
                : code == ESRCH ? "It is no longer running." : String(cString: strerror(code))
            killState = .failed("Could not kill \(p.name). \(reason)")
        }
        fetchProcesses()
    }

    // MARK: Auto-refresh (unchanged: every 3 seconds while the page is open)

    private func startAutoRefresh() {
        fetchProcesses()

        refreshTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { _ in
            Task { @MainActor in
                fetchProcesses()
            }
        }
    }

    private func stopAutoRefresh() {
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    private func fetchProcesses() {
        Task.detached {
            let results = await MainActor.run {
                switch source {
                case .overall:
                    return monitor.getTopProcesses(sortBy: sort, limit: 10)
                case .devdash:
                    return monitor.getDevDashProcesses(sortBy: sort)
                }
            }

            await MainActor.run {
                processes = results
                loaded = true
                if let id = selected, let p = results.first(where: { $0.id == id }) { picked = p }
            }
        }
    }
}

/// Title with an icon, chips under it, one grey line.
struct MonitorSummary: View {
    let icon: Image
    let title: String
    let chips: [(String, Color)]
    let line: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                icon.resizable().scaledToFit().frame(width: 22, height: 22).foregroundColor(.orange)
                Text(title).font(.title2.weight(.semibold)).lineLimit(1)
            }
            if !chips.isEmpty { ChipRow(chips: chips) }
            Text(line).font(.callout).foregroundColor(.secondary).lineLimit(1)
        }
    }
}
