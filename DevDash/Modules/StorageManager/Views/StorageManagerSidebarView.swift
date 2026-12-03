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

    var body: some View {
        content.onAppear { AppTheme.AccentColor.shared.set(.blue) }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "internaldrive").foregroundColor(.blue).frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Scan & Cleanup").font(.body)
                    Text(subtitle).font(.caption).foregroundColor(.secondary)
                }
                Spacer(minLength: 8)
                if isScanning { ProgressView().controlSize(.small) }
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(minHeight: 48)
            .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            .padding(.horizontal, 8).padding(.vertical, 6)

            Spacer()
        }
    }
}
