//
//  ServiceControlsView.swift
//  DevDash
//
//  The Controls tab of the menu bar panel: one card per pinned service with its status and Start/Stop/Restart.
//  Pin a service from the Service Manager list. Example: "Keep Awake" running `caffeinate -dimsu -w $PPID`.
//

import SwiftUI

struct ServiceControlsView: View {
    /// The panel shows before the Touch ID login. Services stay out of it until then.
    @ObservedObject private var auth = BiometricAuthManager.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if auth.isAuthenticated {
                    PinnedServiceCards()
                } else {
                    note("lock.fill", "Unlock DevDash to use controls.")
                }
            }
            .padding(14)
        }
    }
}

private struct PinnedServiceCards: View {
    @State private var pinned: [ServiceInfo] = []
    @State private var stacks: [StackInfo] = []
    private var manager: ServiceManager { ServiceManagerState.shared.manager }

    var body: some View {
        Group {
            if pinned.isEmpty && stacks.isEmpty {
                note("pin", "Nothing pinned. Use the pin button on a stack or service in Service Manager.")
            } else {
                ForEach(stacks) { StackControlCard(stack: $0) }
                ForEach(pinned) { ServiceControlCard(service: $0, manager: manager) }
            }
        }
        // Both lists only publish when a pinned item changes, not on every log line.
        .onReceive(manager.$pinnedList) { pinned = $0 }
        .onReceive(StackManager.shared.$pinnedInfos) { stacks = $0 }
        .onAppear(perform: checkStatus)
    }

    /// Services tracked by port or check command may have changed outside DevDash. Checked once per open.
    private func checkStatus() {
        for s in manager.pinnedList {
            guard let runtime = manager.getRuntime(id: s.id),
                  runtime.config.checkCommand != nil || runtime.config.port != nil else { continue }
            Task { await runtime.checkStatus() }
        }
    }
}

private struct StackControlCard: View {
    let stack: StackInfo

    private var running: Bool { stack.status == .up || stack.status == .partial }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "square.stack.3d.up.fill").foregroundColor(stack.status.color).frame(width: 14)
            VStack(alignment: .leading, spacing: 2) {
                Text(stack.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(stack.status.isWorking ? stack.status.label : "\(stack.status.label) · \(stack.running)/\(stack.total)")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            StackActionButtons(info: stack)
        }
        .padding(10)
        .background {
            if running || stack.status.isWorking {
                RoundedRectangle(cornerRadius: 10).fill(.regularMaterial)
            } else {
                RoundedRectangle(cornerRadius: 10).fill(.quaternary.opacity(0.3))
            }
        }
        .opacity(running || stack.status.isWorking ? 1 : 0.6)
    }
}

private struct ServiceControlCard: View {
    let service: ServiceInfo
    let manager: ServiceManager

    private var busy: Bool { service.processingAction != nil }

    /// Same words and dot colours as the Service Manager detail view.
    private var statusText: String {
        switch service.processingAction {
        case .starting: return "Starting…"
        case .stopping: return "Stopping…"
        case .restarting, .killingAndRestarting: return "Restarting…"
        case nil:
            if service.isRunning { return service.isExternallyManaged ? "Running outside DevDash" : "Running" }
            if service.hasPortConflict { return "Port \(service.port ?? 0) in use" }
            return "Stopped"
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(service.isRunning ? AppTheme.statusRunning : AppTheme.statusStopped)
                .frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text(service.name).font(.subheadline.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                Text(statusText).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            // Same buttons as the Service Manager list row.
            if service.isRunning {
                VariantButton(icon: "stop.fill", variant: .danger, tooltip: "Stop",
                              isLoading: service.processingAction == .stopping) { run { $0.stop() } }
                VariantButton(icon: "arrow.clockwise", variant: .primary, tooltip: "Restart",
                              isLoading: service.processingAction == .restarting) { run { $0.restart() } }
            } else {
                VariantButton(icon: "play.fill", variant: .primary, tooltip: "Start",
                              isLoading: service.processingAction == .starting) { run { $0.start() } }
            }
        }
        .disabled(busy)
        .padding(10)
        .background {
            // Running: frosted card that stands out. Stopped: flat and greyed out.
            if service.isRunning {
                RoundedRectangle(cornerRadius: 10).fill(.regularMaterial)
            } else {
                RoundedRectangle(cornerRadius: 10).fill(.quaternary.opacity(0.3))
            }
        }
        .opacity(service.isRunning || busy ? 1 : 0.6)
        .animation(.easeOut(duration: 0.15), value: service.isRunning)
        .help(service.command)
    }

    private func run(_ action: (ServiceRuntime) -> Void) {
        if let runtime = manager.getRuntime(id: service.id) { action(runtime) }
    }
}

private func note(_ icon: String, _ text: String) -> some View {
    HStack(spacing: 8) {
        Image(systemName: icon).foregroundStyle(.secondary)
        Text(text).font(.caption).foregroundStyle(.secondary)
        Spacer(minLength: 0)
    }
    .padding(10)
    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
}
