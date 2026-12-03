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
        SettingsPage(
            "DevDash",
            logo: "DevDashLogo",
            chips: [(version, .secondary), ("macOS \(ProcessInfo.processInfo.operatingSystemVersionString.replacingOccurrences(of: "Version ", with: ""))", .secondary),
                    ("\(modules.count) modules", .secondary)],
            line: "Local development workflow manager. Built with SwiftUI."
        ) {
            EmptyView()
        } content: {
            SettingsSection("Modules", note: "Each shortcut opens its module from any app. \u{2325}D opens DevDash.") {
                InfoBox {
                    ForEach(Array(modules.enumerated()), id: \.element.id) { i, m in
                        if i > 0 { Divider() }
                        HStack(spacing: 12) {
                            Image(systemName: m.icon)
                                .font(.title3)
                                .foregroundColor(m.accentColor)
                                .frame(width: 32, height: 32)
                                .background(m.accentColor.opacity(0.1))
                                .cornerRadius(8)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(m.name).font(.callout.weight(.medium))
                                Text(m.description).font(.callout).foregroundColor(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 8)
                            ShortcutBadge(moduleID: m.id)
                        }
                    }
                }
            }
            SettingsSection("Where your data lives") {
                InfoBox {
                    dataRow("folder", "App data", Self.dataFolder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"),
                            value: dataSize.map(bytesText) ?? "Measuring") {
                        Button { NSWorkspace.shared.activateFileViewerSelecting([Self.dataFolder]) } label: { Image(systemName: "arrow.up.forward.app") }
                            .buttonStyle(.plain).foregroundColor(.secondary).pointerStyle(.link).tip("Show in Finder")
                    }
                    Divider()
                    dataRow("slider.horizontal.3", "Settings and lists", "User defaults of this app")
                    Divider()
                    dataRow("key", "Secrets", "Apple Keychain, behind Touch ID")
                    Divider()
                    dataRow("lock.shield", "Backups", "AWS S3, encrypted with AES-256-GCM")
                }
            }
            SettingsSection("Permissions") {
                InfoBox {
                    permissionRow("externaldrive", "Full Disk Access", "Lets Storage measure every folder",
                                  on: fda.hasChecked ? fda.hasFullDiskAccess : nil) {
                        Button("Open Settings") { fda.openSystemSettings() }
                    }
                    Divider()
                    permissionRow("bell", "Notifications", "Finished tasks and idle stops",
                                  on: notifications.map { $0 == "On" }) { EmptyView() }
                    Divider()
                    permissionRow("signature", "Code signing", signingTeam == nil
                                  ? "Signed ad-hoc. macOS forgets permissions after each build."
                                  : "Signed by team \(signingTeam!). Permissions are kept.",
                                  on: signingTeam != nil, onText: "Team", offText: "Ad-hoc") { EmptyView() }
                }
            }
        }
        .task {
            fda.checkFullDiskAccess()
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            notifications = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional ? "On" : "Off"
            let url = Self.dataFolder
            dataSize = await Task.detached(priority: .utility) { Self.folderSize(url) }.value
        }
    }

    private func dataRow<T: View>(_ icon: String, _ title: String, _ detail: String, value: String? = nil,
                                  @ViewBuilder trailing: () -> T = { EmptyView() }) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.title3).foregroundColor(.secondary).frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.medium))
                Text(detail).font(.callout).foregroundColor(.secondary).textSelection(.enabled)
            }
            Spacer(minLength: 8)
            if let value { Text(value).font(.callout.monospacedDigit()).foregroundColor(.secondary) }
            trailing()
        }
    }

    private func permissionRow<T: View>(_ icon: String, _ title: String, _ detail: String, on: Bool?,
                                        onText: String = "On", offText: String = "Off",
                                        @ViewBuilder action: () -> T) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.title3).foregroundColor(.secondary).frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.medium))
                Text(detail).font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if on == false { action() }
            if let on {
                ChipRow(chips: [(on ? onText : offText, on ? .green : .orange)])
            } else {
                ProgressView().controlSize(.small)
            }
        }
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
