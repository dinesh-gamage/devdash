//
//  CredentialDetailView.swift
//  DevDash
//
//  One credential: summary with chips on the left, labelled action tiles on the right,
//  then the fields as rows (secrets masked), notes and dates folded.
//

import SwiftUI

struct CredentialDetailView: View {
    let credential: Credential
    @ObservedObject private var state = CredentialsManagerState.shared

    /// The first secret field: what "Copy <key>" copies.
    private var mainSecret: CredentialField? { credential.fields.first { $0.isSecret && !$0.value.isEmpty } }

    /// URL that can be opened in the browser (has a scheme such as https://).
    private var openableURL: URL? {
        guard let s = credential.url?.trimmingCharacters(in: .whitespaces), !s.isEmpty,
              let u = URL(string: s), u.scheme != nil else { return nil }
        return u
    }

    private var hasRows: Bool {
        credential.username != nil || credential.url != nil || !credential.fields.isEmpty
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
                if hasRows {
                    InfoBox { fieldRows }
                } else {
                    Notice("This credential has no fields yet. Edit it to add a password or token.", color: .secondary, icon: "info.circle")
                }
                if let notes = credential.notes, !notes.isEmpty {
                    FoldBox("Notes", summary: notes.components(separatedBy: .newlines).first, icon: "note.text") {
                        Divider()
                        Text(notes)
                            .font(.callout)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                    }
                }
                FoldBox("Details", icon: "clock") {
                    Divider()
                    infoLine("Created", credential.createdAt.formatted(date: .abbreviated, time: .shortened))
                    Divider()
                    infoLine("Changed", credential.lastModified.formatted(date: .abbreviated, time: .shortened))
                }
            }
            .padding(.horizontal, 24).padding(.vertical, 20)
        }
    }

    // MARK: Summary

    private var summary: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: CredentialCategory.icon(credential.category)).foregroundColor(.secondary)
                Text(credential.title).font(.title2.weight(.semibold)).lineLimit(1)
            }
            ChipRow(chips: chips)
            Text(greyLine).font(.system(.caption, design: .monospaced)).foregroundColor(.secondary)
                .lineLimit(1).truncationMode(.middle)
        }
    }

    private var chips: [(String, Color)] {
        var c: [(String, Color)] = [(credential.category, .secondary)]
        if let p = credential.project { c.append((p, .blue)) }
        let n = credential.fields.count
        c.append(("\(n) field\(n == 1 ? "" : "s")", .secondary))
        let secrets = credential.fields.filter(\.isSecret).count
        if secrets > 0 { c.append(("\(secrets) secret\(secrets == 1 ? "" : "s")", .green)) }
        return c
    }

    private var greyLine: String {
        if let u = credential.url, !u.isEmpty { return u }
        if let u = credential.username, !u.isEmpty { return u }
        return "Changed " + credential.lastModified.formatted(date: .abbreviated, time: .shortened)
    }

    // MARK: Tiles

    @ViewBuilder
    private var tiles: some View {
        if let s = mainSecret {
            let name = s.key.isEmpty ? "Secret" : s.key
            tile("Copy \(name)", "key", tint: .accentColor) { state.copySecret(s.value, fieldName: name) }
        }
        if let u = credential.username, !u.isEmpty {
            tile("Copy Username", "person") { state.copyToClipboard(u, fieldName: "Username") }
        }
        if let url = openableURL {
            tile("Open URL", "safari") { NSWorkspace.shared.open(url) }
        }
        tile("Edit", "pencil") { state.credentialToEdit = credential }
        tile("Delete", "trash", tint: .red) {
            state.credentialToDelete = credential
            state.showingDeleteConfirmation = true
        }
    }

    private func tile(_ title: String, _ icon: String, tint: Color? = nil, _ action: @escaping () -> Void) -> some View {
        ActionTile(title, icon, tint: tint, action: action).frame(minWidth: 88)
    }

    // MARK: Rows

    @ViewBuilder
    private var fieldRows: some View {
        ForEach(Array(rowItems.enumerated()), id: \.element.id) { i, r in
            if i > 0 { Divider() }
            CredentialValueRow(label: r.label, value: r.value, isSecret: r.secret)
        }
    }

    private struct RowItem: Identifiable {
        let id: String
        let label: String
        let value: String
        let secret: Bool
    }

    private var rowItems: [RowItem] {
        var r: [RowItem] = []
        if let v = credential.username { r.append(RowItem(id: "username", label: "Username", value: v, secret: false)) }
        if let v = credential.url { r.append(RowItem(id: "url", label: "URL / Server", value: v, secret: false)) }
        r += credential.fields.map {
            RowItem(id: $0.id.uuidString, label: $0.key.isEmpty ? "Field" : $0.key, value: $0.value, secret: $0.isSecret)
        }
        return r
    }
}

/// One info row: label left, value right. Secrets show masked, with Reveal (asks Touch ID or password) and Copy.
private struct CredentialValueRow: View {
    let label: String
    let value: String
    let isSecret: Bool
    @State private var revealed = false
    @State private var copied = false

    var body: some View {
        infoRow(label) {
            Text(isSecret && !revealed ? "••••••••" : value)
                .font(isSecret ? .system(.callout, design: .monospaced) : .callout)
                .textSelection(.enabled)
                .lineLimit(1).truncationMode(.middle)
            if isSecret {
                iconButton(revealed ? "eye.slash" : "eye", tip: revealed ? "Hide" : "Reveal", action: toggleReveal)
            }
            iconButton(copied ? "checkmark" : "doc.on.doc", tip: copied ? "Copied" : "Copy", action: copy)
        }
    }

    private func iconButton(_ icon: String, tip: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).frame(width: 20, height: 20).contentShape(Rectangle()) }
            .buttonStyle(.plain).foregroundColor(.secondary).pointerStyle(.link).tip(tip)
    }

    private func toggleReveal() {
        if revealed { revealed = false; return }
        Task {
            do {
                try await BiometricAuthManager.shared.verifyAuthentication(reason: "Authenticate to reveal this secret")
                await MainActor.run { revealed = true }
            } catch {
                // Authentication failed or was cancelled: keep it hidden.
            }
        }
    }

    private func copy() {
        let state = CredentialsManagerState.shared
        if isSecret { state.copySecret(value, fieldName: label) } else { state.copyToClipboard(value, fieldName: label) }
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
    }
}
