//
//  TunnelForm.swift
//  DevDash
//
//  Fields for an SSH tunnel. Placed inside a SheetForm by Add and Edit.
//

import SwiftUI

struct TunnelForm: View {
    @Binding var tunnel: SSHTunnel
    @Binding var isValid: Bool
    let instances: [EC2Instance]

    @State private var name: String
    @State private var localPort: String
    @State private var remoteHost: String
    @State private var remotePort: String
    @State private var selectedBastionId: UUID?

    init(tunnel: Binding<SSHTunnel>, isValid: Binding<Bool>, instances: [EC2Instance]) {
        self._tunnel = tunnel
        self._isValid = isValid
        self.instances = instances

        let t = tunnel.wrappedValue
        _name = State(initialValue: t.name)
        _localPort = State(initialValue: String(t.localPort))
        _remoteHost = State(initialValue: t.remoteHost)
        _remotePort = State(initialValue: String(t.remotePort))
        _selectedBastionId = State(initialValue: t.bastionInstanceId)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            FormField(label: "Name") {
                TextField("MongoDB", text: $name)
                    .textFieldStyle(.app)
                    .onChange(of: name) { _, _ in updateTunnel() }
            }
            FormField(label: "Through instance (bastion)") {
                if instances.isEmpty {
                    Text("No instances in this group yet").font(.callout).foregroundColor(.orange)
                        .frame(minHeight: 30, alignment: .leading)
                } else {
                    HStack {
                        Picker(selection: $selectedBastionId) {
                            Text("Select an instance").tag(nil as UUID?)
                            ForEach(instances) { instance in
                                Text(instance.name).tag(instance.id as UUID?)
                            }
                        } label: { EmptyView() }
                        .labelsHidden().fixedSize()
                        .onChange(of: selectedBastionId) { _, _ in updateTunnel() }
                        Spacer(minLength: 0)
                    }
                }
            }
        }

        HStack(alignment: .top, spacing: 16) {
            FormField(label: "Local port", width: 130) {
                TextField("10000", text: $localPort)
                    .textFieldStyle(.app)
                    .font(.system(.body, design: .monospaced))
                    .onChange(of: localPort) { _, _ in updateTunnel() }
            }
            FormField(label: "Remote host") {
                TextField("db.internal", text: $remoteHost)
                    .textFieldStyle(.app)
                    .font(.system(.body, design: .monospaced))
                    .onChange(of: remoteHost) { _, _ in updateTunnel() }
            }
            FormField(label: "Remote port", width: 130) {
                TextField("27017", text: $remotePort)
                    .textFieldStyle(.app)
                    .font(.system(.body, design: .monospaced))
                    .onChange(of: remotePort) { _, _ in updateTunnel() }
            }
        }

        Label(previewText, systemImage: "arrow.right.circle")
            .font(.callout).foregroundColor(.secondary)
            .fixedSize(horizontal: false, vertical: true)

        if !validationMessage.isEmpty {
            Notice(validationMessage)
        }
    }

    private var previewText: String {
        let bastion = selectedBastionId.flatMap { id in instances.first(where: { $0.id == id }) }?.name ?? "the bastion"
        return "localhost:\(localPort.isEmpty ? "LOCAL_PORT" : localPort) goes to \(remoteHost.isEmpty ? "REMOTE_HOST" : remoteHost):\(remotePort.isEmpty ? "REMOTE_PORT" : remotePort) through \(bastion)."
    }

    private var validationMessage: String {
        if name.trimmingCharacters(in: .whitespaces).isEmpty {
            return "Name is required"
        }

        if selectedBastionId == nil {
            return "Bastion instance is required"
        }

        guard let local = Int(localPort), local >= 1, local <= 65535 else {
            return "Local port must be between 1 and 65535"
        }

        if remoteHost.trimmingCharacters(in: .whitespaces).isEmpty {
            return "Remote host is required"
        }

        guard let remote = Int(remotePort), remote >= 1, remote <= 65535 else {
            return "Remote port must be between 1 and 65535"
        }

        return ""
    }

    private func updateTunnel() {
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        let trimmedHost = remoteHost.trimmingCharacters(in: .whitespaces)
        let local = Int(localPort) ?? 0
        let remote = Int(remotePort) ?? 0

        let valid = !trimmedName.isEmpty &&
                    selectedBastionId != nil &&
                    local >= 1 && local <= 65535 &&
                    !trimmedHost.isEmpty &&
                    remote >= 1 && remote <= 65535

        isValid = valid

        if valid, let bastionId = selectedBastionId {
            tunnel = SSHTunnel(
                id: tunnel.id,
                name: trimmedName,
                localPort: local,
                remoteHost: trimmedHost,
                remotePort: remote,
                bastionInstanceId: bastionId
            )
        }
    }
}
