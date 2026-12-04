//
//  SettingsModule.swift
//  DevDash
//
//  Created by Dinesh Gamage on 2026-02-21.
//

import SwiftUI
import UserNotifications
import Security
import Combine

struct SettingsModule: DevDashModule {
    let id = "settings"
    let name = "Settings"
    let icon = "gearshape.fill"
    let description = "Backup and configuration"
    let accentColor = Color.blue

    func makeSidebarView() -> AnyView {
        AnyView(SettingsSidebarView())
    }

    func makeDetailView() -> AnyView {
        AnyView(SettingsDetailView())
    }

    // MARK: - Backup Support (not applicable for settings)

    var backupFileName: String {
        "settings.json"
    }

    func exportForBackup() async throws -> Data {
        // Settings module doesn't need backup
        return Data()
    }
}

// MARK: - Shared State

@MainActor
class SettingsState: ObservableObject {
    static let shared = SettingsState()

    let toastQueue = ToastQueue()
    @Published var selectedCategory: String? = "About"

    private init() {}
}

// MARK: - Sidebar View

struct SettingsSidebarView: View {
    @ObservedObject var state = SettingsState.shared
    @ObservedObject private var accentColor = AppTheme.AccentColor.shared

    // Define setting categories as simple items
    let categories: [SettingCategory] = [
        SettingCategory(id: "About", name: "About", icon: "info.circle"),
        SettingCategory(id: "StorageScan", name: "Storage Scan", icon: "internaldrive"),
        SettingCategory(id: "Backup", name: "Backup", icon: "arrow.triangle.2.circlepath"),
        SettingCategory(id: "CommandLine", name: "Command Line", icon: "terminal")
    ]

    var body: some View {
        ModuleSidebarList(
            toolbarButtons: [],  // No toolbar buttons for settings
            items: categories,
            emptyState: EmptyStateConfig(
                icon: "gearshape",
                title: "No Settings",
                subtitle: "No settings available"
            ),
            selectedItem: Binding(
                get: {
                    categories.first(where: { $0.id == state.selectedCategory })
                },
                set: { newValue in
                    state.selectedCategory = newValue?.id
                }
            )
        ) { category, isSelected in
            ModuleSidebarListItem(
                icon: .image(systemName: category.icon, color: accentColor.current),
                title: category.name,
                subtitle: nil,
                badge: nil,
                actions: [],
                isSelected: isSelected,
                onTap: {
                    state.selectedCategory = category.id
                }
            )
        }
        .onAppear {
            AppTheme.AccentColor.shared.set(.blue)
        }
    }
}

// MARK: - Setting Category Model

struct SettingCategory: Identifiable {
    let id: String
    let name: String
    let icon: String
}

// MARK: - Detail View

struct SettingsDetailView: View {
    @ObservedObject var state = SettingsState.shared

    var body: some View {
        switch state.selectedCategory {
        case "About":
            AboutDetailView()
        case "StorageScan":
            StorageScanSettingsView()
        case "Backup":
            BackupDetailView()
        case "CommandLine":
            CommandLineSettingsView()
        default:
            // Empty state
            VStack(spacing: 16) {
                Image(systemName: "gearshape")
                    .font(.system(size: 64))
                    .foregroundColor(.secondary)

                Text("Select a Setting")
                    .font(.title2)
                    .foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - Shared Page Layout

/// A settings page: summary (title, chips, one grey line) on the left, labelled tiles on the right, then sections.
struct SettingsPage<Tiles: View, Content: View>: View {
    let title: String
    var icon: String?
    var logo: String?
    var chips: [(String, Color)] = []
    var line: String?
    @ViewBuilder let tiles: () -> Tiles
    @ViewBuilder let content: () -> Content

    init(_ title: String, icon: String? = nil, logo: String? = nil, chips: [(String, Color)] = [], line: String? = nil,
         @ViewBuilder tiles: @escaping () -> Tiles, @ViewBuilder content: @escaping () -> Content) {
        self.title = title; self.icon = icon; self.logo = logo; self.chips = chips; self.line = line
        self.tiles = tiles; self.content = content
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 24) {
                        summary.fixedSize()
                        Spacer(minLength: 16)
                        HStack(spacing: 10) { tiles() }
                    }
                    VStack(alignment: .leading, spacing: 18) {
                        summary
                        FlowLayout(spacing: 10) { tiles() }
                    }
                }
                content()
            }
            .padding(.horizontal, 24).padding(.vertical, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(NSColor.windowBackgroundColor))
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                if let logo {
                    Image(logo).resizable().aspectRatio(contentMode: .fit).frame(width: 30, height: 30)
                } else if let icon {
                    Image(systemName: icon).font(.title3).foregroundColor(.accentColor)
                        .frame(width: 30, height: 30)
                        .background(Color.accentColor.opacity(0.13), in: RoundedRectangle(cornerRadius: 8))
                }
                Text(title).font(.title2.weight(.semibold)).lineLimit(1)
            }
            if !chips.isEmpty { ChipRow(chips: chips) }
            if let line { Text(line).font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true) }
        }
    }
}

/// A titled block on a settings page: heading, optional grey note, optional trailing button, then content.
struct SettingsSection<Trailing: View, Content: View>: View {
    let title: String
    var note: String?
    @ViewBuilder let trailing: () -> Trailing
    @ViewBuilder let content: () -> Content

    init(_ title: String, note: String? = nil, @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() },
         @ViewBuilder content: @escaping () -> Content) {
        self.title = title; self.note = note; self.trailing = trailing; self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(AppTheme.h2)
                    if let note { Text(note).font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true) }
                }
                Spacer(minLength: 12)
                trailing()
            }
            content()
        }
    }
}

