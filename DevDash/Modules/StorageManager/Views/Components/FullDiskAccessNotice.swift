//
//  FullDiskAccessNotice.swift
//  DevDash
//

import SwiftUI

/// Orange line shown when Full Disk Access is off: what is missing, "Open Settings" and "Check again".
struct FullDiskAccessNotice: View {
    let message: String
    @ObservedObject private var fda = FullDiskAccessManager.shared

    var body: some View {
        HStack(spacing: 10) {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.callout.weight(.medium)).foregroundColor(.orange)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 12)
            Button("Open Settings") { fda.openSystemSettings() }
            Button { fda.recheckAccess() } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.borderless).pointerStyle(.link).tip("Check again")
        }
        .controlSize(.regular)
        .padding(10)
        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    }
}
