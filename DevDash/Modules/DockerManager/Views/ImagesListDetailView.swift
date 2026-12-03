//
//  ImagesListDetailView.swift
//  DevDash
//
//  Created by Dinesh Gamage on 2026-02-25.
//
//  Images of one engine: summary and tiles on top, then a full-width list.
//  A row opens its details and actions in a side panel.
//

import SwiftUI

struct ImagesListDetailView: View {
    @ObservedObject var state = DockerManagerState.shared
    let engine: ContainerEngine

    @State private var panel: String?
    @State private var search = ""
    @State private var loading = false

    private var images: [ImageInfo] { state.manager.images[engine] ?? [] }
    private var engineRunning: Bool { state.isRunning(engine) }

    private var filtered: [ImageInfo] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return images }
        return images.filter { $0.id.lowercased().contains(q) || $0.imageId.lowercased().contains(q) }
    }

    var body: some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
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
                    if engineRunning {
                        imagesSection
                    } else {
                        EngineStoppedView(host: state.engineRuntime(engine))
                    }
                }
                .padding(.horizontal, 24).padding(.vertical, 20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let panel {
                Divider()
                sidePanel(panel)
                    .frame(width: 460)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.15), value: panel)
        .task {
            await refresh()
        }
        .onChange(of: engineRunning) { _, running in
            if running { Task { await refresh() } }
        }
    }

    private func refresh() async {
        loading = true
        await state.manager.refreshImages(engine)
        loading = false
    }

    // MARK: Summary and tiles

    private var summary: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "cube.fill").foregroundColor(.accentColor)
                Text("Images").font(.title2.weight(.semibold)).lineLimit(1)
            }
            ChipRow(chips: [
                (engine.hostName, .secondary),
                ("\(String(images.count)) image\(images.count == 1 ? "" : "s")", .secondary),
                engineRunning ? nil : ("\(engine.hostName) stopped", .red),
            ].compactMap { $0 })
            Text("Images stored in \(engine.hostName).")
                .font(.callout).foregroundColor(.secondary).lineLimit(1)
        }
    }

    @ViewBuilder
    private var tiles: some View {
        ActionTile(loading ? "Loading" : "Refresh", "arrow.clockwise", disabled: loading || !engineRunning) {
            Task { await refresh() }
        }
        .frame(width: 88)
        ActionTile("Containers", "shippingbox") { state.selectedSection = .containers(engine) }
            .frame(width: 88)
    }

    // MARK: Images

    private var imagesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    Text("Images").font(.callout.weight(.semibold))
                    Text(String(images.count)).font(.callout).foregroundColor(.secondary)
                }
                Spacer(minLength: 12)
                if images.count > 1 {
                    SearchBox(text: $search, prompt: "Search by name or ID", shortcut: true,
                              onMove: move, onSubmit: openFirst, onEscape: { panel = nil })
                        .frame(maxWidth: 320)
                }
            }
            InfoBox {
                if images.isEmpty {
                    Text(loading ? "Loading images." : "No images in \(engine.hostName).")
                        .font(.callout).foregroundColor(.secondary)
                        .padding(.horizontal, 14).frame(minHeight: 48)
                } else if filtered.isEmpty {
                    Text("No image matches '\(search)'.").font(.callout).foregroundColor(.secondary)
                        .padding(.horizontal, 14).frame(minHeight: 48)
                }
                ForEach(Array(filtered.enumerated()), id: \.element.id) { i, image in
                    if i > 0 { Divider().padding(.leading, 40) }
                    imageRow(image)
                }
            }
            .listKeys(move: move, enter: nil, escape: { panel = nil })
        }
    }

    private func imageRow(_ image: ImageInfo) -> some View {
        let selected = panel == image.id
        let used = usedBy(image).count
        return HStack(spacing: 12) {
            Image(systemName: "cube").foregroundColor(.secondary).frame(width: 14)
            VStack(alignment: .leading, spacing: 2) {
                Text(image.repository).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                Text(image.imageId).font(.system(.caption, design: .monospaced)).foregroundColor(.secondary).lineLimit(1)
            }
            Spacer(minLength: 12)
            ChipRow(chips: [
                (image.tag, .secondary),
                used > 0 ? ("Used by \(String(used))", .accentColor) : nil,
            ].compactMap { $0 })
            Text(image.size).font(.callout).foregroundColor(.secondary).frame(width: 80, alignment: .trailing)
            Image(systemName: "chevron.right").font(.caption).foregroundColor(.secondary)
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
        .frame(minHeight: 48)
        .background(selected ? Color.accentColor.opacity(0.1) : .clear)
        .contentShape(Rectangle())
        .pointerStyle(.link)
        .onTapGesture { panel = selected ? nil : image.id }
    }

    private func move(_ by: Int) {
        let ids = filtered.map(\.id)
        if let next = stepIndex(panel.flatMap { ids.firstIndex(of: $0) }, by: by, count: ids.count) {
            panel = ids[next]
        }
    }

    private func openFirst() {
        if panel == nil, let first = filtered.first { panel = first.id }
    }

    /// DevDash containers that run this image
    private func usedBy(_ image: ImageInfo) -> [ContainerInfo] {
        state.manager.containers(for: engine).filter {
            $0.image == image.id || ($0.image == image.repository && image.tag == "latest")
        }
    }

    // MARK: Side panel

    @ViewBuilder
    private func sidePanel(_ id: String) -> some View {
        if let image = images.first(where: { $0.id == id }) {
            let used = usedBy(image)
            SidePanel(icon: "cube.fill", title: image.repository, subtitle: "Tag \(image.tag)", close: { panel = nil }) {
                ChipRow(chips: [
                    (image.tag, .secondary),
                    (image.size, .secondary),
                    used.isEmpty ? nil : ("Used by \(String(used.count))", .accentColor),
                ].compactMap { $0 })
                ActionTiles {
                    ActionTile("Copy Name", "doc.on.doc") { copyToPasteboard(image.id) }
                    ActionTile("Copy ID", "number") { copyToPasteboard(image.imageId) }
                    ActionTile("Delete", "trash", tint: .red) {
                        state.imageToDelete = image
                        state.showingDeleteImageConfirmation = true
                    }
                }
                InfoBox {
                    containerCopyLine("Name", image.id)
                    Divider(); containerCopyLine("Image ID", image.imageId)
                    Divider(); infoLine("Size", image.size)
                    if let created = image.createdAt {
                        Divider()
                        infoRow("Created") { RelativeTimeText(date: created).font(.callout) }
                    }
                }
                if !used.isEmpty {
                    PanelSection("Used by these containers") {
                        InfoBox {
                            ForEach(Array(used.enumerated()), id: \.element.id) { i, c in
                                if i > 0 { Divider() }
                                HStack(spacing: 10) {
                                    Circle().fill(containerStatusColor(c.status)).frame(width: 8, height: 8)
                                    Text(c.name).font(.callout)
                                    Spacer(minLength: 12)
                                    Text(c.status == .running ? "Running" : "Stopped").font(.callout).foregroundColor(.secondary)
                                }
                                .padding(.horizontal, 14).frame(minHeight: 40)
                            }
                        }
                    }
                }
            }
        } else {
            Color.clear.onAppear { panel = nil }
        }
    }
}
