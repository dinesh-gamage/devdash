//
//  DiskBreakdownView.swift
//  DevDash
//
//  What uses a volume's space: a donut of the biggest folders, tap a folder to go deeper.
//

import SwiftUI
import Charts
import Combine
import AppKit

/// What fills a volume: its biggest folders, sized on disk, with a trail of opened folders.
/// Shared by the menu bar breakdown and Storage › Disk Usage.
typealias DiskSizes = [String: Int64]

/// Folder sizes measured today, kept in Application Support so they survive a restart.
/// Thrown away the next day. Measure Again clears the folder being looked at.
@MainActor
final class DiskSizeCache {
    static let shared = DiskSizeCache()
    private struct Stored: Codable { var day: String; var measuredAt: Date; var sizes: DiskSizes }

    private var sizes: DiskSizes = [:]
    private(set) var measuredAt: Date?
    private let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("DevDash/disk-usage.json")

    private static func today() -> String { Date().formatted(.iso8601.year().month().day()) }

    private init() {
        if let data = try? Data(contentsOf: file), let s = try? JSONDecoder().decode(Stored.self, from: data), s.day == Self.today() {
            sizes = s.sizes
            measuredAt = s.measuredAt
        }
    }

    /// Today's size for a folder, if measured.
    func size(_ url: URL) -> Int64? {
        if let at = measuredAt, !Calendar.current.isDateInToday(at) { removeAll() }
        return sizes[url.path]
    }

    func store(_ new: DiskSizes) {
        sizes.merge(new) { _, n in n }
        measuredAt = Date()
    }

    func remove(under url: URL) {
        let base = url.path
        sizes = sizes.filter { $0.key != base && !$0.key.hasPrefix(base + "/") }
    }

    func removeAll() { sizes = [:]; measuredAt = nil; try? FileManager.default.removeItem(at: file) }

    func save() {
        guard let at = measuredAt else { return }
        let s = Stored(day: Self.today(), measuredAt: at, sizes: sizes)
        if let data = try? JSONEncoder().encode(s) { try? data.write(to: file, options: .atomic) }
    }
}

@MainActor
final class DiskBreakdownModel: ObservableObject {
    @Published var volume: VolumeInfo
    @Published var trail: [URL] = []          // folders opened below the volume's top level
    @Published private(set) var entries: [Entry] = []
    @Published private(set) var scanning = false

    /// Folder sizes, kept on disk for the day (DiskSizeCache). Reading them costs nothing.
    private static var cache: DiskSizeCache { .shared }
    static let palette: [Color] = [.blue, .green, .orange, .red, .blue.opacity(0.55), .green.opacity(0.55), .orange.opacity(0.55), .red.opacity(0.55)]

    struct Entry: Identifiable {
        let id: String
        let url: URL?          // nil for "System & other"
        let name: String
        var size: Int64?
        let isFolder: Bool
        let denied: Bool
    }

    init(volume: VolumeInfo) { self.volume = volume }

    var sorted: [Entry] { entries.sorted { ($0.size ?? -1) > ($1.size ?? -1) } }
    var total: Int64 { entries.reduce(0) { $0 + ($1.size ?? 0) } }
    func color(_ i: Int) -> Color { i < Self.palette.count ? Self.palette[i] : .gray }

    /// Forget sizes under the current folder and measure again.
    func rescan() async {
        let base = trail.last ?? volume.url
        if trail.isEmpty, volume.isBoot { Self.cache.removeAll() } else { Self.cache.remove(under: base) }
        if let v = VolumeInfo.all().first(where: { $0.url == volume.url }) { volume = v }
        await load()
    }

    // MARK: Scanning

    func load() async {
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
            let size: Int64? = isFolder ? Self.cache.size(url) : Int64(v?.totalFileAllocatedSize ?? 0)
            if isFolder, !denied, size == nil { toScan.append(url) }
            let name = url.path == NSHomeDirectory() ? "Home" : trail.isEmpty && volume.isBoot ? url.path : url.lastPathComponent
            list.append(Entry(id: url.path, url: url, name: name, size: denied ? nil : size, isFolder: isFolder, denied: denied))
        }
        entries = list
        addSystemRemainder()

