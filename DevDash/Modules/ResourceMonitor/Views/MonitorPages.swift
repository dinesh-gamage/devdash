//
//  MonitorPages.swift
//  DevDash
//
//  The Resource Monitor module's pages:
//  - Overview: the same readings cards as the menu bar panel, in two columns.
//  - Processes: every process, searchable and sortable. A row opens its details and Quit / Stop.
//  - Free Up Memory: apps you opened (with their helpers) and background processes you started.
//    macOS's own processes are never offered.
//  Readings come from the shared monitor. Process lists come from the shared process reader, which runs
//  only while a list is on screen.
//

import SwiftUI
import AppKit
import Charts

// MARK: - Sidebar

struct MonitorSidebar: View {
    @ObservedObject private var model = MonitorModel.shared
    @ObservedObject private var monitor = ResourceMonitorState.shared.monitor

    var body: some View {
        List {
            ForEach(MonitorSection.allCases) { s in
                ModuleSidebarListItem(
                    icon: s == .devdash ? .assetImage(name: "DevDashLogo") : .image(systemName: s.icon, color: s.color),
                    title: s.title,
                    subtitle: subtitle(s),
                    isSelected: model.section == s,
                    onTap: { model.section = s; model.overlay = nil }
                )
            }
        }
        .listStyle(.plain)
        .id(AppTheme.AccentColor.shared.current)
    }

    private func subtitle(_ s: MonitorSection) -> String? {
        guard let m = monitor.history.last else { return nil }
        switch s {
        case .overview: return "Everything at a glance"
        case .cpu: return String(format: "%.0f%% · %d cores", m.cpuUsagePercent, model.cores.count)
        case .memory: return String(format: "%.1f of %.0f GB · %@", m.memoryUsedGB, m.memoryTotalGB, m.memoryPressure >= 2 ? "pressure" : "normal")
        case .system: return "↓ \(MonitorFormat.rate(m.networkDownloadMBps))  ↑ \(MonitorFormat.rate(m.networkUploadMBps)) · disk, power"
        case .devdash: return "DevDash and what it started"
        }
    }
}

// MARK: - Detail

struct MonitorDetail: View {
    @ObservedObject private var model = MonitorModel.shared
    @ObservedObject private var monitor = ResourceMonitorState.shared.monitor
    @State private var volume: VolumeInfo?

    var body: some View {
        ZStack(alignment: .trailing) {
            Group {
                if let v = volume {
                    DiskBreakdownView(volume: v) { volume = nil }.padding(20)
                } else {
                    switch model.section {
                    case .overview: MonitorOverview()
                    case .cpu: CPUPage()
                    case .memory: MemoryPage()
                    case .system: SystemPage(openVolume: { volume = $0 })
                    case .devdash: DevDashPage()
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let o = model.overlay {
                Color.black.opacity(0.35)
                    .onTapGesture { model.overlay = nil; model.selectedPID = nil }
                    .transition(.opacity)
                slideIn(o)
                    .transition(.move(edge: .trailing))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: model.overlay)
        .animation(.easeInOut(duration: 0.15), value: model.selectedPID)
        .background(HiveStyle.background)
        .overlay(alignment: .bottom) { toast }
        .onReceive(monitor.$history) { _ in model.readCores() }
        .onChange(of: model.section) { _, _ in model.selectedPID = nil; volume = nil }
    }

    private func slideIn(_ o: MonitorOverlay) -> some View {
        GeometryReader { g in
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        HStack {
                            Spacer()
                            Button { model.overlay = nil; model.selectedPID = nil } label: {
                                Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain).pointerStyle(.link).tip("Close (Esc)")
                            .keyboardShortcut(.cancelAction)
                        }
                        .padding(.horizontal, 16).padding(.top, 12)
                        switch o {
                        case .cleanup: FreeUpPage()
                        case .processes: ProcessesListPage()
                        }
                    }
                    if let pid = model.selectedPID {
                        Divider()
                        ProcPanel(pid: pid).frame(width: 340)
                    }
                }
                .frame(width: min(g.size.width, max(760, g.size.width * 0.72)))
                .background(HiveStyle.background)
                .shadow(color: .black.opacity(0.4), radius: 20, x: -4)
            }
        }
    }

    @ViewBuilder
    private var toast: some View {
        if let m = model.message {
            Text(m)
                .font(.callout)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(.regularMaterial, in: Capsule())
                .padding(.bottom, 16)
                .task(id: m) {
                    try? await Task.sleep(for: .seconds(3))
                    if model.message == m { model.message = nil }
                }
        }
    }
}

/// Clean Up and All Processes, for the top right of a page.
struct MonitorActions: View {
    var processesSort: ProcSort = .cpu
    @ObservedObject private var model = MonitorModel.shared
    var body: some View {
        HStack(spacing: 10) {
            ActionTile("All Processes", "list.bullet.rectangle") { model.processSort = processesSort; model.overlay = .processes }
                .frame(width: 110)
            ActionTile("Clean Up", "paintbrush.fill", tint: .green) { model.processSort = processesSort; model.overlay = .cleanup }
                .frame(width: 110)
        }
    }
}

struct PageTitle: View {
    let icon: String
    let title: String
    let line: String
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.title2).foregroundColor(.orange).frame(width: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.title2.weight(.semibold))
                Text(line).font(.callout).foregroundColor(.secondary)
            }
        }
    }
}

