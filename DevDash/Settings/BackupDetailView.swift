//
//  BackupDetailView.swift
//  DevDash
//
//  Created by Dinesh Gamage on 2026-02-21.
//

import SwiftUI

struct BackupDetailView: View {
    @ObservedObject private var backupManager = BackupManager.shared
    @ObservedObject private var moduleRegistry = ModuleRegistry.shared
    @ObservedObject private var authManager = BiometricAuthManager.shared
    @ObservedObject private var toastQueue = SettingsState.shared.toastQueue
    @State private var showingSetup = false
    @State private var showingPassphrasePrompt = false
    @State private var passphrase = ""
    @State private var confirmPassphrase = ""
    @State private var passphraseError: String?

    // Config fields
    @State private var s3Bucket = ""
    @State private var s3Path = ""
    @State private var selectedProfile = ""
    @State private var selectedRegion = ""

    // Error popup
    @State private var showingErrorDetails = false

    // Save feedback
    @State private var saveError: String?

    private let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    private var configured: Bool { backupManager.hasValidConfig() }
    private var hasPassphrase: Bool { FileEncryption.shared.hasPassphrase() }

    var body: some View {
        SettingsPage("Backup", icon: "arrow.triangle.2.circlepath", chips: chips, line: summaryLine) {
            if configured {
                settingsTile("Back Up Now", "icloud.and.arrow.up", tint: .accentColor,
                             disabled: backupManager.isBackupInProgress, performBackup)
            }
            if !backupManager.status.failedModules.isEmpty {
                settingsTile("View Errors", "exclamationmark.triangle", tint: .red) { showingErrorDetails = true }
            }
            settingsTile(configured ? "Edit Setup" : "Set Up", "gearshape", tint: configured ? nil : .accentColor, openSetup)
            settingsTile("Passphrase", "lock", openPassphrase)
        } content: {
            if backupManager.isBackupInProgress {
                TaskStatusView(state: .running("Backing up modules to S3"))
            }
            if !configured {
                Notice("Backup is not set up. Set a passphrase and an S3 bucket to store encrypted backups.")
            }
            modulesSection
            if configured { configurationSection }
        }
        .sheet(isPresented: $showingSetup) { setupSheet }
        .sheet(isPresented: $showingPassphrasePrompt) { passphrasePromptView }
        .sheet(isPresented: $showingErrorDetails) { errorDetailsView }
        .onAppear { loadConfig() }
    }

    // MARK: - Summary

    private var chips: [(String, Color)] {
        var c: [(String, Color)] = [configured ? ("Set up", .secondary) : ("Not set up", .orange)]
        c.append(hasPassphrase ? ("Encrypted", .green) : ("No passphrase", .orange))
        if backupManager.isBackupInProgress {
            c.append(("Backing up", .blue))
        } else if !backupManager.status.failedModules.isEmpty {
            c.append(("\(backupManager.status.failedModules.count) failed", .red))
        }
        return c
    }

    private var summaryLine: String {
        if let date = lastSuccessfulBackupDate { return "Last backup " + dateFormatter.string(from: date) + "." }
        return "No backup yet. Backups are encrypted with your passphrase and stored in AWS S3."
    }

    // Computed property for last successful backup
    private var lastSuccessfulBackupDate: Date? {
        backupManager.status.successfulModules.isEmpty ? nil : backupManager.status.lastBackupDate
    }

    // MARK: - Modules

    private var orderedModules: [any DevDashModule] {
        moduleRegistry.modules.filter { $0.id != "settings" } + moduleRegistry.modules.filter { $0.id == "settings" }
    }

    private var modulesSection: some View {
        let modules = orderedModules
        return SettingsSection("Modules", note: "What each module saved in the last backup.") {
            InfoBox {
                ForEach(Array(modules.enumerated()), id: \.element.id) { i, module in
                    if i > 0 { Divider() }
                    moduleBackupRow(for: module)
                }
            }
        }
    }

