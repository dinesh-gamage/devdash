//
//  StorageManagerSidebarView.swift
//  DevDash
//
//  Created by Dinesh Gamage on 2026-02-23.
//

import SwiftUI

struct StorageManagerSidebarView: View {
    @ObservedObject var state = StorageManagerState.shared

    private var isScanning: Bool {
        if case .scanning = state.manager.scanState { return true }
        return false
    }

    private var subtitle: String {
        if isScanning { return "Scanning" }
        if state.manager.totalScannedSize > 0 { return formatBytes(state.manager.totalScannedSize) + " found" }
        return state.lastScanDate == nil ? "Not scanned yet" : "Nothing to clean"
    }

    private var usageSubtitle: String {
        guard let v = VolumeInfo.all().first(where: \.isBoot) else { return "What fills the disk" }
        return "\(bytesText(v.freeBytes)) free of \(bytesText(v.totalBytes))"
    }

    private func row(_ section: StorageSection, _ icon: String, _ title: String, _ sub: String, busy: Bool) -> some View {
        let on = state.section == section
        return HStack(spacing: 12) {
            Image(systemName: icon).foregroundColor(.blue).frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body)
                Text(sub).font(.caption).foregroundColor(.secondary)
            }
            Spacer(minLength: 8)
            if busy { ProgressView().controlSize(.small) }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(minHeight: 48)
        .background(on ? Color.accentColor.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .pointerStyle(.link)
        .onTapGesture { state.section = section }
        .padding(.horizontal, 8).padding(.vertical, 3)
    }

    var body: some View {
        content.onAppear { AppTheme.AccentColor.shared.set(.blue) }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            row(.usage, "chart.pie", "Disk Usage", usageSubtitle, busy: false)
            row(.cleanup, "internaldrive", "Scan & Cleanup", subtitle, busy: isScanning)

            Spacer()
        }
    }
}
