//
//  ServiceControlsView.swift
//  DevDash
//
//  The Controls tab of the menu bar panel: one card per pinned service with its status and Start/Stop/Restart.
//  Running cards are tinted green, starting/stopping orange, stopped grey.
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
            .padding(.horizontal, 14)
            .padding(.top, 6)
            .padding(.bottom, 14)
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

/// The state a control card shows. Running cards are tinted green, busy ones orange, stopped ones stay grey.
private enum ControlState {
    case running, busy, stopped

    var tint: Color? {
        switch self {
        case .running: .green
        case .busy: .orange
        case .stopped: nil
        }
    }
}

/// One pinned stack or service: name and status left, small labelled buttons right.
private struct ControlCard<Buttons: View>: View {
    let icon: String
    let name: String
    let status: String
    let detail: String?
    let state: ControlState
    @ViewBuilder let buttons: () -> Buttons

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Image(systemName: icon).font(.callout).foregroundStyle(state.tint ?? .secondary).frame(width: 18)
                    Text(name).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                }
                HStack(spacing: 5) {
                    Circle().fill(state.tint ?? Color.secondary.opacity(0.5)).frame(width: 7, height: 7)
                    Text(status).foregroundStyle(state.tint ?? .secondary).lineLimit(1)
                    if let detail {
                        Text(verbatim: "·").foregroundStyle(.tertiary)
                        Text(detail).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .font(.subheadline)
                .padding(.leading, 24)
            }
            .layoutPriority(1)
            Spacer(minLength: 4)
            HStack(spacing: 8) { buttons() }
                .controlSize(.small)
                .fixedSize()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 10).fill(state.tint.map { $0.opacity(0.18) } ?? Color.secondary.opacity(0.1))
        }
        .overlay {
            if let tint = state.tint { RoundedRectangle(cornerRadius: 10).strokeBorder(tint.opacity(0.7), lineWidth: 1) }
        }
        .animation(.easeOut(duration: 0.15), value: status)
    }
}

/// Square icon button with an instant tooltip. Stop is red, Start green, the rest neutral.
private func controlButton(_ title: String, icon: String, destructive: Bool = false, action: @escaping () -> Void) -> some View {
    Button(action: action) { Image(systemName: icon) }
        .buttonStyle(ControlIconButtonStyle(color: destructive ? .red : icon == "play.fill" ? .green : .primary))
        .pointerStyle(.link)
        .tip(title)
        .accessibilityLabel(title)
}

private struct ControlIconButtonStyle: ButtonStyle {
    let color: Color
    func makeBody(configuration: Configuration) -> some View {
        ControlIconLabel(label: configuration.label, pressed: configuration.isPressed, color: color)
    }
}

/// A view (not the style) holds the hover state, so it updates.
private struct ControlIconLabel<L: View>: View {
    let label: L
    let pressed: Bool
    let color: Color
    @State private var hovering = false

    private var neutral: Bool { color == .primary }

    var body: some View {
        label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(neutral ? Color.primary.opacity(0.85) : color)
            .frame(width: 32, height: 32)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(neutral ? Color.primary.opacity(hovering ? 0.16 : 0.09) : color.opacity(hovering ? 0.28 : 0.16))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(neutral ? Color.primary.opacity(0.15) : color.opacity(0.45), lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8))
            .scaleEffect(pressed ? 0.94 : 1)
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.1), value: hovering)
    }
}

private struct StackControlCard: View {
    let stack: StackInfo
    private var manager: StackManager { StackManager.shared }

    private var state: ControlState {
        if stack.status.isWorking { return .busy }
        return stack.status == .down ? .stopped : .running
    }

    var body: some View {
        ControlCard(icon: "square.stack.3d.up.fill", name: stack.name, status: stack.status.label,
                    detail: stack.status.isWorking ? nil : "\(String(stack.running)) of \(String(stack.total)) running",
                    state: state) {
            // Same actions as the Service Manager stack row (StackActionButtons).
            if stack.status.isWorking {
                ProgressView().controlSize(.small)
            } else if stack.status == .down {
                controlButton("Start", icon: "play.fill") { Task { await manager.up(stack.id) } }
            } else {
                if stack.status == .partial {
                    controlButton("Start", icon: "play.fill") { Task { await manager.up(stack.id) } }
                        .tip("Start the members that are stopped")
                }
                controlButton("Restart", icon: "arrow.clockwise") { Task { await manager.restart(stack.id) } }
                controlButton("Stop", icon: "stop.fill", destructive: true) { Task { await manager.down(stack.id) } }
            }
        }
    }
}

private struct ServiceControlCard: View {
    let service: ServiceInfo
    let manager: ServiceManager

    private var busy: Bool { service.processingAction != nil }

    private var state: ControlState { busy ? .busy : service.isRunning ? .running : .stopped }

    /// Same words as the Service Manager detail view.
    private var statusText: String {
        switch service.processingAction {
        case .starting: return "Starting"
        case .stopping: return "Stopping"
        case .restarting, .killingAndRestarting: return "Restarting"
        case nil:
            if service.isRunning { return service.isExternallyManaged ? "Running outside DevDash" : "Running" }
            if service.hasPortConflict { return "Port in use" }
            return "Stopped"
        }
    }

    var body: some View {
        ControlCard(icon: "terminal.fill", name: service.name, status: statusText,
                    detail: service.port.map { "Port \(String($0))" }, state: state) {
            // Same actions as the Service Manager list row.
            if busy {
                ProgressView().controlSize(.small)
            } else if service.isRunning {
                controlButton("Restart", icon: "arrow.clockwise") { run { $0.restart() } }
                controlButton("Stop", icon: "stop.fill", destructive: true) { run { $0.stop() } }
            } else {
                controlButton("Start", icon: "play.fill") { run { $0.start() } }
            }
        }
        .disabled(busy)
        .tip(service.command)
    }

    private func run(_ action: (ServiceRuntime) -> Void) {
        if let runtime = manager.getRuntime(id: service.id) { action(runtime) }
    }
}

private func note(_ icon: String, _ text: String) -> some View {
    HStack(spacing: 8) {
        Image(systemName: icon).foregroundStyle(.secondary)
        Text(text).font(.subheadline).foregroundStyle(.secondary)
        Spacer(minLength: 0)
    }
    .padding(12)
    .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
}
