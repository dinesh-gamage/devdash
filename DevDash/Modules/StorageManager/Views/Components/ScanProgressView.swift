//
//  ScanProgressView.swift
//  DevDash
//
//  One progress line while a scan runs. The places being scanned are folded below it.
//

import SwiftUI

struct ScanProgressView: View {
    let message: String
    let currentCategory: String?
    let locationInfos: [LocationScanInfo]

    private var done: Int {
        locationInfos.filter { if case .completed = $0.status { return true }; return false }.count
    }

    private var current: String? {
        for info in locationInfos { if case .scanning = info.status { return info.name } }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            InfoBox {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(currentCategory.map { "Scanning \($0)" } ?? message).font(.callout.weight(.medium)).lineLimit(1)
                    if let current { Text("in \(current)").font(.callout).foregroundColor(.secondary).lineLimit(1) }
                    Spacer(minLength: 12)
                    if !locationInfos.isEmpty {
                        Text("\(done) of \(locationInfos.count) places done").font(.caption).foregroundColor(.secondary)
                    }
                }
                .padding(.horizontal, 14).frame(minHeight: 44)
                if !locationInfos.isEmpty {
                    ProgressView(value: Double(done), total: Double(locationInfos.count))
                        .progressViewStyle(.linear)
                        .padding(.horizontal, 14).padding(.bottom, 12)
                }
            }
            if !locationInfos.isEmpty {
                FoldBox("Places", count: locationInfos.count, summary: current, icon: "folder") {
                    ForEach(locationInfos) { info in
                        Divider()
                        LocationScanRow(locationInfo: info)
                    }
                }
            }
        }
    }
}

// MARK: - Location Scan Row

struct LocationScanRow: View {
    let locationInfo: LocationScanInfo

    var body: some View {
        HStack(spacing: 12) {
            statusIndicator.frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(locationInfo.name).font(.callout)
                Text(shortPath(locationInfo.path)).font(.caption).foregroundColor(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 12)
            Text(statusMessage).font(.callout).foregroundColor(.secondary).lineLimit(1)
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
        .frame(minHeight: 44)
    }

    @ViewBuilder
    private var statusIndicator: some View {
        switch locationInfo.status {
        case .pending:
            Circle().fill(Color.secondary.opacity(0.5)).frame(width: 7, height: 7)
        case .scanning:
            ProgressView().controlSize(.small)
        case .completed:
            Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
        }
    }

    private var statusMessage: String {
        switch locationInfo.status {
        case .pending:
            return "Waiting"
        case .scanning(let currentCategory):
            return currentCategory
        case .completed(let filesFound, let sizeFound):
            return filesFound > 0 ? "\(filesFound) files · \(formatBytes(sizeFound))" : "Nothing found"
        }
    }
}
