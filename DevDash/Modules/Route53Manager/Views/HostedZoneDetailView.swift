//
//  HostedZoneDetailView.swift
//  DevDash
//
//  One hosted zone: summary and action tiles on top, the records as a full-width list,
//  and a right side panel for the picked record (or the zone's change history).
//

import SwiftUI

struct HostedZoneDetailView: View {
    @ObservedObject var state = Route53ManagerState.shared
    let zoneId: UUID

    private enum Filter: String, CaseIterable { case all = "All", linked = "Linked", manual = "Manual", errors = "Errors" }
    private enum Panel: Equatable { case record(UUID), history }

    @State private var filter: Filter = .all
    @State private var search = ""
    @State private var panel: Panel?
    @State private var showUpdate = false
    @State private var showRemoveRecord = false

    private var manager: Route53Manager { state.manager }

    // Read live data from the manager, not the selection snapshot
    private var zone: HostedZone? {
        manager.zones.first(where: { $0.id == zoneId })
    }

    var body: some View {
        if let zone {
            HStack(spacing: 0) {
                list(zone)
                if let panel {
                    Divider()
                    panelView(panel, zone)
                        .frame(width: 460)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .sheet(isPresented: $state.showingAddRecord) {
                DNSRecordFormView(zone: zone, record: nil)
            }
            .sheet(item: $state.recordToEdit) { record in
                DNSRecordFormView(zone: zone, record: record)
            }
            .sheet(item: $state.recordToSetIP) { record in
                SetIPView(record: record) { ip in
                    run { await manager.prepareChange(zone: zone, record: record, newIP: ip, source: "Manual") }
                }
            }
            // A change is live on AWS: the user types "update" to confirm it.
            .confirmAlert("Update DNS Record?", isPresented: $showUpdate,
                          message: updateMessage, word: "update", action: "Update") {
                if let change = state.pendingChange {
                    state.pendingChange = nil
                    Task { await manager.apply(change) }
                }
            }
            .onChange(of: state.pendingChange?.id) { _, id in showUpdate = id != nil }
            .onChange(of: showUpdate) { _, on in
                if !on { DispatchQueue.main.async { state.pendingChange = nil } }
            }
            .confirmAlert("Remove Record?", isPresented: $showRemoveRecord,
                          message: "Remove '\(state.recordToDelete?.name ?? "")' from DevDash? The record in Route 53 is not changed.",
                          word: "delete", action: "Remove") {
                if let record = state.recordToDelete {
                    if panel == .record(record.id) { open(nil) }
                    manager.deleteRecord(id: record.id, from: zone.id)
                }
                state.recordToDelete = nil
            }
            .onChange(of: state.recordToDelete?.id) { _, id in showRemoveRecord = id != nil }
            .onChange(of: showRemoveRecord) { _, on in
                if !on { DispatchQueue.main.async { state.recordToDelete = nil } }
            }
            .onChange(of: zone.records.map(\.id)) { _, ids in
                if case .record(let id) = panel, !ids.contains(id) { panel = nil }
            }
        }
    }

    private var updateMessage: String {
        guard let c = state.pendingChange else { return "" }
        return "\(c.record.name)\n\n\(c.oldIP)  →  \(c.newIP)\n\nSource: \(c.source) · TTL \(c.ttl)s (unchanged)\n\nThis changes the live record in Route 53."
    }

    /// Run a prepare step and, if it returns a change, ask the user to confirm it.
    private func run(_ prepare: @escaping () async -> PendingDNSChange?) {
        Task {
            if let change = await prepare() {
                state.pendingChange = change
            }
        }
    }

    private func open(_ p: Panel?) {
        withAnimation(.easeInOut(duration: 0.18)) { panel = p }
    }

    // MARK: - Header

    private func header(_ zone: HostedZone) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 24) {
                summary(zone).fixedSize()
                Spacer(minLength: 16)
                HStack(spacing: 10) { tiles(zone) }
            }
            VStack(alignment: .leading, spacing: 18) {
                summary(zone)
                FlowLayout(spacing: 10) { tiles(zone) }
            }
        }
    }

    private func summary(_ zone: HostedZone) -> some View {
        let linked = zone.records.filter { $0.link != nil }.count
        let errors = zone.records.filter { $0.error != nil }.count
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "network").foregroundColor(.accentColor)
                Text(zone.name).font(.title2.weight(.semibold)).lineLimit(1).textSelection(.enabled)
            }
            ChipRow(chips: [
                ("\(zone.records.count) record\(zone.records.count == 1 ? "" : "s")", .secondary),
                linked > 0 ? ("\(linked) linked to EC2", .secondary) : nil,
                errors > 0 ? ("\(errors) with errors", .red) : nil,
            ].compactMap { $0 })
            HStack(spacing: 6) {
                Text(zone.zoneId).font(.system(.callout, design: .monospaced))
                Text("·")
                Text("Profile \(zone.awsProfile)")
            }
            .font(.callout).foregroundColor(.secondary).lineLimit(1)
        }
    }

    @ViewBuilder
    private func tiles(_ zone: HostedZone) -> some View {
        tile("Add Record", "plus", tint: .accentColor) { state.showingAddRecord = true }
        tile("History", "clock.arrow.circlepath", on: panel == .history) { open(panel == .history ? nil : .history) }
        tile("Copy ID", "doc.on.doc") {
            copyToPasteboard(zone.zoneId)
            state.toastQueue.enqueue(message: "Copied \(zone.zoneId)")
        }
        tile("Edit Zone", "pencil") { state.zoneToEdit = zone }
        tile("Remove", "trash", tint: .red) { state.zoneToDelete = zone }
    }

    private func tile(_ title: String, _ icon: String, tint: Color? = nil, on: Bool = false, _ action: @escaping () -> Void) -> some View {
        ActionTile(title, icon, tint: on ? .accentColor : tint, action: action)
            .frame(width: 88)
            .background(on ? Color.accentColor.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - Records list

    private func matches(_ r: DNSRecord, _ f: Filter) -> Bool {
        switch f {
        case .all: true
        case .linked: r.link != nil
        case .manual: r.link == nil
        case .errors: r.error != nil
        }
    }

    private func rows(_ zone: HostedZone) -> [DNSRecord] {
        zone.records.filter { r in
            guard matches(r, filter) else { return false }
            guard !search.isEmpty else { return true }
            let linkedName = manager.linkedInstance(for: r)?.instance.name ?? ""
            return [r.name, r.lastKnownIP ?? "", linkedName].contains { $0.localizedCaseInsensitiveContains(search) }
        }
    }

    private var selectedId: UUID? { if case .record(let id) = panel { id } else { nil } }

    private func move(_ by: Int, _ zone: HostedZone) {
        let list = rows(zone)
        let i = selectedId.flatMap { id in list.firstIndex { $0.id == id } }
        if let j = stepIndex(i, by: by, count: list.count) { open(.record(list[j].id)) }
    }

    private func list(_ zone: HostedZone) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    header(zone)
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 12) {
                            SearchBox(text: $search, prompt: "Find a record, IP or instance", shortcut: true,
                                      onMove: { move($0, zone) },
                                      onSubmit: { if panel == nil { move(1, zone) } },
                                      onEscape: { open(nil) })
                            Picker(selection: $filter) {
                                ForEach(Filter.allCases, id: \.self) { f in
                                    Text("\(f.rawValue) (\(zone.records.filter { matches($0, f) }.count))").tag(f)
                                }
                            } label: { EmptyView() }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .fixedSize()
                        }
                        recordRows(zone)
                    }
                }
                .padding(28)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .listKeys(move: { move($0, zone) },
                      enter: { if panel == nil { move(1, zone) } },
                      escape: { open(nil) })
            .onChange(of: selectedId) { _, id in if let id { withAnimation { proxy.scrollTo(id, anchor: .center) } } }
        }
    }

    @ViewBuilder
    private func recordRows(_ zone: HostedZone) -> some View {
        let list = rows(zone)
        VStack(alignment: .leading, spacing: 0) {
            if zone.records.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("No records yet").font(.headline)
                    Text("Add only the A records you want DevDash to update, e.g. *.v5.\(zone.name)")
                        .font(.callout).foregroundColor(.secondary)
                    Button { state.showingAddRecord = true } label: { Label("Add Record", systemImage: "plus") }
                        .buttonStyle(.bordered)
                }
                .padding(18)
            } else if list.isEmpty {
                Text("No record matches").foregroundColor(.secondary).padding(14)
            } else {
                ForEach(Array(list.enumerated()), id: \.element.id) { i, r in
                    if i > 0 { Divider().padding(.horizontal, 10) }
                    row(r).id(r.id)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(6)
        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))
    }

    private func row(_ r: DNSRecord) -> some View {
        let selected = selectedId == r.id
        let linked = manager.linkedInstance(for: r)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(r.name).font(.system(.body, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                    ChipRow(chips: [("A", .secondary)])
                }
                Group {
                    if r.link == nil {
                        Text("Set by hand")
                    } else if let linked {
                        Label("EC2 \(linked.instance.name)", systemImage: "link")
                    } else {
                        Label("Linked instance missing", systemImage: "link").foregroundColor(.orange)
                    }
                }
                .font(.caption).foregroundColor(.secondary).lineLimit(1)
            }
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 3) {
                if manager.busy[r.id] == true {
                    ProgressView().controlSize(.small)
                } else if r.error != nil {
                    Text("Error").font(.callout.weight(.medium)).foregroundColor(.red)
                } else if let ip = r.lastKnownIP {
                    Text(ip).font(.system(.callout, design: .monospaced))
                } else {
                    Text("Not checked").font(.callout).foregroundColor(.secondary)
                }
                Group {
                    if let date = r.lastChecked {
                        Text("Checked \(date.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated)))")
                    } else {
                        Text("Never checked")
                    }
                }
                .font(.caption).foregroundColor(.secondary)
            }
            Image(systemName: "chevron.right").font(.caption2).foregroundColor(.secondary.opacity(selected ? 1 : 0.4))
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .frame(minHeight: 52)
        .background(selected ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .pointerStyle(.link)
        .onTapGesture { open(selected ? nil : .record(r.id)) }
    }

    // MARK: - Panels

    @ViewBuilder
    private func panelView(_ p: Panel, _ zone: HostedZone) -> some View {
        switch p {
        case .record(let id):
            if let record = zone.records.first(where: { $0.id == id }) {
                RecordPanel(zone: zone, record: record, close: { open(nil) },
                            prepare: { run($0) })
                    .id(id)
            }
        case .history:
            ZoneHistoryPanel(zone: zone, close: { open(nil) })
        }
    }
}

