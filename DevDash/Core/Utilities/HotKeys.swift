//
//  HotKeys.swift
//  DevDash
//
//  System-wide shortcuts. Carbon hot keys work from any app and need no Accessibility permission.
//

import AppKit
import SwiftUI
import Carbon.HIToolbox

@MainActor
enum HotKeys {
    /// ⌥D brings DevDash forward. ⇧⌥ + letter opens a module. ⌥Space toggles the stats panel (StatusItemController).
    static let devDash = (key: kVK_ANSI_D, mods: optionKey)
    static let moduleMods = shiftKey | optionKey
    /// ⌥J opens or closes a Jarvis conversation from any app.
    static let jarvis = (key: kVK_ANSI_J, mods: optionKey)
    static let modules: [(id: String, key: Int, label: String)] = [
        ("service-manager", kVK_ANSI_S, "S"),
        ("ec2-manager", kVK_ANSI_E, "E"),
        ("route53-manager", kVK_ANSI_R, "R"),
        ("credentials-manager", kVK_ANSI_C, "C"),
        ("aws-vault-manager", kVK_ANSI_A, "A"),
        ("resource-monitor", kVK_ANSI_M, "M"),
        ("storage-manager", kVK_ANSI_F, "F"),
        ("docker-manager", kVK_ANSI_D, "D"),
        ("db-explorer", kVK_ANSI_B, "B"),
        ("repositories", kVK_ANSI_G, "G"),
        ("jarvis", kVK_ANSI_J, "J"),
    ]

    private static var actions: [UInt32: () -> Void] = [:]
    private static var refs: [UInt32: EventHotKeyRef] = [:]
    private static var installed = false

    /// Registers DevDash's and every module's shortcut. Call once at launch.
    static func registerAppShortcuts() {
        register(id: 100, key: devDash.key, mods: devDash.mods) { showMainWindow() }
        register(id: 101, key: jarvis.key, mods: jarvis.mods) { JarvisSession.shared.toggle() }
        for (i, m) in modules.enumerated() {
            register(id: 200 + UInt32(i), key: m.key, mods: moduleMods) { open(module: m.id) }
        }
    }

    /// The shortcut text shown in tooltips, e.g. "⇧⌥C".
    static func label(for moduleID: String) -> String? {
        modules.first { $0.id == moduleID }.map { "⇧⌥" + $0.label }
    }

    static func register(id: UInt32, key: Int, mods: Int, action: @escaping () -> Void) {
        installHandler()
        unregister(id: id)
        actions[id] = action
        var ref: EventHotKeyRef?
        RegisterEventHotKey(UInt32(key), UInt32(mods), EventHotKeyID(signature: OSType(0x44444B53), id: id),
                            GetApplicationEventTarget(), 0, &ref)
        refs[id] = ref
    }

    static func unregister(id: UInt32) {
        if let ref = refs.removeValue(forKey: id) { UnregisterEventHotKey(ref) }
        actions[id] = nil
    }

    static func open(module id: String) {
        UserDefaults.standard.set(id, forKey: "layout.selectedModuleId")
        UserDefaults.standard.set(false, forKey: "layout.showingModuleList")
        showMainWindow()
    }

    /// Reopens the main window after it was closed (set by WindowOpenerCapture).
    static var openMainWindow: (() -> Void)?

    static func showMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        if let window = NSApp.windows.first(where: { $0.canBecomeMain && $0.isVisible }) {
            window.makeKeyAndOrderFront(nil)
        } else {
            openMainWindow?()
        }
    }

    private static func installHandler() {
        guard !installed else { return }
        installed = true
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            let id = hk.id
            DispatchQueue.main.async { MainActor.assumeIsolated { HotKeys.actions[id]?() } }
            return noErr
        }, 1, &type, nil, nil)
    }
}


/// Hands SwiftUI's openWindow action to HotKeys, so a shortcut can bring the window back after it was closed.
struct WindowOpenerCapture: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Color.clear.onAppear { HotKeys.openMainWindow = { openWindow(id: "main") } }
    }
}