    // Module backup row with status indicator and progress
    private func moduleBackupRow(for module: any DevDashModule) -> some View {
        let failed = backupManager.status.failedModules.contains { $0.moduleName == module.name }
            && backupManager.moduleProgressMap[module.name] == nil
        return HStack(spacing: 12) {
            moduleStatusIndicator(for: module).frame(width: 18)
            Text(module.name).font(.callout.weight(.medium))
            Spacer(minLength: 12)
            moduleTrailing(for: module)
            if failed {
                Image(systemName: "chevron.right").font(.caption).foregroundColor(.secondary)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .pointerStyle(failed ? .link : nil)
        .onTapGesture { if failed { showingErrorDetails = true } }
    }

    @ViewBuilder
    private func moduleTrailing(for module: any DevDashModule) -> some View {
        if let p = backupManager.moduleProgressMap[module.name] {
            if !p.isComplete {
                Text(p.status).font(.caption).foregroundColor(.secondary)
                ProgressView(value: p.progress, total: 1.0)
                    .progressViewStyle(.linear)
                    .frame(width: 100)
                    .tint(p.progress > 0 ? .accentColor : .gray)
            } else if p.error == nil {
                ChipRow(chips: [("Saved", .green)])
            } else {
                ChipRow(chips: [(p.status == "Cancelled" ? "Cancelled" : "Failed", p.status == "Cancelled" ? .orange : .red)])
            }
        } else if let st = backupManager.status.moduleStatuses.first(where: { $0.moduleName == module.name }) {
            if st.success {
                if let t = st.timestamp {
                    Text(dateFormatter.string(from: t)).font(.caption).foregroundColor(.secondary)
                } else {
                    ChipRow(chips: [("Saved", .green)])
                }
            } else if st.errorMessage != nil {
                ChipRow(chips: [("Failed", .red)])
            } else {
                Text("Not backed up").font(.caption).foregroundColor(.secondary)
            }
        } else {
            Text("Not backed up").font(.caption).foregroundColor(.secondary)
        }
    }

    // Status indicator for each module
    @ViewBuilder
    private func moduleStatusIndicator(for module: any DevDashModule) -> some View {
        let moduleName = module.name

        if let moduleProgress = backupManager.moduleProgressMap[moduleName] {
            if !moduleProgress.isComplete {
                if moduleProgress.status == "Pending..." {
                    Circle().fill(Color.secondary.opacity(0.3)).frame(width: 8, height: 8)
                } else {
                    ProgressView().controlSize(.small)
                }
            } else if moduleProgress.error == nil {
                Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
            } else if moduleProgress.status == "Cancelled" {
                Image(systemName: "minus.circle.fill").foregroundColor(.orange)
            } else {
                Image(systemName: "xmark.circle.fill").foregroundColor(.red)
            }
        } else if let status = backupManager.status.moduleStatuses.first(where: { $0.moduleName == moduleName }) {
            Image(systemName: status.success ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundColor(status.success ? .green : .red)
        } else {
            Circle().fill(Color.secondary.opacity(0.3)).frame(width: 8, height: 8)
        }
    }

    // MARK: - Configuration

    private var configurationSection: some View {
        SettingsSection("Configuration", note: "Where backups go and which AWS profile uploads them.") {
            Button(action: openSetup) { Label("Edit", systemImage: "pencil") }
                .buttonStyle(.bordered).controlSize(.regular)
        } content: {
            InfoBox {
                infoLine("S3 bucket", backupManager.config?.s3Bucket ?? "", mono: true)
                Divider()
                infoLine("Path prefix", backupManager.config?.s3Path ?? "", mono: true)
                Divider()
                infoLine("AWS Vault profile", backupManager.config?.awsProfile ?? "")
                Divider()
                infoLine("Region", backupManager.config?.awsRegion ?? "", mono: true)
                Divider()
                infoLine("Encryption", hasPassphrase ? "AES-256-GCM, passphrase set" : "No passphrase",
                         color: hasPassphrase ? .primary : .orange)
            }
        }
    }

    // MARK: - Setup Sheet

    private var setupSheet: some View {
        SheetForm(configured ? "Edit Backup Setup" : "Set Up Backup",
                  subtitle: "Backups are encrypted with your passphrase, then uploaded to this S3 bucket with the AWS Vault profile.",
                  width: 640) {
            if let error = saveError { Notice(error, color: .red, icon: "xmark.octagon.fill") }
            if !hasPassphrase {
                Notice("Set the encryption passphrase before saving. Close this and use the Passphrase tile.")
            }
            field("S3 bucket") { InputField("my-devdash-backups", text: $s3Bucket, mono: true) }
            field("Path prefix") { InputField("devdash-backups/", text: $s3Path, mono: true) }
            field("AWS Vault profile") {
                AWSVaultProfilePicker(selectedProfile: $selectedProfile, selectedRegion: $selectedRegion)
            }
            field("AWS region", note: "Filled in from the profile when it has one.") {
                InputField("us-east-1", text: $selectedRegion, mono: true)
            }
        } footer: {
            Spacer()
            Button("Cancel") {
                saveError = nil
                loadConfig()
                showingSetup = false
            }
            .keyboardShortcut(.cancelAction)
            Button("Save", action: saveConfig)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(s3Bucket.isEmpty || s3Path.isEmpty || selectedProfile.isEmpty || selectedRegion.isEmpty || !hasPassphrase)
        }
    }

    private func field<C: View>(_ label: String, note: String? = nil, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.callout.weight(.medium))
            content()
            if let note { Text(note).font(.caption).foregroundColor(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Passphrase Prompt

    private var passphrasePromptView: some View {
        SheetForm(hasPassphrase ? "Change Encryption Passphrase" : "Set Encryption Passphrase",
                  subtitle: "This passphrase encrypts your backup files. You need it to restore backups on other devices.") {
            if let passphraseError { Notice(passphraseError, color: .red, icon: "xmark.octagon.fill") }
            field("Passphrase", note: "At least 8 characters.") {
                SecureField("Passphrase", text: $passphrase).textFieldStyle(.app)
            }
            field("Confirm passphrase",
                  note: !confirmPassphrase.isEmpty && passphrase != confirmPassphrase ? "The two entries do not match." : nil) {
                SecureField("Type it again", text: $confirmPassphrase).textFieldStyle(.app)
            }
        } footer: {
            Spacer()
            Button("Cancel") {
                passphrase = ""
                confirmPassphrase = ""
                passphraseError = nil
                showingPassphrasePrompt = false
            }
            .keyboardShortcut(.cancelAction)
            Button("Save Passphrase", action: savePassphrase)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(passphrase.count < 8 || passphrase != confirmPassphrase)
        }
    }

    // MARK: - Error Details View

    private var errorDetailsView: some View {
        let failed = backupManager.status.failedModules
        return SheetForm("Backup Errors",
                         subtitle: "\(failed.count) module\(failed.count == 1 ? "" : "s") failed in the last backup.",
                         width: 640, scrolls: true) {
            ForEach(failed) { moduleStatus in
                InfoBox {
                    HStack(spacing: 10) {
                        Image(systemName: "xmark.circle.fill").foregroundColor(.red)
                        Text(moduleStatus.moduleName).font(.callout.weight(.medium))
                        Spacer()
                    }
                    .padding(.horizontal, 14).frame(minHeight: 44)
                    if let error = moduleStatus.errorMessage {
                        Divider()
                        Text(error)
                            .font(.system(.callout, design: .monospaced))
                            .foregroundColor(.secondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        } footer: {
            Spacer()
            Button("Close") { showingErrorDetails = false }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
        }
        .frame(maxHeight: 560)
    }

    // MARK: - Actions

    private func openSetup() {
        saveError = nil
        loadConfig()
        showingSetup = true
    }

    private func openPassphrase() {
        passphrase = ""
        confirmPassphrase = ""
        passphraseError = nil
        showingPassphrasePrompt = true
    }

    private func loadConfig() {
        if let config = backupManager.config {
            s3Bucket = config.s3Bucket
            s3Path = config.s3Path
            selectedProfile = config.awsProfile
            selectedRegion = config.awsRegion
        }
    }

    private func saveConfig() {
        // Clear previous errors
        saveError = nil

        // Validate
        guard !s3Bucket.isEmpty else {
            saveError = "S3 Bucket is required"
            return
        }

        guard !s3Path.isEmpty else {
            saveError = "S3 Path is required"
            return
        }

        guard !selectedProfile.isEmpty else {
            saveError = "AWS Vault Profile is required"
            return
        }

        guard !selectedRegion.isEmpty else {
            saveError = "AWS Region is required"
            return
        }

        guard FileEncryption.shared.hasPassphrase() else {
            saveError = "Encryption passphrase must be set before saving"
            return
        }

        // Save config
        let config = BackupConfig(
            s3Bucket: s3Bucket.trimmingCharacters(in: .whitespaces),
            s3Path: s3Path.trimmingCharacters(in: .whitespaces),
            awsProfile: selectedProfile.trimmingCharacters(in: .whitespaces),
            awsRegion: selectedRegion.trimmingCharacters(in: .whitespaces)
        )
        backupManager.saveConfig(config)

        toastQueue.enqueue(message: "Configuration saved successfully")
        showingSetup = false
    }

    private func savePassphrase() {
        do {
            // Use authenticated context to prevent keychain password prompt
            let context = authManager.getAuthenticatedContext()
            try FileEncryption.shared.savePassphrase(passphrase, context: context)
            passphrase = ""
            confirmPassphrase = ""
            passphraseError = nil
            showingPassphrasePrompt = false
            toastQueue.enqueue(message: "Encryption passphrase saved successfully")
        } catch {
            passphraseError = "Could not save the passphrase: \(error.localizedDescription)"
        }
    }

    private func performBackup() {
        Task {
            do {
                try await backupManager.backupAllModules(modules: moduleRegistry.modules)
            } catch {
                print("Backup failed: \(error.localizedDescription)")
            }
        }
    }
}

// MARK: - AWS Vault Profile Picker

struct AWSVaultProfilePicker: View {
    @Binding var selectedProfile: String
    @Binding var selectedRegion: String
    @ObservedObject private var manager = AWSVaultManagerState.shared.manager

    var body: some View {
        SearchPicker(items: [PickItem(id: "", title: "No profile")]
                        + manager.profiles.map { PickItem(id: $0.name, title: $0.name, detail: $0.region) },
                     selection: $selectedProfile, placeholder: "Select a profile", icon: "person.badge.key")
        .onChange(of: selectedProfile) { oldValue, newValue in
            // Auto-fill region from selected profile
            if let profile = manager.profiles.first(where: { $0.name == newValue }),
               let region = profile.region, !region.isEmpty {
                selectedRegion = region
            }
        }
    }
}