/// Title on the left and controls on the right. When they don't fit, the controls go under the title.
struct PageHeader<Trailing: View>: View {
    let title: PageTitle
    @ViewBuilder let trailing: () -> Trailing
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 16) {
                title.fixedSize()
                Spacer(minLength: 16)
                trailing().fixedSize()
            }
            VStack(alignment: .leading, spacing: 12) {
                title
                trailing().fixedSize()
            }
        }
    }
}

/// A page that fills the window: flexible parts (charts) stretch to the bottom. Scrolls only when too short.
struct FillPage<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        GeometryReader { g in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) { content() }
                    .padding(24)
                    .frame(minHeight: g.size.height, alignment: .top)
            }
        }
    }
}

/// Gives its content the width it has, for layouts that change with the window.
struct WidthAware<Content: View>: View {
    @ViewBuilder let content: (CGFloat) -> Content
    @State private var width: CGFloat = 1000
    var body: some View {
        content(width)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

/// Two charts side by side when there is room, one under the other when there isn't.
struct ChartPair<A: View, B: View>: View {
    let a: A
    let b: B
    var minWidth: CGFloat = 380
    var body: some View {
        WidthAware { w in
            if w >= minWidth * 2 + 14 {
                HStack(spacing: 14) { a; b }
            } else {
                VStack(spacing: 14) { a; b }
            }
        }
    }
}

// MARK: - Process kind

enum ProcKind {
    case app(String), yours, devdash, system

    @MainActor
    static func of(_ p: ProcRow, model: MonitorModel, devdash: Set<Int32>) -> ProcKind {
        if let a = model.owningApp(p.id) { return .app(a.name) }
        if devdash.contains(p.id) { return .devdash }
        return ProcessKinds.isSystem(p) ? .system : .yours
    }

    var label: String {
        switch self { case .app(let n): n; case .yours: "Yours"; case .devdash: "DevDash"; case .system: "macOS" }
    }
    var color: Color {
        switch self { case .app: .blue; case .yours: .green; case .devdash: .cyan; case .system: .secondary }
    }
}

// MARK: - Processes

struct ProcessesListPage: View {
    @ObservedObject private var model = MonitorModel.shared
    @State private var search = ""
    @State private var filter: Filter = .all

    enum Filter: String, CaseIterable { case all = "All", yours = "Yours", apps = "Apps", macOS = "macOS" }

    var body: some View {
        let dd = ProcessKinds.devdashFamily(model.rows)
        let list = rows(dd)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                PageTitle(icon: "list.bullet.rectangle", title: "Processes",
                          line: "\(model.rows.count) running. Updates every 3 seconds. Click one for details.")
                HStack(spacing: 10) {
                    SearchBox(text: $search, prompt: "Name or PID").frame(maxWidth: 260)
                    Picker("", selection: $filter) { ForEach(Filter.allCases, id: \.self) { Text($0.rawValue) } }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                    Spacer()
                    Picker("Sort", selection: $model.processSort) { ForEach(ProcSort.allCases) { Text($0.rawValue).tag($0) } }
                        .fixedSize()
                }
            }
            .padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 12)
            header
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(list) { p in
                        ProcLine(p: p, kind: ProcKind.of(p, model: model, devdash: dd), selected: model.selectedPID == p.id)
                            .onTapGesture { model.selectedPID = model.selectedPID == p.id ? nil : p.id }
                    }
                }
            }
        }
        .onAppear { model.start() }
        .onDisappear { model.stop() }
    }

    private var header: some View {
        HStack(spacing: 0) {
            Text("Name").frame(maxWidth: .infinity, alignment: .leading)
            Text("Kind").frame(width: 110, alignment: .leading)
            Text("CPU").frame(width: 70, alignment: .trailing)
            Text("Memory").frame(width: 90, alignment: .trailing)
            Text("Disk").frame(width: 80, alignment: .trailing)
            Text("Threads").frame(width: 70, alignment: .trailing)
        }
        .font(.caption.weight(.semibold)).foregroundColor(.secondary)
        .padding(.horizontal, 24).padding(.vertical, 6)
    }

    private func rows(_ dd: Set<Int32>) -> [ProcRow] {
        let q = search.trimmingCharacters(in: .whitespaces)
        let inApps = Set(model.apps.flatMap(\.pids))
        return model.rows
            .filter { q.isEmpty || $0.name.localizedCaseInsensitiveContains(q) || String($0.id).hasPrefix(q) }
            .filter {
                switch filter {
                case .all: true
                case .apps: inApps.contains($0.id)
                case .yours: !ProcessKinds.isSystem($0)
                case .macOS: ProcessKinds.isSystem($0)
                }
            }
            .sorted {
                switch model.processSort {
                case .memory: $0.memMB > $1.memMB
                case .cpu: $0.cpu > $1.cpu
                case .disk: $0.diskMBps > $1.diskMBps
                case .threads: $0.threads > $1.threads
                case .name: $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                }
            }
    }
}

