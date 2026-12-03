//
//  DeletionProgressView.swift
//  DevDash
//
//  Created by Dinesh Gamage on 2026-02-24.
//

import SwiftUI

// MARK: - Deletion Item Status

enum DeletionItemStatus: Equatable {
    case pending
    case deleting
    case completed
    case failed(String)
}

struct DeletionItemInfo: Identifiable, Equatable {
    let id: UUID
    let name: String
    let path: String
    let size: Int64
    var status: DeletionItemStatus

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }
}

// MARK: - Deletion Progress View

/// Inline progress and result of a cleanup. Sits on the page, not over it.
struct DeletionProgressView: View {
    let items: [DeletionItemInfo]
    /// False once the cleanup loop has ended (finished or stopped).
    var isRunning = true
    let onClose: () -> Void
    let onCancel: (() -> Void)?

    private var finished: Int {
        items.filter { if case .completed = $0.status { return true }; if case .failed = $0.status { return true }; return false }.count
    }

    private var deleted: [DeletionItemInfo] {
        items.filter { if case .completed = $0.status { return true }; return false }
    }

    private var failed: [(DeletionItemInfo, String)] {
        items.compactMap { if case .failed(let e) = $0.status { return ($0, e) }; return nil }
    }

    private var allCompleted: Bool { finished == items.count || !isRunning }

    private var freed: Int64 { deleted.reduce(0) { $0 + $1.size } }

    var body: some View {
        InfoBox {
            HStack(spacing: 10) {
                if !allCompleted {
                    ProgressView().controlSize(.small)
                    Text("Moving to Trash").font(.callout.weight(.medium))
                    Text("\(finished) of \(items.count) items").font(.callout).foregroundColor(.secondary)
                } else {
                    Image(systemName: failed.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundColor(failed.isEmpty ? .green : .orange)
                    Text("Moved \(deleted.count) of \(items.count) items to Trash").font(.callout.weight(.medium))
                    ChipRow(chips: [
                        freed > 0 ? (formatBytes(freed) + " freed", Color.green) : nil,
                        failed.isEmpty ? nil : ("\(failed.count) failed", Color.red),
                    ].compactMap { $0 })
                }
                Spacer(minLength: 12)
                if !allCompleted, let onCancel {
                    Button("Stop") { onCancel() }
                } else if allCompleted {
                    Button("Dismiss", action: onClose)
                }
            }
            .controlSize(.regular)
            .padding(.horizontal, 14).frame(minHeight: 46)
            if !allCompleted {
                ProgressView(value: Double(finished), total: Double(max(items.count, 1)))
                    .progressViewStyle(.linear)
                    .padding(.horizontal, 14).padding(.bottom, 12)
            }
            if allCompleted {
                ForEach(failed.prefix(20), id: \.0.id) { item, error in
                    Divider()
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name).font(.callout).lineLimit(1)
                        Text(error).font(.caption).foregroundColor(.red).lineLimit(2)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 6)
                    .frame(minHeight: 40, alignment: .leading)
                }
                if failed.count > 20 {
                    Divider()
                    Text("\(failed.count - 20) more failed").font(.caption).foregroundColor(.secondary)
                        .padding(.horizontal, 14).frame(minHeight: 36)
                }
            }
        }
    }
}
