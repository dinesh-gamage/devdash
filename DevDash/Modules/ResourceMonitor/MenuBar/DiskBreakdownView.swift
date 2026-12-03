//
//  DiskBreakdownView.swift
//  DevDash
//
//  What uses a volume's space: a donut of the biggest folders, tap a folder to go deeper.
//

import SwiftUI
import Charts
import AppKit

struct DiskBreakdownView: View {
    let volume: VolumeInfo
    let onBack: () -> Void
    @State private var trail: [URL] = []          // folders opened below the volume's top level
    @State private var entries: [Entry] = []
    @State private var scanning = false

    /// Sizes found this session, so going back is instant.
    private static var cache: [URL: Int64] = [:]
    private static let palette: [Color] = [.blue, .green, .orange, .red, .blue.opacity(0.55), .green.opacity(0.55), .orange.opacity(0.55), .red.opacity(0.55)]

    struct Entry: Identifiable {
        let id: String
        let url: URL?          // nil for "System & other"
        let name: String
        var size: Int64?
        let isFolder: Bool
        let denied: Bool
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Button { if trail.isEmpty { onBack() } else { trail.removeLast() } } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(.plain)
                    .pointerStyle(.link)
                    .tip(trail.isEmpty ? "Back to readings" : "Up one folder")
                Text(trail.last?.lastPathComponent ?? volume.name).font(.headline).lineLimit(1).truncationMode(.middle)
                Spacer()
                if scanning { ProgressView().controlSize(.small) }
            }
            if !trail.isEmpty {
                Text(trail.last!.path).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            }
            donut
            ScrollView {
                VStack(spacing: 6) { ForEach(Array(sorted.enumerated()), id: \.element.id) { i, e in row(e, color: color(i)) } }
            }
        }
        .padding(14)
        .task(id: trail) { await load() }
    }

    private var sorted: [Entry] { entries.sorted { ($0.size ?? -1) > ($1.size ?? -1) } }
    private var total: Int64 { entries.reduce(0) { $0 + ($1.size ?? 0) } }
    private func color(_ i: Int) -> Color { i < Self.palette.count ? Self.palette[i] : .gray }

    private var donut: some View {
        let s = sorted.filter { ($0.size ?? 0) > 0 }
        let top = Array(s.prefix(Self.palette.count))
        let rest = s.dropFirst(Self.palette.count).reduce(Int64(0)) { $0 + ($1.size ?? 0) }
        return Chart {
            ForEach(Array(top.enumerated()), id: \.element.id) { i, e in
                SectorMark(angle: .value("Size", e.size ?? 0), innerRadius: .ratio(0.62), angularInset: 1)
                    .foregroundStyle(color(i))
            }
            if rest > 0 {
                SectorMark(angle: .value("Size", rest), innerRadius: .ratio(0.62), angularInset: 1).foregroundStyle(.gray)
            }
            // At the volume's top level the free space is part of the ring, so the ring is the whole disk.
            if trail.isEmpty {
                SectorMark(angle: .value("Size", volume.freeBytes), innerRadius: .ratio(0.62), angularInset: 1)
                    .foregroundStyle(Color.secondary.opacity(0.2))
            }
        }
        .chartLegend(.hidden)
        .frame(height: 170)
        .overlay {
            VStack(spacing: 0) {
                Text(bytesText(total)).font(.title3.weight(.semibold).monospacedDigit())
                Text(trail.isEmpty ? "\(bytesText(volume.freeBytes)) free" : "in folder").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private func row(_ e: Entry, color: Color) -> some View {
        let largest = max(1, sorted.first?.size ?? 1)
        return Button { if e.isFolder, !e.denied, let url = e.url { trail.append(url) } } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Circle().fill(color).frame(width: 7, height: 7)
                    Image(systemName: e.url == nil ? "gearshape" : e.isFolder ? "folder" : "doc").foregroundStyle(.secondary)
                    Text(e.name).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if e.denied {
                        Label("No access", systemImage: "lock").labelStyle(.titleAndIcon).foregroundStyle(.secondary)
                    } else if let size = e.size {
                        Text(bytesText(size)).monospacedDigit().foregroundStyle(.secondary)
                    } else {
                        ProgressView().controlSize(.mini)
                    }
                    if e.isFolder && !e.denied { Image(systemName: "chevron.right").foregroundStyle(.tertiary) }
                }
                .font(.caption)
                GeometryReader { g in
                    Capsule().fill(color.opacity(0.8))
                        .frame(width: g.size.width * CGFloat(Double(e.size ?? 0) / Double(largest)))
                }
                .frame(height: 3)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerStyle(e.isFolder && !e.denied ? .link : nil)
        .contextMenu {
            if let url = e.url { Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) } }
        }
    }

    // MARK: Scanning

    private func load() async {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey]
        let children: [URL]
        if let folder = trail.last {
            children = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []
        } else if volume.isBoot {
            children = ["/Applications", NSHomeDirectory(), "/Library", "/opt", "/usr/local"]
                .map { URL(fileURLWithPath: $0) }.filter { fm.fileExists(atPath: $0.path) }
        } else {
            children = (try? fm.contentsOfDirectory(at: volume.url, includingPropertiesForKeys: keys)) ?? []
        }

        var list: [Entry] = []
        var toScan: [URL] = []
        for url in children {
            let v = try? url.resourceValues(forKeys: Set(keys))
            if v?.isSymbolicLink == true { continue }
            let isFolder = v?.isDirectory == true
            let denied = isFolder && (try? fm.contentsOfDirectory(atPath: url.path)) == nil
            let size: Int64? = isFolder ? Self.cache[url] : Int64(v?.totalFileAllocatedSize ?? 0)
            if isFolder, !denied, size == nil { toScan.append(url) }
            let name = url.path == NSHomeDirectory() ? "Home" : trail.isEmpty && volume.isBoot ? url.path : url.lastPathComponent
            list.append(Entry(id: url.path, url: url, name: name, size: denied ? nil : size, isFolder: isFolder, denied: denied))
        }
        entries = list
        addSystemRemainder()

        scanning = !toScan.isEmpty
        await withTaskGroup(of: (URL, Int64).self) { group in
            for url in toScan { group.addTask { (url, await Self.allocatedSize(url)) } }
            for await (url, size) in group {
                guard !Task.isCancelled else { break }
                Self.cache[url] = size
                if let i = entries.firstIndex(where: { $0.url == url }) { entries[i].size = size }
            }
        }
        guard !Task.isCancelled else { return }
        scanning = false
        addSystemRemainder()
    }

    /// At the boot volume's top level, whatever the listed folders don't cover is macOS, caches, snapshots, etc.
    private func addSystemRemainder() {
        entries.removeAll { $0.url == nil }
        guard trail.isEmpty, volume.isBoot, entries.allSatisfy({ $0.size != nil || $0.denied }) else { return }
        let rest = volume.usedBytes - total
        if rest > 0 { entries.append(Entry(id: "system", url: nil, name: "System & other", size: rest, isFolder: false, denied: false)) }
    }

    /// Space the folder really takes on disk. Stops early when the scan is cancelled.
    @concurrent nonisolated private static func allocatedSize(_ url: URL) async -> Int64 {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .totalFileAllocatedSizeKey]
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys), options: [],
                                                      errorHandler: { _, _ in true }) else { return 0 }
        var total: Int64 = 0
        while let f = e.nextObject() as? URL {
            if Task.isCancelled { return total }
            if let v = try? f.resourceValues(forKeys: keys), v.isRegularFile == true { total += Int64(v.totalFileAllocatedSize ?? 0) }
        }
        return total
    }
}
