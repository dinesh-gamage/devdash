//
//  DevDashApp.swift
//  DevDash
//
//  Created by Dinesh Gamage on 2026-02-14.
//

import SwiftUI

// MARK: - App Delegate

class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            HotKeys.registerAppShortcuts()
            StatusItemController.shared.apply()
            WakeListener.shared.apply()   // "Hey Jarvis", only if turned on and already allowed
            JarvisReminders.shared.start()   // todos, reminders and health breaks
            // macOS puts icons that are not a rounded square on a plate; while DevDash runs, show the bare hexagon.
            if let hex = NSImage(named: "DockHexagon") { NSApp.applicationIconImage = hex }
        }
        ControlServer.shared.start()
        // Once a day, 5 minutes after launch: measure what fills the disk, at low priority, for Disk Usage.
        Task(priority: .background) {
            try? await Task.sleep(for: .seconds(300))
            await DiskBreakdownModel.warmUp()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        ControlServer.shared.stop()
    }

    /// Asks which running services to stop (QuitPrompt).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated { QuitPrompt.shouldTerminate() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Keep app running when window is closed
        return false
    }
}

// MARK: - App

@main
struct DevDashApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var authManager = BiometricAuthManager.shared

    init() {
        // Register all modules
        registerModules()
    }

    var body: some Scene {
        WindowGroup(id: "main") {
            ZStack {
                ContentView()
                    .background(WindowOpenerCapture())
                    .controlSize(.extraLarge)   // big, easy-to-hit buttons and pickers everywhere

                // Authentication gate overlay
                if !authManager.isAuthenticated {
                    AuthenticationGateView()
                }
            }
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1400, height: 900)
        .commands {
            CommandGroup(after: .windowSize) {
                // The hidden title bar leaves nothing to double-click, so offer a one-key way to fill the screen.
                Button("Fill Screen") {
                    guard let window = NSApp.keyWindow, let screen = window.screen else { return }
                    window.setFrame(screen.visibleFrame, display: true, animate: true)
                }
                .keyboardShortcut("f", modifiers: [.command, .option])
            }
        }
    }

    @MainActor
    private func registerModules() {
        let registry = ModuleRegistry.shared

        // Register Service Manager module
        registry.register(ServiceManagerModule())

        // Register EC2 Manager module
        registry.register(EC2ManagerModule())

        // Register Route 53 Records module
        registry.register(Route53ManagerModule())

        // Register Credentials Manager module
        registry.register(CredentialsManagerModule())

        // Register AWS Vault Manager module
        registry.register(AWSVaultManagerModule())

        // Register Resource Monitor module
        registry.register(ResourceMonitorModule())

        // Register Storage Manager module
        registry.register(StorageManagerModule())

        // Register Docker Manager module
        registry.register(DockerManagerModule())
        registry.register(VMManagerModule())

        // Register DB Explorer module
        registry.register(DBExplorerModule())
        registry.register(ScriptsModule())
        registry.register(RepositoriesModule())
        registry.register(JarvisModule())

        // Register Settings module
        registry.register(SettingsModule())
    }
}
