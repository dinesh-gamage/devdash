//
//  ContentView.swift
//  DevDash
//
//  Created by Dinesh Gamage on 2026-02-20.
//

import SwiftUI

struct ContentView: View {
    @ObservedObject var registry = ModuleRegistry.shared
    @ObservedObject private var order = SidebarOrder.shared
    // Layout is remembered across launches (UserDefaults).
    @AppStorage("layout.selectedModuleId") private var selectedModuleId: String?
    @AppStorage("layout.showingModuleList") private var showingModuleList = true
    @AppStorage("layout.sidebarShown") private var sidebarShown = true
    @AppStorage("layout.sidebarWidth") private var sidebarWidth = 300.0

    // Module toast queues
    @ObservedObject var serviceToastQueue = ServiceManagerState.shared.toastQueue
    @ObservedObject var ec2ToastQueue = EC2ManagerState.shared.toastQueue
    @ObservedObject var route53ToastQueue = Route53ManagerState.shared.toastQueue
    @ObservedObject var dockerToastQueue = DockerManagerState.shared.toastQueue
    @ObservedObject var vmToastQueue = VMManagerState.shared.toastQueue
    @ObservedObject var credentialsToastQueue = CredentialsManagerState.shared.toastQueue
    @ObservedObject var awsVaultToastQueue = AWSVaultManagerState.shared.toastQueue
    @ObservedObject var settingsToastQueue = SettingsState.shared.toastQueue
    @ObservedObject var dbToastQueue = DBExplorerState.shared.toastQueue
    @ObservedObject var scriptsToastQueue = ScriptsState.shared.toastQueue
    @ObservedObject var reposToastQueue = RepositoriesState.shared.toastQueue

    var selectedModule: (any DevDashModule)? {
        guard let id = selectedModuleId else { return nil }
        return registry.getModule(byId: id)
    }

