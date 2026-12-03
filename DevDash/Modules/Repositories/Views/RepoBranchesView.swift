//
//  RepoBranchesView.swift
//  DevDash
//
//  Branch model and small shared pieces (icon button, add remote, VPN settings).
//  The Branches tab itself is in RepoBranchPanels.swift.
//

import SwiftUI
import AppKit

/// One branch name, local and/or remote.
struct BranchItem: Identifiable {
    var id: String { name }
    let name: String
    let local: GitBranch?
    let remotes: [GitBranch]
    var isCurrent: Bool { local?.isCurrent == true }
    var isMerged: Bool { local?.isMerged ?? remotes.first?.isMerged ?? false }
    var gone: Bool { local?.gone == true }
    var date: Date { ([local?.date] + remotes.map(\.date)).compactMap { $0 }.max() ?? .distantPast }
    var subject: String { local?.subject ?? remotes.first?.subject ?? "" }

    /// State in words, e.g. "2 to push", "Only on origin".
    var state: (text: String, color: Color) {
        guard let l = local else { return ("Only on \(remotes.map { $0.remote ?? "" }.joined(separator: ", "))", .secondary) }
        if l.gone { return ("Deleted on the remote", .orange) }
        if l.upstream == nil { return (remotes.isEmpty ? "Not pushed" : "Not tracking", .secondary) }
        switch (l.ahead, l.behind) {
        case (0, 0): return ("In sync", .secondary)
        case (let a, 0): return ("\(a) to push", .accentColor)
        case (0, let b): return ("\(b) to pull", .orange)
        case (let a, let b): return ("\(a) to push, \(b) to pull", .orange)
        }
    }

    static func group(_ branches: [GitBranch]) -> [BranchItem] {
        var byName: [String: (GitBranch?, [GitBranch])] = [:]
        for b in branches {
            var e = byName[b.shortName] ?? (nil, [])
            if b.isRemote { e.1.append(b) } else { e.0 = b }
            byName[b.shortName] = e
        }
        return byName.map { BranchItem(name: $0.key, local: $0.value.0, remotes: $0.value.1) }
            .sorted { $0.date > $1.date }
    }
}

struct IconAction: View {
    let icon: String
    let help: String
    var tint: Color?
    var disabled = false
    let action: () -> Void

    init(_ icon: String, _ help: String, tint: Color? = nil, disabled: Bool = false, action: @escaping () -> Void) {
        self.icon = icon; self.help = help; self.tint = tint; self.disabled = disabled; self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: icon).frame(width: 24, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundColor(disabled ? .secondary.opacity(0.35) : (tint ?? .secondary))
        .disabled(disabled)
        .help(help)
    }
}

/// Pick which remotes to fetch. All are ticked at first.
// MARK: - Small sheets

struct AddRemoteSheet: View {
    @Environment(\.dismiss) private var dismiss
    let path: String
    let onDone: () -> Void
    @State private var name = ""
    @State private var url = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add Remote").font(.headline)
            FormField(label: "Name") { TextField("upstream", text: $name).textFieldStyle(.roundedBorder) }
            FormField(label: "URL") { TextField("git@github.com:org/repo.git", text: $url).textFieldStyle(.roundedBorder) }
            if let error { Text(error).font(.caption).foregroundColor(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add") {
                    Task {
                        do {
                            _ = try await GitService.check(path, ["remote", "add", "--", name.trimmingCharacters(in: .whitespaces), url.trimmingCharacters(in: .whitespaces)])
                            onDone(); dismiss()
                        } catch { self.error = error.localizedDescription }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || url.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

/// Global protected branch patterns, one per line. `release/*` protects every branch under release/.
// MARK: - VPN settings

/// Which Service Manager service brings up the VPN, and which git hosts need it.
struct VPNSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var services = ServiceManagerState.shared.manager
    private var manager: RepositoryManager { RepositoriesState.shared.manager }
    @State private var serviceID: UUID?
    @State private var hosts = ""
    @State private var status: String?
    @State private var checking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("VPN for private git hosts").font(.headline)
            Text("Before fetch, pull, push or clone on these hosts, DevDash checks the VPN service. If it is not running, DevDash starts it and waits while you type the VPN password.")
                .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            Picker("VPN service", selection: $serviceID) {
                Text("None").tag(UUID?.none)
                ForEach(services.servicesList) { Text($0.name).tag(Optional($0.id)) }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Hosts behind the VPN, one per line. Subdomains count too.").font(.caption).foregroundColor(.secondary)
                CodeEditor(text: $hosts, highlighter: { _ in })
                    .frame(height: 90)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.15)))
            }
            HStack(spacing: 8) {
                Button("Check Now") { Task { await check() } }.disabled(serviceID == nil || checking)
                if checking { ProgressView().controlSize(.small) }
                if let status { Text(status).font(.caption).foregroundColor(.secondary) }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    manager.vpnServiceID = serviceID
                    manager.vpnHosts = hosts.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onAppear {
            serviceID = manager.vpnServiceID ?? VPN.service?.id
            hosts = manager.vpnHosts.joined(separator: "\n")
        }
    }

    private func check() async {
        guard let id = serviceID, let rt = services.getRuntime(id: id) else { return }
        checking = true
        await rt.checkStatus()
        status = rt.isRunning ? "\(rt.config.name) is running." : "\(rt.config.name) is not running. It starts on the next fetch, or start it now in Service Manager."
        checking = false
    }
}

/// Small labelled button for actions inside cards and rows.
struct SmallAction: View {
    let title: String
    let icon: String
    var role: ButtonRole?
    var disabled = false
    let action: () -> Void

    init(_ title: String, _ icon: String, role: ButtonRole? = nil, disabled: Bool = false, action: @escaping () -> Void) {
        self.title = title; self.icon = icon; self.role = role; self.disabled = disabled; self.action = action
    }

    var body: some View {
        Button(role: role, action: action) { Label(title, systemImage: icon) }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .tint(role == .destructive ? .red : nil)
            .disabled(disabled)
    }
}