/// A settings tile with a fixed width, like the ServiceManager detail page.
func settingsTile(_ title: String, _ icon: String, tint: Color? = nil, disabled: Bool = false,
                  _ action: @escaping () -> Void) -> some View {
    ActionTile(title, icon, tint: tint, disabled: disabled, action: action).frame(width: 88)
}

// MARK: - About Detail View

struct AboutDetailView: View {
    @ObservedObject private var registry = ModuleRegistry.shared
    @ObservedObject private var fda = FullDiskAccessManager.shared
    @State private var dataSize: Int64?
    @State private var notifications: String?

    private var version: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "Version \(v) (\(b))"
    }
    private var modules: [any DevDashModule] { registry.modules.filter { $0.id != "settings" && $0.showsInModuleList } }
    private static let dataFolder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("DevDash")

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                // Identity
                VStack(spacing: 10) {
                    // The bare hexagon logo, not the app icon (macOS draws app icons on a plate).
                    Image("DevDashLogo")
                        .resizable().aspectRatio(contentMode: .fit)
                        .frame(width: 136, height: 136)
                        .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
                    Text("DevDash").font(.system(size: 30, weight: .bold))
                    Text(version).font(.callout).foregroundColor(.secondary).textSelection(.enabled)
                    Text("Your Mac's control room for local development.").font(.title3).padding(.top, 6)
                    Text("Run services and containers, reach the cloud, keep repositories, databases and disk tidy, and talk to it with Jarvis.")
                        .font(.callout).foregroundColor(.secondary).multilineTextAlignment(.center)
                        .frame(maxWidth: 520).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.bottom, 28)

                Divider().frame(maxWidth: 640)

                // Modules (display only: switching modules from here left the window blank)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 18, alignment: .leading), count: 3),
                          alignment: .leading, spacing: 16) {
                    ForEach(modules, id: \.id) { m in
                        HStack(spacing: 10) {
                            Image(systemName: m.icon).foregroundColor(m.accentColor).frame(width: 22)
                            Text(m.name).font(.callout)
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                        .tip(m.description + (Self.shortcut(m.id).map { "  \($0)" } ?? ""))
                    }
                }
                .frame(maxWidth: 640)
                .padding(.vertical, 26)

                Divider().frame(maxWidth: 640)

                // Trust and status
                VStack(spacing: 12) {
                    HStack(spacing: 18) {
                        Label("Data on this Mac" + (dataSize.map { " · \(bytesText($0))" } ?? ""), systemImage: "internaldrive")
                            .onTapGesture { NSWorkspace.shared.activateFileViewerSelecting([Self.dataFolder]) }
                            .pointerStyle(.link).tip("Show in Finder")
                        Label("Secrets in Keychain", systemImage: "key")
                        Label("Encrypted backups", systemImage: "lock.shield")
                    }
                    .font(.callout).foregroundColor(.secondary)
                    HStack(spacing: 18) {
                        status("Full Disk Access", fda.hasChecked ? fda.hasFullDiskAccess : nil) { fda.openSystemSettings() }
                        status("Notifications", notifications.map { $0 == "On" }) {
                            if let u = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") { NSWorkspace.shared.open(u) }
                        }
                        status(signingTeam == nil ? "Signed ad-hoc" : "Signed", signingTeam != nil) {}
                    }
                    .font(.callout)
                }
                .padding(.vertical, 24)

                HStack(spacing: 6) {
                    Text("Built with SwiftUI for macOS ·").foregroundColor(.secondary)
                    Link("github.com/dinesh-gamage/devdash", destination: URL(string: "https://github.com/dinesh-gamage/devdash")!)
                }
                .font(.caption)
            }
            .padding(.horizontal, 32).padding(.vertical, 36)
            .frame(maxWidth: .infinity)
        }
        .task {
            fda.checkFullDiskAccess()
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            notifications = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional ? "On" : "Off"
            let url = Self.dataFolder
            dataSize = await Task.detached(priority: .utility) { Self.folderSize(url) }.value
        }
    }

    /// "✓ Full Disk Access" in green, or "✕ Notifications" in orange that opens the setting when clicked.
    private func status(_ title: String, _ on: Bool?, fix: @escaping () -> Void) -> some View {
        HStack(spacing: 5) {
            if let on {
                Image(systemName: on ? "checkmark.circle.fill" : "xmark.circle.fill").foregroundColor(on ? .green : .orange)
            } else {
                ProgressView().controlSize(.small)
            }
            Text(title).foregroundColor(on == false ? .primary : .secondary)
        }
        .contentShape(Rectangle())
        .onTapGesture { if on == false { fix() } }
        .pointerStyle(on == false ? .link : .default)
        .tip(on == false ? "Open the setting" : title)
    }

    static func shortcut(_ id: String) -> String? {
        HotKeys.modules.first { $0.id == id }.map { "⇧⌥\($0.label)" }
    }

    /// Team id of the running app's signature; nil when signed ad-hoc.
    private var signingTeam: String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(Bundle.main.bundleURL as CFURL, [], &code) == errSecSuccess, let code else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }

    nonisolated private static func folderSize(_ url: URL) -> Int64 {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys) else { return 0 }
        var total: Int64 = 0
        for case let f as URL in e {
            if let v = try? f.resourceValues(forKeys: Set(keys)), v.isRegularFile == true { total += Int64(v.totalFileAllocatedSize ?? 0) }
        }
        return total
    }
}

// MARK: - Feature Row Component

struct FeatureRow: View {
    let icon: String
    let title: String
    let description: String

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundColor(.secondary)
                .frame(width: 26)

            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.medium))
                Text(description)
                    .font(.callout)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .frame(minHeight: 48)
    }
}
