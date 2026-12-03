//
//  CommandLineSettingsView.swift
//  DevDash
//
//  Settings › Command Line: install the `devdash` command, see and revoke secret approvals, recent CLI calls.
//

import SwiftUI

struct CommandLineSettingsView: View {
    @ObservedObject private var consent = SecretConsent.shared
    @State private var installed = CommandLineTool.isInstalled
    @State private var error: String?
    @State private var search = ""
    @State private var panel: Panel?
    @State private var cursor: Int?
    @State private var confirmRevokeAll = false

    private enum Panel: Equatable {
        case approval(String)
        case call(UUID)
    }

    private var calls: [SecretConsent.Entry] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        let all = consent.log.prefix(100)
        guard !q.isEmpty else { return Array(all) }
        return all.filter { $0.caller.lowercased().contains(q) || $0.command.lowercased().contains(q) || $0.result.lowercased().contains(q) }
    }

    var body: some View {
        HStack(spacing: 0) {
            SettingsPage(
                "Command Line",
                icon: "terminal",
                chips: chips,
                line: "Terminals and agents use the devdash command to start stacks and services, run library scripts and read secrets. DevDash must be running."
            ) {
                settingsTile(installed ? "Reinstall" : "Install", "terminal", tint: installed ? nil : .accentColor, install)
                settingsTile("Revoke All", "xmark.circle", tint: .red, disabled: consent.approvals.isEmpty) { confirmRevokeAll = true }
            } content: {
                if let error { Notice(error, color: .red, icon: "xmark.octagon.fill") }
                commandSection
                approvalsSection
                callsSection
            }
            if let panel {
                Divider()
                sidePanel(panel)
                    .frame(width: 460)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.15), value: panel)
        .confirmAlert("Revoke all approvals?", isPresented: $confirmRevokeAll,
                      message: "Every program will need Touch ID again before it can read a secret.",
                      word: "revoke", action: "Revoke All") {
            consent.revokeAll()
        }
    }

    private var chips: [(String, Color)] {
        var c: [(String, Color)] = [installed ? ("Installed", .green) : ("Not installed", .orange)]
        if !consent.approvals.isEmpty {
            c.append(("\(consent.approvals.count) approval\(consent.approvals.count == 1 ? "" : "s")", .blue))
        }
        return c
    }

    // MARK: Sections

    private var commandSection: some View {
        FoldBox("devdash command", summary: installed ? "Installed" : "Not installed", icon: "terminal") {
            Divider()
            copyLine("Link", CommandLineTool.linkURL.path)
            Divider()
            copyLine("Points to", CommandLineTool.binaryURL.path)
        }
    }

    private var approvalsSection: some View {
        SettingsSection("Secret approvals",
                        note: "Each program asks once per secret with Touch ID. An approval lasts 1 hour. Locking DevDash removes all.") {
            InfoBox {
                if consent.approvals.isEmpty {
                    Text("No approvals").font(.callout).foregroundColor(.secondary)
                        .padding(.horizontal, 14).frame(minHeight: 44)
                }
                ForEach(Array(consent.approvals.enumerated()), id: \.element.id) { i, a in
                    if i > 0 { Divider() }
                    approvalRow(a)
                }
            }
            .controlSize(.regular)
        }
        .onChange(of: consent.approvals) { _, list in
            if case .approval(let id) = panel, !list.contains(where: { $0.id == id }) { panel = nil }
        }
    }

    private func approvalRow(_ a: SecretConsent.Approval) -> some View {
        let selected = panel == .approval(a.id)
        return HStack(spacing: 12) {
            Image(systemName: "key").foregroundColor(.secondary).frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: "\(a.caller) › \(a.secret)").font(.callout.weight(.medium)).lineLimit(1)
                Text(a.chain).font(.caption).foregroundColor(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 12)
            (Text("until ") + Text(a.until, style: .time)).font(.callout).foregroundColor(.secondary)
            Button { consent.revoke(a) } label: { Label("Revoke", systemImage: "xmark") }
                .buttonStyle(.bordered)
            Image(systemName: "chevron.right").font(.caption).foregroundColor(.secondary)
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
        .frame(minHeight: 48)
        .background(selected ? Color.accentColor.opacity(0.1) : .clear)
        .contentShape(Rectangle())
        .pointerStyle(.link)
        .onTapGesture { panel = selected ? nil : .approval(a.id) }
    }

    private var callsSection: some View {
        let list = calls
        return SettingsSection("Recent calls", note: consent.log.isEmpty ? "None since DevDash started." : "Last 100 calls since DevDash started.") {
            if consent.log.count > 8 {
                SearchBox(text: $search, prompt: "Search calls", shortcut: true,
                          onMove: { cursor = stepIndex(cursor, by: $0, count: list.count) },
                          onSubmit: openCursor)
            }
            if !consent.log.isEmpty {
                InfoBox {
                    if list.isEmpty {
                        Text("No calls match").font(.callout).foregroundColor(.secondary)
                            .padding(.horizontal, 14).frame(minHeight: 44)
                    }
                    ForEach(Array(list.enumerated()), id: \.element.id) { i, e in
                        if i > 0 { Divider() }
                        callRow(e, isCursor: cursor == i)
                    }
                }
                .listKeys(move: { cursor = stepIndex(cursor, by: $0, count: list.count) },
                          enter: openCursor,
                          escape: { panel = nil })
            }
        }
        .onChange(of: search) { _, _ in cursor = nil }
    }

    private func callRow(_ e: SecretConsent.Entry, isCursor: Bool) -> some View {
        let selected = panel == .call(e.id)
        return HStack(spacing: 12) {
            Text(e.date, style: .time).font(.callout.monospacedDigit()).foregroundColor(.secondary)
                .frame(width: 80, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(e.command).font(.system(.callout, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                Text(e.caller).font(.caption).foregroundColor(.secondary).lineLimit(1)
            }
            Spacer(minLength: 12)
            ChipRow(chips: [(e.result, e.result == "ok" ? .secondary : .orange)])
            Image(systemName: "chevron.right").font(.caption).foregroundColor(.secondary)
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
        .frame(minHeight: 44)
        .background(selected || isCursor ? Color.accentColor.opacity(0.1) : .clear)
        .contentShape(Rectangle())
        .pointerStyle(.link)
        .onTapGesture { panel = selected ? nil : .call(e.id) }
    }

    // MARK: Side panel

    @ViewBuilder
    private func sidePanel(_ p: Panel) -> some View {
        switch p {
        case .approval(let id):
            if let a = consent.approvals.first(where: { $0.id == id }) {
                SidePanel(icon: "key", color: .blue, title: a.secret, subtitle: "Approved for \(a.caller)", close: { panel = nil }) {
                    InfoBox {
                        infoLine("Program", a.caller)
                        Divider()
                        infoLine("Secret", a.secret, mono: true)
                        Divider()
                        infoRow("Expires") { Text(a.until, style: .time).font(.callout) }
                    }
                    PanelSection("Process chain") {
                        Text(a.chain).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
                    }
                    HStack {
                        Spacer()
                        Button(role: .destructive) { consent.revoke(a) } label: { Label("Revoke", systemImage: "xmark.circle") }
                            .buttonStyle(.bordered).tint(.red)
                    }
                }
            } else {
                Color.clear.onAppear { panel = nil }
            }
        case .call(let id):
            if let e = consent.log.first(where: { $0.id == id }) {
                SidePanel(icon: "terminal", color: e.result == "ok" ? .blue : .orange, title: e.caller,
                          subtitle: e.date.formatted(date: .abbreviated, time: .standard), close: { panel = nil }) {
                    ChipRow(chips: [(e.result, e.result == "ok" ? .green : .orange)])
                    PanelSection("Command") {
                        HStack(alignment: .top, spacing: 10) {
                            Text(e.command).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            Button { copyToPasteboard(e.command) } label: { Image(systemName: "doc.on.doc") }
                                .buttonStyle(.plain).foregroundColor(.secondary).pointerStyle(.link).tip("Copy")
                        }
                        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
                    }
                    InfoBox {
                        infoLine("Caller", e.caller)
                        Divider()
                        infoLine("Result", e.result, color: e.result == "ok" ? .primary : .orange)
                    }
                }
            } else {
                Color.clear.onAppear { panel = nil }
            }
        }
    }

    // MARK: Helpers

    private func copyLine(_ label: String, _ value: String) -> some View {
        infoRow(label) {
            Text(value).font(.system(.callout, design: .monospaced)).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
            Button { copyToPasteboard(value) } label: { Image(systemName: "doc.on.doc") }
                .buttonStyle(.plain).foregroundColor(.secondary).pointerStyle(.link).tip("Copy")
        }
    }

    private func openCursor() {
        let list = calls
        guard let cursor, list.indices.contains(cursor) else { return }
        panel = .call(list[cursor].id)
    }

    private func install() {
        do { try CommandLineTool.install(); installed = true; error = nil } catch { self.error = error.localizedDescription }
    }
}

enum CommandLineTool {
    static let linkURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/devdash")
    static var binaryURL: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/devdash") }

    static var isInstalled: Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: linkURL.path)) == binaryURL.path
    }

    /// Symlinks ~/.local/bin/devdash to the copy inside this app, replacing an older link.
    static func install() throws {
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: binaryURL.path) else {
            throw NSError(domain: "DevDash", code: 1, userInfo: [NSLocalizedDescriptionKey: "This build has no devdash tool inside it."])
        }
        try fm.createDirectory(at: linkURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if (try? fm.destinationOfSymbolicLink(atPath: linkURL.path)) != nil {
            try fm.removeItem(at: linkURL)
        } else if fm.fileExists(atPath: linkURL.path) {
            throw NSError(domain: "DevDash", code: 2, userInfo: [NSLocalizedDescriptionKey: "\(linkURL.path) exists and is not a link. Move it away first."])
        }
        try fm.createSymbolicLink(atPath: linkURL.path, withDestinationPath: binaryURL.path)
    }
}