private struct ProcLine: View {
    let p: ProcRow
    let kind: ProcKind
    let selected: Bool

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 8) {
                ProcIcon(pid: p.id, path: p.path).frame(width: 18, height: 18)
                Text(ProcessKinds.displayName(p)).lineLimit(1).truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(kind.label).font(.caption).foregroundColor(kind.color).lineLimit(1).frame(width: 110, alignment: .leading)
            Text(MonitorFormat.cpu(p.cpu)).frame(width: 70, alignment: .trailing)
            Text(MonitorFormat.mem(p.memMB)).frame(width: 90, alignment: .trailing)
            Text(p.diskMBps > 0.01 ? MonitorFormat.rate(p.diskMBps) : "–").frame(width: 80, alignment: .trailing)
            Text(String(p.threads)).frame(width: 70, alignment: .trailing)
        }
        .font(.callout.monospacedDigit())
        .padding(.horizontal, 24).padding(.vertical, 5)
        .background(selected ? Color.accentColor.opacity(0.18) : Color.clear)
        .contentShape(Rectangle())
        .pointerStyle(.link)
    }
}

/// The app's icon for app processes, the file's icon otherwise.
struct ProcIcon: View {
    let pid: Int32
    let path: String
    var body: some View {
        if let icon = NSRunningApplication(processIdentifier: pid)?.icon {
            Image(nsImage: icon).resizable()
        } else if !path.isEmpty {
            Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable()
        } else {
            Image(systemName: "gearshape").foregroundColor(.secondary)
        }
    }
}

// MARK: - Process details panel

