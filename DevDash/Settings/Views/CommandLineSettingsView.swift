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

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text("Command Line").font(AppTheme.h1)

                VStack(alignment: .leading, spacing: 8) {
                    Text("devdash command").font(AppTheme.h3)
                    Text("Terminals and agents use it to start stacks and services, run library scripts and read secrets. It talks to this app, so DevDash must be running.")
                        .font(.callout).foregroundColor(.secondary)
                    HStack {
                        Text(CommandLineTool.linkURL.path).font(.system(.callout, design: .monospaced))
                        Spacer()
                        if installed {
                            Label("Installed", systemImage: "checkmark.circle.fill").foregroundColor(AppTheme.statusRunning)
                        }
                        VariantButton(installed ? "Reinstall" : "Install", icon: "terminal", variant: .primary) {
                            do { try CommandLineTool.install(); installed = true; error = nil } catch { self.error = error.localizedDescription }
                        }
                    }
                    if let error { Text(error).font(.caption).foregroundColor(.red) }
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Secret approvals").font(AppTheme.h3)
                        Spacer()
                        if !consent.approvals.isEmpty {
                            VariantButton("Revoke All", icon: "xmark.circle", variant: .danger) { consent.revokeAll() }
                        }
                    }
                    Text("Each program asks once per secret with Touch ID. An approval lasts 1 hour. Locking DevDash removes all.")
                        .font(.callout).foregroundColor(.secondary)
                    if consent.approvals.isEmpty {
                        Text("None").foregroundColor(.secondary)
                    }
                    ForEach(consent.approvals) { a in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(a.caller) › \(a.secret)")
                                Text(a.chain).font(.caption).foregroundColor(.secondary)
                            }
                            Spacer()
                            Text("until").foregroundColor(.secondary)
                            Text(a.until, style: .time)
                            VariantButton(icon: "xmark", variant: .danger, tooltip: "Revoke") { consent.revoke(a) }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Recent calls").font(AppTheme.h3)
                    if consent.log.isEmpty { Text("None since DevDash started").foregroundColor(.secondary) }
                    ForEach(consent.log.prefix(100)) { e in
                        HStack(spacing: 10) {
                            Text(e.date, style: .time).font(.caption.monospacedDigit()).foregroundColor(.secondary).frame(width: 70, alignment: .leading)
                            Text(e.caller).font(.caption).frame(width: 140, alignment: .leading).lineLimit(1)
                            Text(e.command).font(.system(.caption, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(e.result).font(.caption).foregroundColor(e.result == "ok" ? .secondary : .orange)
                        }
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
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
