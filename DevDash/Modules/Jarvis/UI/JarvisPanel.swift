//
//  JarvisPanel.swift
//  DevDash
//
//  Jarvis's floating panel at the top centre of the screen, in one of two looks: the HUD ring with no text box
//  (default), or a dark glass card with captions. Non-activating, so the app you are in stays in front.
//  Built on open, emptied on close. JarvisPreview shows it without a conversation.
//

import AppKit
import SwiftUI
import Combine

/// Which look the floating panel uses. Chosen in Jarvis › Settings.
enum JarvisPanelStyle: String, CaseIterable {
    case hud, card
    var title: String { self == .hud ? "HUD" : "Card" }
    var size: NSSize { self == .card ? NSSize(width: 560, height: 150) : NSSize(width: 260, height: 300) }
    static var current: JarvisPanelStyle {
        JarvisPanelStyle(rawValue: UserDefaults.standard.string(forKey: "jarvis.panel.style") ?? "") ?? .hud
    }
}

@MainActor
final class JarvisPanelController {
    static let shared = JarvisPanelController()
    private var panel: JarvisPanel?

    func show(style: JarvisPanelStyle = .current) {
        let p = panel ?? JarvisPanel()
        panel = p
        if !p.isVisible || p.style != style { p.present(style, on: NSScreen.main) }
    }

    func hide() { panel?.dismiss() }
}

final class JarvisPanel: NSPanel {
    private let host = NSHostingView(rootView: AnyView(EmptyView()))
    private(set) var style: JarvisPanelStyle = .current

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = true
        host.sizingOptions = []
        contentView = host
    }

    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { JarvisPanelRoot.close() }

    func present(_ style: JarvisPanelStyle, on screen: NSScreen?) {
        guard let area = screen?.visibleFrame else { return }
        self.style = style
        let size = style.size
        setFrame(NSRect(x: area.midX - size.width / 2, y: area.maxY - size.height - 12, width: size.width, height: size.height),
                 display: false)
        host.rootView = AnyView(JarvisPanelRoot(style: style))
        alphaValue = 0
        orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.18; animator().alphaValue = 1 }
    }

    func dismiss() {
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.18; animator().alphaValue = 0 }) { [weak self] in
            Task { @MainActor in
                guard let self, JarvisSession.shared.phase == .off, !JarvisPreview.shared.active else { return }
                self.orderOut(nil)
                self.host.rootView = AnyView(EmptyView())
            }
        }
    }
}

// MARK: - What the panel shows

/// Everything a panel look needs, from the live session or from the preview.
struct JarvisDisplay {
    var phase: JarvisSession.Phase
    var mic: Float
    var voice: Float
    var heard: String
    var said: String
    var ask: String?
}

/// Picks the source (live session or preview) and the look.
struct JarvisPanelRoot: View {
    let style: JarvisPanelStyle
    @ObservedObject private var session = JarvisSession.shared
    @ObservedObject private var preview = JarvisPreview.shared

    var body: some View {
        let d = preview.active
            ? JarvisDisplay(phase: preview.phase, mic: preview.level, voice: preview.level, heard: preview.heard,
                            said: preview.said, ask: preview.ask)
            : JarvisDisplay(phase: session.phase, mic: session.micLevel, voice: session.voiceLevel, heard: session.heard,
                            said: session.said, ask: session.ask)
        Group {
            switch style {
            case .card: JarvisHUD(d: d, answer: Self.answer)
            case .hud: JarvisRingPanel(d: d, answer: Self.answer)
            }
        }
        .environment(\.colorScheme, .dark)
    }

    static func close() {
        if JarvisPreview.shared.active { JarvisPreview.shared.stop() } else { JarvisSession.shared.stop() }
    }

    static func answer(_ yes: Bool) {
        if JarvisPreview.shared.active { JarvisPreview.shared.ask = nil } else { JarvisSession.shared.answerAsk(yes) }
    }
}