struct ProcPanel: View {
    let pid: Int32
    @ObservedObject private var model = MonitorModel.shared
    @State private var details: ProcessDetails?
    @State private var confirm: (force: Bool, app: Bool)?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let p = model.row(pid) {
                let kind = ProcKind.of(p, model: model, devdash: ProcessKinds.devdashFamily(model.rows))
                HStack(spacing: 10) {
                    ProcIcon(pid: p.id, path: p.path).frame(width: 32, height: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ProcessKinds.displayName(p)).font(.headline).lineLimit(2)
                        Text("PID \(String(p.id)) · \(kind.label)").font(.caption).foregroundColor(.secondary)
                    }
                    Spacer()
                    Button { model.selectedPID = nil } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.plain).pointerStyle(.link).tip("Close")
                }
                PanelCard("Now", icon: "waveform.path.ecg", value: "") {
                    stat("CPU", MonitorFormat.cpu(p.cpu))
                    stat("Memory", MonitorFormat.mem(p.memMB))
                    stat("Disk", MonitorFormat.rate(p.diskMBps))
                    stat("Threads", String(p.threads))
                }
                if let d = details {
                    PanelCard("About", icon: "info.circle", value: "") {
                        if let u = d.user { stat("User", u) }
                        if let s = d.started { stat("Started", s.formatted(date: .abbreviated, time: .shortened)) }
                        if let pp = d.parent { stat("Parent", "\(model.row(pp)?.name ?? "PID") \(String(pp))") }
                        if let path = d.path {
                            Text(path).font(.caption.monospaced()).foregroundColor(.secondary).textSelection(.enabled).lineLimit(4)
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
                                .controlSize(.small)
                        }
                    }
                }
                actions(p, kind)
                Spacer()
            } else {
                Text("This process has ended.").foregroundColor(.secondary)
                Button("Close") { model.selectedPID = nil }
                Spacer()
            }
        }
        .padding(20)
        .task(id: pid) { details = ProcessDetails.read(pid) }
        .confirmAlert(confirmTitle, isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }),
                      message: confirmMessage, word: confirm?.app == true ? "quit" : "stop",
                      action: confirm?.force == true ? "Force" : (confirm?.app == true ? "Quit" : "Stop")) {
            guard let c = confirm else { return }
            if c.app, let a = model.owningApp(pid) { model.quit(app: a.id, force: c.force) } else { model.stop(process: pid, force: c.force) }
        }
    }

    @ViewBuilder
    private func actions(_ p: ProcRow, _ kind: ProcKind) -> some View {
        switch kind {
        case .app(let name):
            HStack {
                Button("Quit \(name)") { confirm = (false, true) }.buttonStyle(.borderedProminent)
                Button("Force Quit") { confirm = (true, true) }
            }
            Text("Quits the whole app and its helpers, like Cmd-Q.").font(.caption).foregroundColor(.secondary)
        case .yours:
            if let w = ProcessKinds.warning(p) { Notice(w, color: .orange, icon: "exclamationmark.triangle.fill") }
            HStack {
                Button("Stop") { confirm = (false, false) }.buttonStyle(.borderedProminent)
                Button("Force Stop") { confirm = (true, false) }
            }
        case .devdash:
            Text("Started by DevDash. Stop it from Service Manager or Scripts.").font(.callout).foregroundColor(.secondary)
        case .system:
            Text("Part of macOS. DevDash does not stop it.").font(.callout).foregroundColor(.secondary)
        }
    }

    private var confirmTitle: String {
        guard let c = confirm else { return "" }
        let name = c.app ? (model.owningApp(pid)?.name ?? "app") : (model.row(pid)?.name ?? "process")
        return "\(c.force ? "Force " : "")\(c.app ? "quit" : "stop") \(name)?"
    }

    private var confirmMessage: String {
        guard let c = confirm else { return "" }
        if c.app { return c.force ? "Closes it at once. Unsaved work is lost." : "Asks it to quit. It may ask to save first." }
        return c.force ? "Stops it at once (SIGKILL). It cannot clean up." : "Asks it to stop (SIGTERM). Unsaved work in it may be lost."
    }

    private func stat(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value).monospacedDigit().lineLimit(1).truncationMode(.middle)
        }
        .font(.subheadline)
    }
}

// MARK: - Free Up Memory

struct FreeUpPage: View {
    @ObservedObject private var model = MonitorModel.shared
    @ObservedObject private var monitor = ResourceMonitorState.shared.monitor
    @State private var pickedApps: Set<Int32> = []
    @State private var pickedProcs: Set<Int32> = []
    @State private var confirming = false
    @State private var showIdle = false

    /// Active = using some CPU now. Idle ones are hidden unless asked for.
    /// Opened from the CPU page: show where CPU goes and sort by it. Otherwise memory.
    private var byCPU: Bool { model.processSort == .cpu }
    private var apps: [AppGroup] {
        model.apps.filter { showIdle || $0.cpu >= 0.1 }.sorted { byCPU ? $0.cpu > $1.cpu : $0.memMB > $1.memMB }
    }
    private var procs: [ProcRow] {
        model.background.filter { showIdle || $0.cpu >= 0.1 }.sorted { byCPU ? $0.cpu > $1.cpu : $0.memMB > $1.memMB }
    }
    private var pickedCPU: Double {
        model.apps.filter { pickedApps.contains($0.id) }.reduce(0) { $0 + $1.cpu }
            + model.background.filter { pickedProcs.contains($0.id) }.reduce(0) { $0 + $1.cpu }
    }
    private var idleCount: Int {
        model.apps.filter { $0.cpu < 0.1 }.count + model.background.filter { $0.cpu < 0.1 }.count
    }