// MARK: - Record panel

/// Details and actions for one record.
private struct RecordPanel: View {
    @ObservedObject var state = Route53ManagerState.shared
    let zone: HostedZone
    let record: DNSRecord
    let close: () -> Void
    let prepare: (@escaping () async -> PendingDNSChange?) -> Void

    private var manager: Route53Manager { state.manager }
    private var busy: Bool { manager.busy[record.id] == true }

    var body: some View {
        let linked = manager.linkedInstance(for: record)
        let history = manager.changeLog.filter { $0.zoneId == zone.id && $0.recordId == record.id }
        let linkChip: (String, Color) = record.link == nil ? ("Set by hand", .secondary)
            : linked == nil ? ("Link missing", .orange) : ("Linked to EC2", .accentColor)
        return SidePanel(icon: "network", title: record.name, subtitle: "A record in \(zone.name)", close: close) {
            ChipRow(chips: [("A", .secondary), linkChip, record.error != nil ? ("Error", .red) : nil].compactMap { $0 })

            ActionTiles {
                ActionTile("Check", "arrow.clockwise", disabled: busy) {
                    Task { await manager.check(zone: zone, record: record) }
                }
                ActionTile("Set IP", "square.and.pencil", disabled: busy) { state.recordToSetIP = record }
                if record.link != nil {
                    ActionTile("From EC2", "cloud", disabled: busy || linked == nil) {
                        prepare { await manager.prepareChangeFromEC2(zone: zone, record: record) }
                    }
                }
                ActionTile("Copy", "doc.on.doc") {
                    copyToPasteboard(record.name)
                    state.toastQueue.enqueue(message: "Copied \(record.name)")
                }
                ActionTile("Edit", "pencil", disabled: busy) { state.recordToEdit = record }
                ActionTile("Remove", "trash", tint: .red, disabled: busy) { state.recordToDelete = record }
            }

            if busy {
                TaskStatusView(state: .running("Reading Route 53"))
            } else if let error = record.error {
                TaskStatusView(state: .failed(error))
            }

            InfoBox {
                infoLine("Route 53 IP", record.lastKnownIP ?? "Not checked", mono: record.lastKnownIP != nil,
                         color: record.lastKnownIP == nil ? .secondary : .primary)
                Divider()
                infoLine("Last checked", record.lastChecked.map { $0.formatted(.relative(presentation: .named)) } ?? "Never",
                         color: record.lastChecked == nil ? .secondary : .primary)
                Divider()
                if record.link == nil {
                    infoLine("Linked EC2", "None", color: .secondary)
                } else if let linked {
                    infoLine("Linked EC2", linked.instance.name)
                    Divider()
                    infoLine("Instance IP", linked.instance.lastKnownIP ?? "Not fetched", mono: linked.instance.lastKnownIP != nil,
                             color: linked.instance.lastKnownIP == nil ? .secondary : .primary)
                } else {
                    infoLine("Linked EC2", "Removed from EC2 Manager", color: .orange)
                }
            }

            FoldBox("History", count: history.count, icon: "clock.arrow.circlepath") {
                if history.isEmpty {
                    Divider()
                    Text("No changes yet").font(.callout).foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                }
                ForEach(history) { e in
                    Divider()
                    HistoryRow(entry: e, showName: false)
                }
            }

            Text("Set IP and From EC2 read the live record first and ask before changing it. Remove only takes the record out of DevDash.")
                .font(.caption).foregroundColor(.secondary)
        }
    }
}