// MARK: - Preview

/// Shows the panel without a conversation: no mic, no Gemini. Cycles through the states with made-up captions.
@MainActor
final class JarvisPreview: ObservableObject {
    static let shared = JarvisPreview()
    @Published private(set) var active = false
    @Published private(set) var phase: JarvisSession.Phase = .off
    @Published private(set) var level: Float = 0
    @Published private(set) var heard = ""
    @Published private(set) var said = ""
    @Published var ask: String? {
        didSet {
            guard ask != oldValue else { return }
            JarvisDialogController.shared.confirm(ask) { [weak self] _ in self?.ask = nil }
        }
    }
    private var task: Task<Void, Never>?

    func start(_ style: JarvisPanelStyle) {
        guard !JarvisSession.shared.isActive else { return }
        stop(hide: false)
        active = true
        JarvisPanelController.shared.show(style: style)
        task = Task { [weak self] in
            let steps: [(JarvisSession.Phase, Double, String, String, String?)] = [
                (.connecting, 1.2, "", "", nil),
                (.speaking, 2.0, "", "Evening, \(JarvisMemory.firstName).", nil),
                (.listening, 3.0, "Restart the Redis service", "", nil),
                (.working, 1.5, "Restart the Redis service", "", nil),
                (.listening, 3.5, "Restart the Redis service", "", "Restart the service Redis?"),
                (.working, 1.5, "Yes", "", nil),
                (.speaking, 3.0, "Yes", "Done. Redis is restarting.", nil),
                (.listening, 2.0, "What are the server IPs?", "", nil),
                (.speaking, 5.0, "What are the server IPs?", "They're on screen.", nil),
                (.listening, 3.0, "", "", nil),
            ]
            while !Task.isCancelled {
                for (phase, secs, heard, said, ask) in steps {
                    guard let self, !Task.isCancelled else { return }
                    self.phase = phase; self.heard = heard; self.said = said; self.ask = ask
                    if said == "They're on screen." {
                        JarvisDialogController.shared.show(JarvisScreen(title: "EC2 IPs (preview)",
                            lines: ["Test server: 203.0.113.10", "API server: 203.0.113.24", "Staging web: 198.51.100.7"]))
                    }
                    let end = Date().addingTimeInterval(secs)
                    while Date() < end, !Task.isCancelled {
                        let t = Date().timeIntervalSinceReferenceDate
                        let talking = phase == .speaking || (phase == .listening && !heard.isEmpty)
                        self.level = talking ? Float(0.35 + 0.35 * abs(sin(t * 7)) * abs(sin(t * 2.3))) : 0.03
                        try? await Task.sleep(for: .milliseconds(50))
                    }
                }
            }
        }
    }

    func stop(hide: Bool = true) {
        task?.cancel(); task = nil
        guard active else { return }
        active = false
        phase = .off; level = 0; ask = nil
        JarvisDialogController.shared.closeAll()
        if hide { JarvisPanelController.shared.hide() }
    }
}

// MARK: - Card