        scanning = !toScan.isEmpty
        let jobs = toScan.map { ($0, Self.measure($0)) }
        await withTaskGroup(of: (URL, Int64?).self) { group in
            for (url, job) in jobs { group.addTask { (url, await job.value?[url.path]) } }
            for await (url, size) in group {
                guard !Task.isCancelled else { break }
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

    /// Folders being measured now, so the page, the menu bar and the warm-up share one walk.
    private static var running: [String: Task<DiskSizes?, Never>] = [:]

    /// Measures a folder in the background. The walk keeps going when the page that asked is closed,
    /// and its sizes are saved as soon as it ends.
    private static func measure(_ url: URL) -> Task<DiskSizes?, Never> {
        if let t = running[url.path] { return t }
        let t = Task(priority: .utility) { () -> DiskSizes? in
            let sizes = await allocatedSize(url)
            running[url.path] = nil
            if let sizes {
                cache.store(sizes)
                cache.save()
            }
            return sizes
        }
        running[url.path] = t
        return t
    }

    /// How deep below a measured folder the sizes of its subfolders are kept, so opening them needs no new walk.
    nonisolated private static let keepDepth = 4

    /// Space the folder and its subfolders (to `keepDepth`) take on disk, by path. One walk of the folder.
    /// nil when cancelled, so a half-measured size is never kept.
    @concurrent nonisolated private static func allocatedSize(_ url: URL) async -> DiskSizes? {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .totalFileAllocatedSizeKey]
        let root = url.standardizedFileURL.path
        var sizes: DiskSizes = [url.path: 0]
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys), options: [],
                                                      errorHandler: { _, _ in true }) else { return sizes }
        var total: Int64 = 0
        while let f = e.nextObject() as? URL {
            if Task.isCancelled { return nil }
            guard let v = try? f.resourceValues(forKeys: keys), v.isRegularFile == true else { continue }
            let n = Int64(v.totalFileAllocatedSize ?? 0)
            total += n
            // Add the file to each folder between the root and the file, up to keepDepth levels down.
            let path = f.path
            guard path.hasPrefix(root) else { continue }
            var dir = root
            let rest = path.dropFirst(root.count).split(separator: "/").dropLast()
            for part in rest.prefix(keepDepth) {
                dir += "/" + part
                sizes[dir, default: 0] += n
            }
        }
        sizes[url.path] = total
        return sizes
    }

    /// Fills the day's cache for the boot disk at low priority. Skipped when today's sizes are already there.
    static func warmUp() async {
        guard let boot = VolumeInfo.all().first(where: \.isBoot) else { return }
        let model = DiskBreakdownModel(volume: boot)
        await model.load()
    }
}

struct DiskBreakdownView: View {
    let onBack: () -> Void
    @StateObject private var model: DiskBreakdownModel

    init(volume: VolumeInfo, onBack: @escaping () -> Void) {
        self.onBack = onBack
        _model = StateObject(wrappedValue: DiskBreakdownModel(volume: volume))
    }

    private typealias Entry = DiskBreakdownModel.Entry
    private var volume: VolumeInfo { model.volume }
    private var trail: [URL] { model.trail }
    private var scanning: Bool { model.scanning }
    private var sorted: [Entry] { model.sorted }
    private var total: Int64 { model.total }
    private func color(_ i: Int) -> Color { model.color(i) }
    private static var palette: [Color] { DiskBreakdownModel.palette }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Button { if model.trail.isEmpty { onBack() } else { model.trail.removeLast() } } label: {
                    Image(systemName: "chevron.left").font(.callout.weight(.semibold)).frame(width: 22, height: 22).contentShape(Rectangle())
                }
                    .buttonStyle(.plain)
                    .pointerStyle(.link)
                    .tip(trail.isEmpty ? "Back to readings" : "Up one folder")
                Image(systemName: trail.isEmpty ? (volume.isInternal ? "internaldrive" : "externaldrive") : "folder")
                    .font(.callout).foregroundStyle(.secondary)
                Text(trail.last?.lastPathComponent ?? volume.name).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                Spacer()
                if scanning { ProgressView().controlSize(.small) }
            }
            if !trail.isEmpty {
                Text(trail.last!.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            }
            donut
                .padding(.vertical, 6)
            ScrollView {
                VStack(spacing: 9) { ForEach(Array(sorted.enumerated()), id: \.element.id) { i, e in row(e, color: color(i)) } }
                    .padding(12)
                    .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .padding(14)
        .controlSize(.regular)
        .task(id: model.trail) { await model.load() }
    }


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
        return Button { if e.isFolder, !e.denied, let url = e.url { model.trail.append(url) } } label: {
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
                    if e.isFolder && !e.denied { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary) }
                }
                .font(.subheadline)
                PanelBar(fraction: Double(e.size ?? 0) / Double(largest), color: color.opacity(0.8))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerStyle(e.isFolder && !e.denied ? .link : nil)
        .contextMenu {
            if let url = e.url { Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) } }
        }
    }
}