    var body: some View {
        NavigationSplitView(columnVisibility: Binding(
            get: { sidebarShown ? .all : .detailOnly },
            set: { sidebarShown = $0 != .detailOnly }
        )) {
            // Single unified sidebar
            VStack(spacing: 0) {
                // Persistent header - always visible
                HStack(spacing: 12) {
                    // Back button (only visible when in module view)
                    if !showingModuleList {
                        VariantButton(icon: "chevron.left", variant: .primary, tooltip: "Back to Modules") {
                            withAnimation {
                                showingModuleList = true
                                selectedModuleId = nil
                            }
                        }
                    }

                    // Logo, title, and subtitle grouped together
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 12) {
                            // DevDash logo
                            Image("DevDashLogo")
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(width: 36, height: 36)

                            Text("DevDash")
                                .font(AppTheme.h1)
                        }

                        Text("Developer Dashboard")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }

                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(
                    LinearGradient(
                        colors: [AppTheme.gradientPrimary.opacity(0.05), AppTheme.gradientSecondary.opacity(0.05)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )

                Divider()

                // Sidebar content
                if showingModuleList {
                    // Show module list
                    VStack(spacing: 0) {
                        List {
                            let modules = order.sorted(registry.modules.filter { $0.id != "settings" && $0.showsInModuleList }.map(ModuleRow.init), key: "modules")
                            Section("Modules") {
                                ForEach(modules) { row in
                                    let module = row.module
                                    // A tap gesture, not a Button: a Button takes the mouse-down and blocks drag to reorder.
                                    ModuleListItem(module: module)
                                        .contentShape(Rectangle())
                                        .onTapGesture {
                                            withAnimation {
                                                selectedModuleId = module.id
                                                showingModuleList = false
                                            }
                                        }
                                    .help(HotKeys.label(for: module.id).map { "\(module.name)  \($0)" } ?? module.name)
                                    .listRowSeparator(.hidden)
                                }
                                // Drag modules into your own order. Saved by id (SidebarOrder).
                                .onMove { order.move(modules, key: "modules", from: $0, to: $1) }
                            }
                        }
                        .listStyle(.plain)

                        // Settings button at bottom
                        Divider()

                        if let settingsModule = registry.getModule(byId: "settings") {
                            HStack(spacing: 12) {
                                HexIcon(systemName: settingsModule.icon, color: settingsModule.accentColor, size: 36,
                                        highlighted: selectedModuleId == "settings")

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(settingsModule.name)
                                        .font(.body)
                                        .fontWeight(.medium)

                                    Text(settingsModule.description)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                }

                                Spacer()
                            }
                            .padding(.vertical, 6)
                            .padding(.horizontal, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(selectedModuleId == "settings" ? settingsModule.accentColor.opacity(0.08) : AppTheme.clearColor)
                            )
                            .contentShape(Rectangle())
                            .onTapGesture {
                                withAnimation {
                                    selectedModuleId = "settings"
                                    showingModuleList = false
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                        }
                    }
                } else if let module = selectedModule {
                    // Module name section
                    VStack(spacing: 0) {
                        HStack(spacing: 10) {
                            Image(systemName: module.icon)
                                .font(.title3)
                                .foregroundColor(module.accentColor)

                            Text(module.name)
                                .font(AppTheme.h2)

                            Spacer()
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .background(module.accentColor.opacity(0.08))

                        Divider()

                        // Show selected module's sidebar content
                        module.makeSidebarView()
                    }
                }
            }
            .background(GeometryReader { geo in
                Color.clear.onChange(of: geo.size.width) { _, width in
                    if width >= 250 { sidebarWidth = width }
                }
            })
            .navigationSplitViewColumnWidth(min: 250, ideal: sidebarWidth, max: 400)
        } detail: {
            // Detail pane
            if let module = selectedModule {
                module.makeDetailView()
            } else {
                // Dashboard/Home view
                HiveView(onSelectModule: { moduleId in
                    withAnimation {
                        selectedModuleId = moduleId
                        showingModuleList = false
                    }
                })
            }
        }
        .onChange(of: selectedModuleId) { oldValue, newValue in
            if newValue == "service-manager" {
                ServiceManagerState.shared.manager.checkAllServices()
            }
        }
        .toastQueue(serviceToastQueue)
        .toastQueue(ec2ToastQueue)
        .toastQueue(route53ToastQueue)
        .toastQueue(dockerToastQueue)
        .toastQueue(vmToastQueue)
        .toastQueue(credentialsToastQueue)
        .toastQueue(awsVaultToastQueue)
        .toastQueue(settingsToastQueue)
        .toastQueue(dbToastQueue)
        .toastQueue(scriptsToastQueue)
        .toastQueue(reposToastQueue)
        .background(WindowFrameAutosave(name: "DevDashMain"))
        .background(TitleBarDoubleClick())
    }
}

/// Saves and restores the window's size and position under a fixed name, so it survives rebuilds
/// (SwiftUI's own key is built from view type names and changes when the view tree does).
private struct WindowFrameAutosave: NSViewRepresentable {
    let name: String

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            guard let window = view.window, window.frameAutosaveName != name else { return }
            window.setFrameUsingName(name)
            window.setFrameAutosaveName(name)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

/// The title bar is hidden, so double-clicking the top of the window did nothing. A double-click in the top strip
/// (sidebar header or content header) now does what macOS is set to do: zoom (fill), minimise, or nothing
/// (System Settings › Desktop & Dock › "Double-click a window's title bar to").
private struct TitleBarDoubleClick: NSViewRepresentable {
    static let strip: CGFloat = 64

    final class Coordinator { var monitor: Any? }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak view] e in
            guard e.clickCount == 2, let window = view?.window, e.window === window,
                  let content = window.contentView,
                  e.locationInWindow.y >= content.bounds.height - Self.strip else { return e }
            switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize" {
            case "Minimize": window.miniaturize(nil)
            case "None": break
            default: window.zoom(nil)
            }
            return e
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        if let m = coordinator.monitor { NSEvent.removeMonitor(m) }
    }
}

// MARK: - Module List Item

struct ModuleListItem: View {
    let module: any DevDashModule
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 12) {
            HexIcon(systemName: module.icon, color: module.accentColor, size: 36, highlighted: isHovered)

            VStack(alignment: .leading, spacing: 2) {
                Text(module.name)
                    .font(.body)
                    .fontWeight(.medium)

                Text(module.description)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            Spacer()
            ShortcutBadge(moduleID: module.id)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isHovered ? module.accentColor.opacity(0.08) : AppTheme.clearColor)
        )
        .animation(.easeInOut(duration: 0.15), value: isHovered)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

// MARK: - Module Card

struct ModuleCard: View {
    let module: any DevDashModule
    let onTap: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: onTap) {
            VStack(spacing: 16) {
                // Icon
                Image(systemName: module.icon)
                    .font(.system(size: 48))
                    .foregroundColor(module.accentColor)
                    .frame(width: 80, height: 80)
                    .background(
                        Circle()
                            .fill(module.accentColor.opacity(0.1))
                    )

                // Title and description
                VStack(spacing: 6) {
                    Text(module.name)
                        .font(.title3)
                        .fontWeight(.semibold)
                        .foregroundColor(.primary)

                    Text(module.description)
                        .font(.callout)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                // Action hint
                HStack(spacing: 4) {
                    Text("Open")
                        .font(.caption)
                        .fontWeight(.medium)
                    Image(systemName: "arrow.right")
                        .font(.caption)
                    ShortcutBadge(moduleID: module.id).padding(.leading, 4)
                }
                .foregroundColor(module.accentColor)
                .opacity(isHovered ? 1 : 0.7)
            }
            .padding(24)
            .frame(maxWidth: .infinity, minHeight: 240)
            .background(
                RoundedRectangle(cornerRadius: 16)
                    .fill(Color(NSColor.controlBackgroundColor))
                    .shadow(
                        color: isHovered ? module.accentColor.opacity(0.3) : AppTheme.shadowColor,
                        radius: isHovered ? 12 : 6,
                        y: isHovered ? 6 : 3
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16)
                    .stroke(
                        isHovered ? module.accentColor.opacity(0.3) : AppTheme.clearColor,
                        lineWidth: 2
                    )
            )
            .scaleEffect(isHovered ? 1.02 : 1.0)
            .animation(.easeInOut(duration: 0.2), value: isHovered)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

// MARK: - Shortcut Badge

/// The module's global shortcut as a small key cap, e.g. ⇧⌥C. Nothing for modules without one.
struct ShortcutBadge: View {
    let moduleID: String

    var body: some View {
        if let label = HotKeys.label(for: moduleID) {
            Text(label)
                .font(.system(.caption, design: .rounded).weight(.medium))
                .foregroundColor(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 5).stroke(Color.secondary.opacity(0.4), lineWidth: 1))
                .help("Opens from any app")
        }
    }
}

/// A module in the module list, so it can be ordered by id.
private struct ModuleRow: Identifiable {
    let module: any DevDashModule
    var id: String { module.id }
}
