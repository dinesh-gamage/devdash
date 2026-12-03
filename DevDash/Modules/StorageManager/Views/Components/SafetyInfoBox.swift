//
//  SafetyInfoBox.swift
//  DevDash
//
//  Folded note on what a scan looks at and how cleanup stays safe.
//

import SwiftUI

struct SafetyInfoBox: View {
    var body: some View {
        FoldBox("What gets scanned and how cleanup stays safe", icon: "checkmark.shield") {
            Divider()
            ForEach(CleanupCategory.allCases) { category in
                HStack(spacing: 12) {
                    Image(systemName: category.icon).foregroundColor(.secondary).frame(width: 22)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(category.name).font(.callout.weight(.medium))
                        Text(category.description).font(.caption).foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    ChipRow(chips: [safetyChip(category.safetyLevel)])
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
                .frame(minHeight: 48)
                Divider().padding(.leading, 48)
            }
            VStack(alignment: .leading, spacing: 6) {
                rule("Only caches, logs and other files that apps rebuild are rated safe")
                rule("Cleaned items go to the Trash, so you can put them back")
                rule("System folders and your documents are never touched")
                rule("Downloads only lists files older than 30 days")
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
        }
    }

    private func rule(_ text: String) -> some View {
        Label(text, systemImage: "checkmark.circle.fill")
            .font(.callout).foregroundColor(.secondary)
            .labelStyle(SafetyRuleLabelStyle())
    }
}

private struct SafetyRuleLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.icon.foregroundColor(.green).imageScale(.small)
            configuration.title
        }
    }
}
