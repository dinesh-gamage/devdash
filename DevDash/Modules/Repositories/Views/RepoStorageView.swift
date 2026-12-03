//
//  RepoStorageView.swift
//  DevDash
//
//  Disk use of a repository: folder, .git, node_modules, packed history, and the largest files
//  in history and in the folder.
//

import SwiftUI
import AppKit

struct RepoStorageView: View {
    let repo: Repository
    @ObservedObject private var state = RepositoriesState.shared
    @State private var report: StorageReport?
    @State private var busy: String?

    private var path: String { repo.path ?? "" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    Text("Storage").font(AppTheme.h3)
                    if let busy { ProgressView().controlSize(.small); Text(busy).font(.caption).foregroundColor(.secondary) }
                    Spacer()
                    VariantButton(icon: "sparkles", variant: .primary, tooltip: "Clean up: expire the reflog and git gc") {
                        Task {
                            busy = "Cleaning up…"
                            let freed = await GitService.cleanUp(path)
                            state.toastQueue.enqueue(message: "Clean up freed \(freed.bytesText)")
                            await analyze()
                        }
                    }
                    VariantButton(icon: "arrow.clockwise", variant: .secondary, tooltip: "Analyze again") { Task { await analyze() } }
                }
                if let r = report {
                    HStack(spacing: 12) {
                        tile("Folder", r.folderBytes, "Everything on disk")
                        tile(".git", r.gitBytes, "History and objects")
                        if let nm = r.nodeModulesBytes { tile("node_modules", nm, "Safe to delete, npm ci restores it") }
                        tile("Packed history", r.packBytes, "\(r.looseObjects) loose objects")
                    }
                    list("Largest files in history", "Committed on any branch. They stay in .git even after deletion. Removing them needs a history rewrite (git filter-repo).",
                         r.historyLargest) { item in
                        Text(item.hash).font(.system(.caption, design: .monospaced)).foregroundColor(.secondary)
                    }
                    list("Largest files in the folder", "Outside .git and node_modules.", r.folderLargest) { item in
                        Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: (path as NSString).appendingPathComponent(item.path))]) }
                            label: { Image(systemName: "folder") }
                            .buttonStyle(.plain).foregroundColor(.secondary).help("Show in Finder")
                    }
                } else if busy == nil {
                    Text("Not analyzed yet").foregroundColor(.secondary)
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task { await analyze() }
    }

    private func analyze() async {
        busy = "Measuring…"
        report = await GitService.storage(path)
        busy = nil
    }

    private func tile(_ title: String, _ bytes: Int64, _ hint: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundColor(.secondary)
            Text(bytes.bytesText).font(.title3.weight(.semibold).monospacedDigit())
            Text(hint).font(.caption2).foregroundColor(.secondary).lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
    }

    private func list<Trailing: View>(_ title: String, _ hint: String, _ items: [StorageReport.Item],
                                      @ViewBuilder trailing: @escaping (StorageReport.Item) -> Trailing) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(AppTheme.h3)
            Text(hint).font(.caption).foregroundColor(.secondary)
            if items.isEmpty { Text("None over 512 KB").font(.callout).foregroundColor(.secondary) }
            let top = items.first?.bytes ?? 1
            ForEach(items) { item in
                HStack(spacing: 10) {
                    Text(item.bytes.bytesText).font(.caption.monospacedDigit()).frame(width: 70, alignment: .trailing)
                    GeometryReader { g in
                        Capsule().fill(Color.accentColor.opacity(0.5))
                            .frame(width: max(2, g.size.width * CGFloat(item.bytes) / CGFloat(top)))
                    }
                    .frame(width: 80, height: 6)
                    Text(item.path).font(.system(.caption, design: .monospaced)).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    Spacer()
                    trailing(item)
                }
            }
        }
    }
}