    private var pickedMB: Double {
        model.apps.filter { pickedApps.contains($0.id) }.reduce(0) { $0 + $1.memMB }
            + model.background.filter { pickedProcs.contains($0.id) }.reduce(0) { $0 + $1.memMB }
    }
    private var pickedCount: Int { pickedApps.count + pickedProcs.count }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    PageTitle(icon: "paintbrush.fill", title: "Clean Up",
                              line: "Apps you opened and processes you started. macOS's own are not listed.")
                    if let m = monitor.history.last {
                        if byCPU { CPUMap(m: m, apps: model.apps, background: model.background, cores: max(1, model.cores.count)) }
                        else { MemoryMap(m: m, apps: model.apps, background: model.background) }
                    }
                    HStack {
                        Toggle("Show idle (\(idleCount))", isOn: $showIdle).toggleStyle(.switch).controlSize(.small)
                        Text("Idle: no CPU use right now.").font(.caption).foregroundColor(.secondary)
                    }
                    section("Apps", "Each with its helper processes.") {
                        ForEach(apps) { a in
                            row(on: pickedApps.contains(a.id), icon: AnyView(ProcIcon(pid: a.id, path: a.bundlePath)),
                                name: a.name, detail: a.pids.count > 1 ? "\(a.pids.count) processes" : nil,
                                mem: a.memMB, cpu: a.cpu) { toggle(&pickedApps, a.id) }
                                .contextMenu {
                                    Button("Quit \(a.name)") { model.quit(app: a.id, force: false) }
                                    Button("Force Quit") { model.quit(app: a.id, force: true) }
                                }
                        }
                    }
                    section("Background", "Started by you or your tools, not apps. Over 30 MB.") {
                        if procs.isEmpty {
                            Text("None.").foregroundColor(.secondary).padding(.vertical, 6)
                        }
                        ForEach(procs) { p in
                            row(on: pickedProcs.contains(p.id), icon: AnyView(ProcIcon(pid: p.id, path: p.path)),
                                name: ProcessKinds.displayName(p), detail: ProcessKinds.warning(p) ?? shortPath(p.path),
                                warn: ProcessKinds.warning(p) != nil, mem: p.memMB, cpu: p.cpu) { toggle(&pickedProcs, p.id) }
                                .contextMenu {
                                    Button("Stop") { model.stop(process: p.id, force: false) }
                                    Button("Force Stop") { model.stop(process: p.id, force: true) }
                                    Button("Details") { model.selectedPID = p.id }
                                }
                        }
                    }
                }
                .padding(24)
            }
            Divider()
            HStack {
                Text(pickedCount == 0 ? "Pick what to close."
                     : "\(pickedCount) picked · about \(MonitorFormat.mem(pickedMB)) and \(MonitorFormat.cpu(pickedCPU)) CPU")
                    .foregroundColor(.secondary)
                Spacer()
                if pickedCount > 0 { Button("Clear") { pickedApps = []; pickedProcs = [] } }
                Button("Quit Picked") { confirming = true }
                    .buttonStyle(.borderedProminent)
                    .disabled(pickedCount == 0)
            }
            .padding(.horizontal, 24).padding(.vertical, 12)
        }
        .onAppear { model.start() }
        .onDisappear { model.stop() }
        .confirmAlert("Quit \(pickedCount) item\(pickedCount == 1 ? "" : "s")?", isPresented: $confirming,
                      message: "Apps are asked to quit, so they can save. Background processes are asked to stop. Frees about \(MonitorFormat.mem(pickedMB)).",
                      word: "quit", action: "Quit") {
            for a in pickedApps { model.quit(app: a, force: false) }
            for p in pickedProcs { model.stop(process: p, force: false) }
            model.message = "Closing \(pickedCount). Frees about \(MonitorFormat.mem(pickedMB))."
            pickedApps = []; pickedProcs = []
        }
    }

    private func toggle(_ set: inout Set<Int32>, _ id: Int32) {
        if set.contains(id) { set.remove(id) } else { set.insert(id) }
    }

    private func shortPath(_ p: String) -> String? {
        guard !p.isEmpty else { return nil }
        return p.replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~")
    }

    private func section<C: View>(_ title: String, _ line: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title).font(.headline)
                Text(line).font(.caption).foregroundColor(.secondary)
            }
            VStack(spacing: 0) { content() }
                .padding(.horizontal, 12).padding(.vertical, 4)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private func row(on: Bool, icon: AnyView, name: String, detail: String?, warn: Bool = false,
                     mem: Double, cpu: Double, tap: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            CheckBox(on: on, size: 18)
            icon.frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).lineLimit(1)
                if let detail {
                    Text(detail).font(.caption).foregroundColor(warn ? .orange : .secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: 12)
            Text(MonitorFormat.cpu(cpu)).font(.callout.monospacedDigit()).foregroundColor(.secondary).frame(width: 60, alignment: .trailing)
            Text(MonitorFormat.mem(mem)).font(.callout.monospacedDigit().weight(.medium)).frame(width: 80, alignment: .trailing)
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .pointerStyle(.link)
        .onTapGesture(perform: tap)
    }
}

