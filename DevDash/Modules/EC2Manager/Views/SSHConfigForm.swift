//
//  SSHConfigForm.swift
//  DevDash
//
//  SSH user, key and options. Used inside a FoldBox on the group and instance sheets.
//

import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct SSHConfigForm: View {
    @Binding var config: SSHConfig?
    var showInheritedHint: Bool = false
    var inheritedConfig: SSHConfig?

    @State private var isEnabled: Bool
    @State private var username: String
    @State private var keyPath: String
    @State private var customOptions: String

    init(config: Binding<SSHConfig?>, showInheritedHint: Bool = false, inheritedConfig: SSHConfig? = nil) {
        self._config = config
        self.showInheritedHint = showInheritedHint
        self.inheritedConfig = inheritedConfig

        let initialConfig = config.wrappedValue ?? SSHConfig()
        _isEnabled = State(initialValue: config.wrappedValue != nil)
        _username = State(initialValue: initialConfig.username)
        _keyPath = State(initialValue: initialConfig.keyPath)
        _customOptions = State(initialValue: initialConfig.customOptions)
    }

    /// One line for a FoldBox summary.
    static func summary(_ config: SSHConfig?, inherited: SSHConfig? = nil) -> String {
        if let c = config { return c.username + (c.keyPath.isEmpty ? "" : " · \(c.keyPath)") }
        if let i = inherited { return "From the group: \(i.username)" }
        return "Not set"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if showInheritedHint {
                InfoBox {
                    CheckRow(on: isEnabled, toggle: toggleOwn) {
                        Text("Use its own SSH settings instead of the group's"); Spacer(minLength: 0)
                    }
                }
                if !isEnabled {
                    if let inherited = inheritedConfig {
                        Text("Uses the group's: \(inherited.username)" + (inherited.keyPath.isEmpty ? "" : " with \(inherited.keyPath)"))
                            .font(.callout).foregroundColor(.secondary)
                    } else {
                        Notice("The group has no SSH settings either. SSH and tunnels need them.")
                    }
                }
            }

            if isEnabled || !showInheritedHint {
                FormField(label: "Username") {
                    TextField("ubuntu", text: $username)
                        .textFieldStyle(.app)
                        .onChange(of: username) { _, _ in updateConfig() }
                }
                FormField(label: "SSH key", hint: "For example ~/.ssh/lucysaas.pem") {
                    HStack(spacing: 8) {
                        TextField("~/.ssh/id_rsa", text: $keyPath)
                            .textFieldStyle(.app)
                            .font(.system(.body, design: .monospaced))
                            .onChange(of: keyPath) { _, _ in updateConfig() }
                        Button("Browse") { selectKeyFile() }
                    }
                }
                FormField(label: "Extra SSH options", hint: "Optional flags added to every ssh command.") {
                    TextField("-o ServerAliveInterval=30", text: $customOptions)
                        .textFieldStyle(.app)
                        .font(.system(.body, design: .monospaced))
                        .onChange(of: customOptions) { _, _ in updateConfig() }
                }
                if let problem = SSHConfig(username: username, keyPath: keyPath, customOptions: customOptions).problem {
                    Notice(problem, color: .red)
                }
            }
        }
    }

    private func toggleOwn() {
        isEnabled.toggle()
        config = isEnabled ? SSHConfig(username: username, keyPath: keyPath, customOptions: customOptions) : nil
    }

    private func updateConfig() {
        config = SSHConfig(username: username, keyPath: keyPath, customOptions: customOptions)
    }

    private func selectKeyFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "Select SSH Private Key"
        panel.allowedContentTypes = [.item]

        // Start in ~/.ssh if it exists
        let sshDir = NSString(string: "~/.ssh").expandingTildeInPath
        if FileManager.default.fileExists(atPath: sshDir) {
            panel.directoryURL = URL(fileURLWithPath: sshDir)
        }

        if panel.runModal() == .OK, let url = panel.url {
            // Convert to tilde path if in home directory
            let path = url.path
            let homePath = NSString(string: "~").expandingTildeInPath
            if path.hasPrefix(homePath) {
                keyPath = "~" + path.dropFirst(homePath.count)
            } else {
                keyPath = path
            }
            updateConfig()
        }
    }
}
