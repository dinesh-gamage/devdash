//
//  ProfileDetailView.swift
//  DevDash
//
//  Created by Dinesh Gamage on 2026-02-21.
//

import SwiftUI

/// One profile: summary with chips on the left, labelled action tiles on the right, then details.
struct ProfileDetailView: View {
    let profile: AWSVaultProfile

    @ObservedObject private var state = AWSVaultManagerState.shared

    private var region: String? {
        guard let r = profile.region, !r.isEmpty else { return nil }
        return r
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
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
                details
                if let description = profile.description, !description.isEmpty {
                    PanelSection("Notes") {
                        Text(description)
                            .font(.callout)
                            .textSelection(.enabled)
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
            .padding(.horizontal, 24).padding(.vertical, 20)
        }
    }

    // MARK: Summary

    private var summary: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(profile.name).font(.title2.weight(.semibold)).lineLimit(1)
            ChipRow(chips: chips)
            Text("Modified \(profile.lastModified.formatted(date: .abbreviated, time: .shortened))")
                .font(.caption).foregroundColor(.secondary)
        }
    }

    private var chips: [(String, Color)] {
        var c: [(String, Color)] = []
        c.append(region.map { ($0, Color.accentColor) } ?? ("No region", .secondary))
        c.append(("aws-vault", .secondary))
        return c
    }

    @ViewBuilder
    private var tiles: some View {
        tile("Copy Name", "doc.on.doc") {
            Task { await state.copyToClipboard(profile.name, fieldName: "Profile name") }
        }
        if let region {
            tile("Copy Region", "globe") {
                Task { await state.copyToClipboard(region, fieldName: "Region") }
            }
        }
        tile("Edit", "pencil") {
            state.profileToEdit = profile
            state.showingEditProfile = true
        }
        tile("Delete", "trash", tint: .red) {
            state.profileToDelete = profile
            state.showingDeleteConfirmation = true
        }
    }

    private func tile(_ title: String, _ icon: String, tint: Color? = nil, _ action: @escaping () -> Void) -> some View {
        ActionTile(title, icon, tint: tint, action: action).frame(width: 88)
    }

    // MARK: Details

    private var details: some View {
        InfoBox {
            copyLine("Profile", profile.name)
            Divider()
            if let region {
                copyLine("Region", region)
            } else {
                infoLine("Region", "Not set", color: .secondary)
            }
            Divider()
            infoLine("Access key", "Kept in aws-vault", color: .secondary)
            Divider()
            infoLine("Secret key", "••••••••", mono: true, color: .secondary)
            Divider()
            infoLine("Created", profile.createdAt.formatted(date: .abbreviated, time: .shortened))
            Divider()
            infoLine("Modified", profile.lastModified.formatted(date: .abbreviated, time: .shortened))
        }
    }

    private func copyLine(_ label: String, _ value: String) -> some View {
        infoRow(label) {
            Text(value).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                .lineLimit(1).truncationMode(.middle)
            Button {
                Task { await state.copyToClipboard(value, fieldName: label) }
            } label: { Image(systemName: "doc.on.doc") }
                .buttonStyle(.plain).foregroundColor(.secondary).pointerStyle(.link).tip("Copy")
        }
    }
}