// MARK: - Memory map

/// Where the memory goes, as one full-width bar: each open app, your background processes, macOS and caches, free.
struct MemoryMap: View {
    let m: SystemMetrics
    let apps: [AppGroup]
    let background: [ProcRow]

    var body: some View {
        var parts: [ShareBar.Part] = apps.prefix(8).enumerated().map { i, a in ShareBar.Part(name: a.name, value: a.memMB / 1024, color: ShareBar.palette[i]) }
        let otherApps = apps.dropFirst(8).reduce(0) { $0 + $1.memMB } / 1024
        if otherApps > 0.05 { parts.append(.init(name: "Other apps", value: otherApps, color: .gray)) }
        let bg = background.reduce(0) { $0 + $1.memMB } / 1024
        if bg > 0.05 { parts.append(.init(name: "Your background", value: bg, color: .brown)) }
        let counted = parts.reduce(0) { $0 + $1.value }
        parts.append(.init(name: "macOS and caches", value: max(0, m.memoryUsedGB - counted), color: Color.white.opacity(0.25)))
        parts.append(.init(name: "Free", value: max(0, m.memoryTotalGB - m.memoryUsedGB), color: Color.white.opacity(0.06)))
        return ShareBar(title: "Where memory goes",
                        summary: String(format: "%.1f GB used of %.0f GB · pressure %@", m.memoryUsedGB, m.memoryTotalGB,
                                        m.memoryPressure >= 4 ? "critical" : m.memoryPressure >= 2 ? "high" : "normal"),
                        warn: m.memoryPressure >= 2, parts: parts, total: m.memoryTotalGB, format: { String(format: "%.1f GB", $0) })
    }
}

/// Where the CPU goes now, as a share of the whole machine (all cores).
struct CPUMap: View {
    let m: SystemMetrics
    let apps: [AppGroup]
    let background: [ProcRow]
    let cores: Int

    var body: some View {
        let n = Double(cores)
        var parts: [ShareBar.Part] = apps.sorted { $0.cpu > $1.cpu }.prefix(8).enumerated()
            .map { i, a in ShareBar.Part(name: a.name, value: a.cpu / n, color: ShareBar.palette[i]) }
        let otherApps = apps.sorted { $0.cpu > $1.cpu }.dropFirst(8).reduce(0) { $0 + $1.cpu } / n
        if otherApps > 0.05 { parts.append(.init(name: "Other apps", value: otherApps, color: .gray)) }
        let bg = background.reduce(0) { $0 + $1.cpu } / n
        if bg > 0.05 { parts.append(.init(name: "Your background", value: bg, color: .brown)) }
        let counted = parts.reduce(0) { $0 + $1.value }
        parts.append(.init(name: "macOS and others", value: max(0, m.cpuUsagePercent - counted), color: Color.white.opacity(0.25)))
        parts.append(.init(name: "Idle", value: max(0, 100 - max(m.cpuUsagePercent, counted)), color: Color.white.opacity(0.06)))
        return ShareBar(title: "Where CPU goes", summary: String(format: "%.0f%% busy across %d cores", m.cpuUsagePercent, cores),
                        warn: m.cpuUsagePercent >= 85, parts: parts, total: 100, format: { String(format: "%.1f%%", $0) })
    }
}

/// One bar split into coloured parts, with a key under it.
struct ShareBar: View {
    struct Part { let name: String; let value: Double; let color: Color }
    static let palette: [Color] = [.blue, .teal, .green, .yellow, .orange, .pink, .purple, .indigo, .mint, .cyan]