// MARK: - History panel

/// Every IP change DevDash made in this zone, newest first.
private struct ZoneHistoryPanel: View {
    @ObservedObject var state = Route53ManagerState.shared
    let zone: HostedZone
    let close: () -> Void

    var body: some View {
        let entries = state.manager.changeLog.filter { $0.zoneId == zone.id }
        let failed = entries.filter { !$0.success }.count
        return SidePanel(icon: "clock.arrow.circlepath", title: "Change History", subtitle: zone.name, close: close) {
            ChipRow(chips: [
                ("\(entries.count) change\(entries.count == 1 ? "" : "s")", .secondary),
                failed > 0 ? ("\(failed) failed", .red) : nil,
            ].compactMap { $0 })
            InfoBox {
                if entries.isEmpty {
                    Text("No changes yet").font(.callout).foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                }
                ForEach(Array(entries.enumerated()), id: \.element.id) { i, e in
                    if i > 0 { Divider() }
                    HistoryRow(entry: e, showName: true)
                }
            }
        }
    }
}

private struct HistoryRow: View {
    let entry: IPChangeLogEntry
    let showName: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                if showName {
                    Text(entry.recordName).font(.system(.callout, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 8)
                ChipRow(chips: [entry.success ? ("Done", .green) : ("Failed", .red)])
            }
            Text("\(entry.oldIP ?? "none")  →  \(entry.newIP)").font(.system(.callout, design: .monospaced)).textSelection(.enabled)
            Text("\(entry.date.formatted(date: .abbreviated, time: .shortened)) · \(entry.source)")
                .font(.caption).foregroundColor(.secondary).lineLimit(1)
            if let error = entry.error {
                Text(error).font(.caption).foregroundColor(.red).lineLimit(3).textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14).padding(.vertical, 10)
    }
}
