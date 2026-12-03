//
//  DiskUsageView.swift
//  DevDash
//
//  Storage › Disk Usage: what fills each volume. Donut of the biggest folders on the left,
//  the folder list on the right; click a folder to go deeper. Same data as the menu bar breakdown.
//

import SwiftUI
import Charts
import AppKit

enum StorageSection: String { case usage, cleanup }

/// Picks the page for the selected sidebar row.
struct StorageRootView: View {
    @ObservedObject var state = StorageManagerState.shared

    var body: some View {
        switch state.section {
        case .usage: DiskUsageView()
        case .cleanup: StorageManagerDetailView()
        }
    }
}

struct DiskUsageView: View {
    @State private var volumes: [VolumeInfo] = VolumeInfo.all()
    @StateObject private var model = DiskBreakdownModel(volume: VolumeInfo.all().first { $0.isBoot } ?? VolumeInfo.all()[0])
    @State private var cursor: Int?
    @ObservedObject private var fda = FullDiskAccessManager.shared

    private typealias Entry = DiskBreakdownModel.Entry
    private var volume: VolumeInfo { model.volume }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 24) {
                        summary.fixedSize()
                        Spacer(minLength: 16)
                        HStack(spacing: 10) { tiles }
                    }
                    VStack(alignment: .leading, spacing: 18) {
                        summary
                        FlowLayout(spacing: 10) { tiles }
                    }
                }
                if fda.hasChecked && !fda.hasFullDiskAccess {
                    FullDiskAccessNotice(message: "Full Disk Access is off. Some folders show \"No access\" and are not counted.")
                }
                if volumes.count > 1 { volumeTabs }
                breadcrumb
                HStack(alignment: .top, spacing: 28) {
                    donut.frame(width: 300)
                    list
                }
            }
            .padding(.horizontal, 24).padding(.vertical, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: [model.volume.url] + model.trail) { await model.load() }
        .onChange(of: fda.hasFullDiskAccess) { _, on in if on { Task { await model.rescan() } } }
    }

    // MARK: Summary

    private var summary: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "chart.pie").foregroundColor(.blue)
                Text("Disk Usage").font(.title2.weight(.semibold))
            }
            ChipRow(chips: [
                (volume.name, .secondary),
                ("\(bytesText(volume.usedBytes)) used", volume.fraction > 0.9 ? .red : volume.fraction > 0.75 ? .orange : .secondary),
                ("\(bytesText(volume.freeBytes)) free", .green),
                ("\(bytesText(volume.totalBytes)) total", .secondary),
            ])
            Text(measuredLine)
                .font(.callout).foregroundColor(.secondary)
        }
    }

    private var measuredLine: String {
        if model.scanning { return "Measuring folders. Sizes are kept for today." }
        guard let at = DiskSizeCache.shared.measuredAt else { return "Click a folder to look inside. Sizes are kept for today." }
        return "Measured \(at.formatted(.relative(presentation: .named))). Kept for today. Measure Again to refresh."
    }

    @ViewBuilder
    private var tiles: some View {
        tile(model.scanning ? "Measuring" : "Measure Again", "arrow.clockwise", disabled: model.scanning) {
            Task { await model.rescan() }
        }
        tile("Finder", "folder") {
            NSWorkspace.shared.activateFileViewerSelecting([model.trail.last ?? volume.url])
        }
        tile("Clean Up", "trash") { StorageManagerState.shared.section = .cleanup }
    }

    private func tile(_ title: String, _ icon: String, disabled: Bool = false, _ action: @escaping () -> Void) -> some View {
        ActionTile(title, icon, disabled: disabled, action: action).frame(width: 88)
    }

    private var volumeTabs: some View {
        Picker("", selection: Binding(get: { volume.url }, set: { url in
            if let v = volumes.first(where: { $0.url == url }) { model.trail = []; model.volume = v }
        })) {
            ForEach(volumes) { v in Text(v.name).tag(v.url) }
        }
        .pickerStyle(.segmented).labelsHidden().fixedSize()
    }

    /// Volume › folder › folder, each part clickable.
    private var breadcrumb: some View {
        HStack(spacing: 6) {
            crumb(volume.name, depth: 0)
            ForEach(Array(model.trail.enumerated()), id: \.offset) { i, url in
                Image(systemName: "chevron.right").font(.caption).foregroundColor(.secondary)
                crumb(url.lastPathComponent, depth: i + 1)
            }
            Spacer(minLength: 8)
            if model.scanning {
                ProgressView().controlSize(.small)
                Text("Measuring").font(.callout).foregroundColor(.secondary)
            }
        }
        .font(.callout)
    }

    private func crumb(_ title: String, depth: Int) -> some View {
        let last = depth == model.trail.count
        return Text(title)
            .fontWeight(last ? .semibold : .regular)
            .foregroundColor(last ? .primary : .accentColor)
            .pointerStyle(last ? nil : .link)
            .onTapGesture { if !last { model.trail = Array(model.trail.prefix(depth)) } }
    }

    // MARK: Donut

    private var donut: some View {
        let s = model.sorted.filter { ($0.size ?? 0) > 0 }
        let top = Array(s.prefix(DiskBreakdownModel.palette.count))
        let rest = s.dropFirst(DiskBreakdownModel.palette.count).reduce(Int64(0)) { $0 + ($1.size ?? 0) }
        return Chart {
            ForEach(Array(top.enumerated()), id: \.element.id) { i, e in
                SectorMark(angle: .value("Size", e.size ?? 0), innerRadius: .ratio(0.62), angularInset: 1)
                    .foregroundStyle(model.color(i))
            }
            if rest > 0 {
                SectorMark(angle: .value("Size", rest), innerRadius: .ratio(0.62), angularInset: 1).foregroundStyle(.gray)
            }
            if model.trail.isEmpty {
                SectorMark(angle: .value("Size", volume.freeBytes), innerRadius: .ratio(0.62), angularInset: 1)
                    .foregroundStyle(Color.secondary.opacity(0.2))
            }
        }
        .chartLegend(.hidden)
        .frame(height: 300)
        .overlay {
            VStack(spacing: 2) {
                Text(bytesText(model.total)).font(.title2.weight(.semibold).monospacedDigit())
                Text(model.trail.isEmpty ? "\(bytesText(volume.freeBytes)) free" : "in this folder")
                    .font(.callout).foregroundColor(.secondary)
            }
        }
    }

    // MARK: List

    private var list: some View {
        let rows = model.sorted
        let largest = max(1, rows.first?.size ?? 1)
        return InfoBox {
            if rows.isEmpty {
                Text(model.scanning ? "Measuring" : "Empty folder").foregroundColor(.secondary).padding(14)
            }
            ForEach(Array(rows.enumerated()), id: \.element.id) { i, e in
                if i > 0 { Divider() }
                row(e, color: model.color(i), largest: largest, isCursor: cursor == i)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ e: Entry, color: Color, largest: Int64, isCursor: Bool) -> some View {
        let canOpen = e.isFolder && !e.denied && e.url != nil
        let share = model.total > 0 ? Double(e.size ?? 0) / Double(model.total) : 0
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Circle().fill(color).frame(width: 9, height: 9)
                Image(systemName: e.url == nil ? "gearshape" : e.isFolder ? "folder" : "doc").foregroundColor(.secondary)
                Text(e.name).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                if e.denied {
                    ChipRow(chips: [("No access", .secondary)])
                } else if let size = e.size {
                    Text(verbatim: "\(Int((share * 100).rounded()))%").font(.callout.monospacedDigit()).foregroundColor(.secondary)
                        .frame(width: 44, alignment: .trailing)
                    Text(bytesText(size)).font(.callout.weight(.semibold).monospacedDigit())
                        .frame(width: 90, alignment: .trailing)
                } else {
                    ProgressView().controlSize(.small)
                }
                if let url = e.url {
                    Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: { Image(systemName: "folder") }
                        .buttonStyle(.plain).foregroundColor(.secondary).pointerStyle(.link).tip("Show in Finder")
                }
                Image(systemName: "chevron.right").font(.caption).foregroundColor(.secondary).opacity(canOpen ? 1 : 0)
            }
            GeometryReader { g in
                Capsule().fill(color.opacity(0.8))
                    .frame(width: max(2, g.size.width * CGFloat(Double(e.size ?? 0) / Double(largest))))
            }
            .frame(height: 4)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(minHeight: 52)
        .background(isCursor && canOpen ? Color.accentColor.opacity(0.08) : .clear)
        .contentShape(Rectangle())
        .onHover { cursor = $0 ? model.sorted.firstIndex { $0.id == e.id } : nil }
        .pointerStyle(canOpen ? .link : nil)
        .onTapGesture { if canOpen, let url = e.url { model.trail.append(url) } }
    }
}