    let title: String
    let summary: String
    let warn: Bool
    let parts: [Part]
    let total: Double
    let format: (Double) -> String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title).font(.subheadline.weight(.semibold))
                Spacer()
                Text(summary).font(.caption.monospacedDigit()).foregroundColor(warn ? .orange : .secondary)
            }
            GeometryReader { g in
                HStack(spacing: 2) {
                    ForEach(Array(parts.enumerated()), id: \.offset) { _, p in
                        Rectangle().fill(p.color)
                            .frame(width: max(2, (g.size.width - CGFloat(parts.count) * 2) * p.value / max(0.0001, total)))
                            .help("\(p.name): \(format(p.value))")
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            .frame(height: 34)
            FlowLayout(spacing: 12) {
                ForEach(Array(parts.enumerated()), id: \.offset) { _, p in
                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 2).fill(p.color).frame(width: 10, height: 10)
                        Text(p.name).font(.caption)
                        Text(format(p.value)).font(.caption.monospacedDigit()).foregroundColor(.secondary)
                    }
                }
            }
        }
        .padding(14)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
    }
}

// MARK: - DevDash page

/// DevDash and the processes it started (services, scripts, helpers): a honeycomb strip, charts below.
struct DevDashPage: View {
    @ObservedObject private var model = MonitorModel.shared
    @ObservedObject private var services = ServiceManagerState.shared
    @State private var started: Date?

    var body: some View {
        let dd = ProcessKinds.devdashFamily(model.rows)
        let mine = model.rows.filter { dd.contains($0.id) }
        let h = model.devdashHistory
        let now = h.last
        let cells: [AnyView] = [
                AnyView(HexGauge(icon: "clock", title: "Running for", value: started.map(age) ?? "–", color: .cyan)),
                AnyView(HexGauge(icon: "cpu", title: "CPU", value: MonitorFormat.cpu(now?.cpu ?? 0),
                                 fraction: min(1, (now?.cpu ?? 0) / 100), color: .blue)),
                AnyView(HexGauge(icon: "internaldrive", title: "Disk I/O", value: MonitorFormat.rate(mine.reduce(0) { $0 + $1.diskMBps }),
                                 color: .indigo)),
                AnyView(HexGauge(icon: "memorychip", title: "Memory", value: MonitorFormat.mem(now?.memMB ?? 0),
                                 fraction: min(1, (now?.memMB ?? 0) / 4096), color: .cyan)),
                AnyView(HexGauge(icon: "square.stack.3d.up", title: "Processes", value: String(mine.count), color: .orange)),
                AnyView(HexGauge(icon: "gearshape.2", title: "Services on",
                                 value: String(services.manager.servicesList.filter(\.isRunning).count), color: .green)),
                AnyView(HexGauge(icon: "line.3.horizontal", title: "Threads", value: String(mine.reduce(0) { $0 + $1.threads }), color: .gray)),
            ]
        FillPage {
            title
            HiveBand(rows: [cells], cellHeight: 160, halfEdges: true)
            ChartPair(a: cpuChart(h, height: nil).frame(minHeight: 170, maxHeight: 260), b: memChart(h, height: nil).frame(minHeight: 170, maxHeight: 260))
        }
        .onAppear { model.start(); started = ProcessDetails.read(ProcessInfo.processInfo.processIdentifier).started }
        .onDisappear { model.stop() }
    }

    private var title: PageTitle {
        PageTitle(icon: "hexagon", title: "DevDash",
                  line: "DevDash and what it started: services, scripts and helpers. Every 3 seconds while open.")
    }

    private func cpuChart(_ h: [(cpu: Double, memMB: Double)], height: CGFloat?) -> HistoryChart {
        HistoryChart(title: "CPU", unit: "%", maxY: nil, series: [("CPU", .blue, h.map(\.cpu))], step: 3, height: height)
    }

    private func memChart(_ h: [(cpu: Double, memMB: Double)], height: CGFloat?) -> HistoryChart {
        HistoryChart(title: "Memory", unit: "GB", maxY: nil, series: [("Memory", .cyan, h.map { $0.memMB / 1024 })], step: 3, height: height)
    }

    private func age(_ d: Date) -> String {
        let s = Int(Date().timeIntervalSince(d))
        return s >= 86_400 ? "\(s / 86_400)d \(s % 86_400 / 3600)h" : s >= 3600 ? "\(s / 3600)h \(s % 3600 / 60)m" : "\(s / 60)m"
    }
}
