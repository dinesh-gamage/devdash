//
//  ServiceControlsCard.swift
//  DevDash
//
//  The Controls card in the menu bar panel: an on/off switch for each pinned service.
//  Pin a service from the Service Manager list. Example: "Keep Awake" running `caffeinate -dimsu -w $PPID`.
//

import SwiftUI

struct ServiceControlsCard: View {
    /// The panel shows before the Touch ID login. Services stay out of it until then.
    @ObservedObject private var auth = BiometricAuthManager.shared
    @State private var pinned: [ServiceInfo] = []

    var body: some View {
        if auth.isAuthenticated {
            controls
        } else {
            PanelCard("Controls", value: "Locked") {
                Text("Unlock DevDash to use pinned services.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var manager: ServiceManager { ServiceManagerState.shared.manager }

    private var controls: some View {
        Group {
            if !pinned.isEmpty {
                PanelCard("Controls", value: "") {
                    ForEach(pinned) { row($0) }
                }
            }
        }
        // pinnedList only publishes when a pinned service changes, not on every log line.
        .onReceive(manager.$pinnedList) { pinned = $0 }
        .onAppear(perform: checkStatus)
    }

    private func row(_ s: ServiceInfo) -> some View {
        HStack(spacing: 8) {
            Circle().fill(s.isRunning ? AppTheme.statusRunning : AppTheme.statusStopped).frame(width: 7, height: 7)
            Text(s.name).font(.callout).lineLimit(1).truncationMode(.middle)
            if s.hasPortConflict && !s.isRunning {
                Image(systemName: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.yellow)
                    .help("Port \(s.port ?? 0) is in use. Open Service Manager to fix.")
            }
            Spacer()
            if s.processingAction != nil { ProgressView().controlSize(.small) }
            Toggle("", isOn: Binding(
                get: { s.isRunning },
                set: { on in
                    guard let runtime = manager.getRuntime(id: s.id) else { return }
                    on ? runtime.start() : runtime.stop()
                }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .disabled(s.processingAction != nil)
        }
        .help(s.command)
    }

    /// Services tracked by port or check command may have changed outside DevDash. Checked once per panel open.
    private func checkStatus() {
        for s in manager.pinnedList {
            guard let runtime = manager.getRuntime(id: s.id),
                  runtime.config.checkCommand != nil || runtime.config.port != nil else { continue }
            Task { await runtime.checkStatus() }
        }
    }
}