struct JarvisHUD: View {
    let d: JarvisDisplay
    let answer: (Bool) -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            JarvisReactor(phase: d.phase, mic: d.mic, voice: d.voice)
                .frame(width: 96, height: 96)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text("JARVIS").font(.system(size: 11, weight: .semibold, design: .monospaced)).tracking(3)
                        .foregroundColor(JarvisStyle.tint(d.phase))
                    Text(statusText).font(.system(size: 11, design: .monospaced)).foregroundColor(.white.opacity(0.5))
                    Spacer()
                    JarvisCloseButton()
                }
                if !d.heard.isEmpty {
                    Text(d.heard).font(.system(size: 13)).foregroundColor(.white.opacity(0.55)).lineLimit(1)
                        .truncationMode(.head)
                }
                if let ask = d.ask {
                    Text(ask).font(.system(size: 14, weight: .medium)).foregroundColor(.orange).lineLimit(2)
                } else {
                    Text(mainText).font(.system(size: 15, weight: .medium)).foregroundColor(.white.opacity(0.92))
                        .lineLimit(3).truncationMode(.head)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 6)
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .frame(width: JarvisPanelStyle.card.size.width - 16, height: JarvisPanelStyle.card.size.height - 16)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(Color.black.opacity(0.78))
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(JarvisStyle.tint(d.phase).opacity(0.45), lineWidth: 1)
        )
        .shadow(color: JarvisStyle.tint(d.phase).opacity(0.25), radius: 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var statusText: String {
        switch d.phase {
        case .off: ""
        case .connecting: "CONNECTING"
        case .listening: "LISTENING"
        case .speaking: "SPEAKING"
        case .working: "WORKING"
        case .failed: "ERROR"
        }
    }

    private var mainText: String {
        switch d.phase {
        case .failed(let why): why
        case .connecting: "One moment."
        default: d.said.isEmpty ? (d.heard.isEmpty ? "Go ahead, I'm listening." : "") : d.said
        }
    }
}

enum JarvisStyle {
    static let blue = Color(red: 0.35, green: 0.75, blue: 1.0)

    static func tint(_ phase: JarvisSession.Phase) -> Color {
        switch phase {
        case .failed: .red
        default: blue
        }
    }
}

// MARK: - Reactor

/// Concentric HUD rings. Idle: slow turn. Listening: the inner ring follows the mic. Speaking: it pulses with the voice.
/// Working: a scanning arc sweeps faster.
struct JarvisReactor: View {
    let phase: JarvisSession.Phase
    let mic: Float
    let voice: Float

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: phase == .off)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            let tint = JarvisStyle.tint(phase)
            let level = CGFloat(phase == .speaking ? voice : (phase == .listening ? mic : 0))
            let speed = phase == .working || phase == .connecting ? 3.0 : 1.0
            ZStack {
                // Outer ticked ring
                Circle()
                    .stroke(tint.opacity(0.35), style: StrokeStyle(lineWidth: 1.5, dash: [2, 5]))
                    .rotationEffect(.degrees(t * 12 * speed))
                // Two arcs turning opposite ways
                Circle().trim(from: 0, to: 0.28)
                    .stroke(tint.opacity(0.9), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .padding(8)
                    .rotationEffect(.degrees(t * 70 * speed))
                Circle().trim(from: 0.5, to: 0.68)
                    .stroke(tint.opacity(0.6), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .padding(8)
                    .rotationEffect(.degrees(-t * 45 * speed))
                // Middle ring
                Circle().stroke(tint.opacity(0.3), lineWidth: 1).padding(18)
                // Core: grows with the sound level
                Circle()
                    .fill(RadialGradient(colors: [tint.opacity(0.95), tint.opacity(0.35), .clear],
                                         center: .center, startRadius: 1, endRadius: 30))
                    .padding(26 - level * 14)
                    .blur(radius: 1)
                Circle().stroke(tint.opacity(0.8), lineWidth: 1.5).padding(30 - level * 10)
            }
            .animation(.easeOut(duration: 0.08), value: level)
        }
    }
}

// MARK: - Shared controls

struct JarvisCloseButton: View {
    var body: some View {
        Button { JarvisPanelRoot.close() } label: {
            Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundColor(.white.opacity(0.6))
                .frame(width: 20, height: 20)
                .background(Circle().stroke(Color.white.opacity(0.2)))
        }
        .buttonStyle(.plain).pointerStyle(.link).tip("Close (Esc or ⌥J)")
    }
}

struct JarvisAskButtons: View {
    let answer: (Bool) -> Void
    var body: some View {
        Button("No") { answer(false) }.buttonStyle(.bordered).tint(.red).pointerStyle(.link)
        Button("Yes") { answer(true) }.buttonStyle(.borderedProminent).tint(.green).pointerStyle(.link)
    }
}
