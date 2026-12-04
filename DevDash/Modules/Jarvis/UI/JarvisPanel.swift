//
//  JarvisPanel.swift
//  DevDash
//
//  Jarvis's floating HUD in the middle of the screen: the ring on a frosted disc, no text box.
//  Non-activating, so the app you are in stays in front.
//  Built on open, emptied on close. JarvisPreview shows it without a conversation.
//

import AppKit
import SwiftUI
import Combine

@MainActor
final class JarvisPanelController {
    static let shared = JarvisPanelController()
    private var panel: JarvisPanel?

    /// Where the HUD lives: "center" (the big HUD), "menu" (small, in the menu bar) or "dock" (small, on the Dock icon).
    static var place: String { UserDefaults.standard.string(forKey: "jarvis.hud.place") ?? "center" }

    func show() {
        if Self.place == "center" {
            JarvisMiniHUD.shared.hide()
            let p = panel ?? JarvisPanel()
            panel = p
            if !p.isVisible { p.present(on: NSScreen.main) }
        } else {
            if panel?.isVisible == true { panel?.dismiss() }
            JarvisMiniHUD.shared.show(Self.place)
        }
        JarvisStage.shared.layout()
    }

    func hide() { panel?.dismiss(); JarvisMiniHUD.shared.hide(); JarvisStage.shared.hudHidden() }

    /// The place setting changed: move an open HUD there.
    func placeChanged() {
        guard JarvisSession.shared.isActive || JarvisPreview.shared.active else { return }
        show()
    }

    /// The HUD's frame: where it is now (it may have been dragged), or where it would sit.
    var hudFrame: NSRect {
        if let p = panel, p.isVisible { return p.frame }
        return frame(center: true)
    }

    /// Ring centre and radius on screen, for the connector lines. Nil unless the HUD look is showing.
    var ring: (center: CGPoint, radius: CGFloat)? {
        guard let p = panel, p.isVisible else { return nil }
        let f = p.frame
        // A hexagon's edge sits inside its corners: start lines a little further in.
        let hex = (UserDefaults.standard.string(forKey: "jarvis.hud.shape") ?? "hex") == "hex"
        return (CGPoint(x: f.midX, y: f.maxY - 115), hex ? 94 : 104)
    }

    /// Where the panel sits: top centre normally, middle of the screen while side windows are open (HUD look only).
    func frame(center: Bool) -> NSRect {
        let size = JarvisPanel.size
        guard let area = NSScreen.main?.visibleFrame else { return .zero }
        // The HUD always sits in the middle of the screen.
        return NSRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2 + 40, width: size.width, height: size.height)
    }

}

final class JarvisPanel: NSPanel {
    static let size = NSSize(width: 260, height: 300)
    private let host = JarvisDragHost(rootView: AnyView(EmptyView()))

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

    /// Dragged by the user: redraw the lines to the windows from the new spot.
    override func sendEvent(_ event: NSEvent) {
        let before = frame.origin
        super.sendEvent(event)
        if frame.origin != before, [.leftMouseDown, .leftMouseDragged, .leftMouseUp].contains(event.type) {
            JarvisStage.shared.layout()
        }
    }

    func present(on screen: NSScreen?) {
        guard screen != nil else { return }
        setFrame(JarvisPanelController.shared.frame(center: true), display: false)
        host.rootView = AnyView(JarvisPanelRoot())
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
    var hearing = false
    var music = false
}

/// Picks the source: live session or preview.
struct JarvisPanelRoot: View {
    @ObservedObject private var session = JarvisSession.shared
    @ObservedObject private var preview = JarvisPreview.shared
    @ObservedObject private var music = JarvisMusic.shared

    var body: some View {
        JarvisRingPanel(d: Self.display(session, preview, music), answer: Self.answer)
            .environment(\.colorScheme, .dark)
    }

    /// What the HUD shows now: the live session, or the preview.
    static func display(_ session: JarvisSession, _ preview: JarvisPreview, _ music: JarvisMusic) -> JarvisDisplay {
        preview.active
            ? JarvisDisplay(phase: preview.phase, mic: preview.level, voice: preview.level, heard: preview.heard,
                            said: preview.said, ask: preview.ask,
                            hearing: preview.phase == .listening && preview.level > 0.15, music: music.track?.playing == true)
            : JarvisDisplay(phase: session.phase, mic: session.micLevel, voice: session.voiceLevel, heard: session.heard,
                            said: session.said, ask: session.ask,
                            hearing: session.hearing, music: music.track?.playing == true)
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

    enum Part: String, CaseIterable, Identifiable {
        case cycle, question, reminder, eyes, water, walk, list, stack, liveChart, bars, nowPlaying, drawing, web, research
        var id: String { rawValue }
        var title: String {
            switch self {
            case .cycle: "Full Cycle"; case .question: "Question"; case .list: "List"
            case .liveChart: "Live Chart"; case .bars: "Bars"; case .nowPlaying: "Now Playing"; case .drawing: "Drawing"; case .web: "Web"; case .reminder: "Reminder"; case .research: "Research"; case .stack: "Stack"
            case .eyes: "Eye Rest"; case .water: "Water"; case .walk: "Break"
            }
        }
        /// What it shows, in a few words.
        var note: String {
            switch self {
            case .cycle: "The HUD through a whole conversation"
            case .question: "A yes or no question, under the HUD"
            case .reminder: "A todo reminder window"
            case .eyes, .water, .walk: "Health reminder hexagon"
            case .list: "A window with a list"
            case .stack: "Similar windows stacked in a column"
            case .liveChart: "Live CPU and network charts"
            case .bars: "A bar chart window"
            case .nowPlaying: "The music window"
            case .drawing: "A diagram window"
            case .web: "A web page window"
            case .research: "A research answer with sources"
            }
        }
        /// Only these bring up the HUD.
        var needsHUD: Bool { self == .cycle || self == .question }
    }
    @Published private(set) var part: Part?

    /// Shows one piece on its own (the HUD stays still, listening), or the full cycle.
    /// Earlier previews stay open, so several can be compared. Only the HUD pieces show the HUD.
    func show(_ part: Part, version: Int? = nil) {
        guard part != .cycle else { start(); return }
        guard !JarvisSession.shared.isActive else { return }
        task?.cancel(); task = nil
        self.part = part
        if part.needsHUD {
            active = true
            JarvisPanelController.shared.show()
            phase = .listening; level = 0.03; heard = ""; said = ""
        }
        switch part {
        case .question: ask = "Restart the service Redis?"
        case .list:
            JarvisStage.shared.open("EC2 IPs (preview)", .list(["Test server: 203.0.113.10", "API server: 203.0.113.24", "Staging web: 198.51.100.7"]))
        case .liveChart:
            JarvisStage.shared.open("CPU (preview)", .live(.cpu))
            JarvisStage.shared.open("Network (preview)", .live(.network))
        case .bars:
            JarvisStage.shared.open("Disk per server (preview)",
                .bars([JarvisBar(label: "web-01", value: 72), JarvisBar(label: "api-01", value: 41),
                       JarvisBar(label: "db-01", value: 88), JarvisBar(label: "staging", value: 23)], unit: "%"))
        case .nowPlaying:
            JarvisStage.shared.open("Now Playing", .nowPlaying)
        case .drawing:
            JarvisStage.shared.open("Release flow (preview)", .drawing(Self.sampleSVG))
        case .eyes, .water, .walk:
            let art: JarvisHealthArt = part == .eyes ? .eyes : part == .water ? .water : .walk
            JarvisHealthBubble.shared.show(art, version: version, done: {}, snooze: {})
            JarvisVoice.shared.speak(art.spoken(breakMinutes: JarvisReminders.shared.breakEvery))
        case .reminder:
            JarvisDialogController.shared.notice(title: "Reminder", text: "Call Sam about the release (preview).", snoozable: true) { _ in
                JarvisDialogController.shared.notice(title: nil, text: "", snoozable: false) { _ in }
            }
        case .stack:
            JarvisStage.shared.open("USD → LKR (preview)", .list(["1 USD = 332.75 LKR", "Rate of Fri, 04 Dec 2026"]), group: "rates")
            JarvisStage.shared.open("EUR → LKR (preview)", .list(["1 EUR = 360.28 LKR", "Rate of Fri, 04 Dec 2026"]), group: "rates")
            JarvisStage.shared.open("GBP → LKR (preview)", .list(["1 GBP = 421.10 LKR", "Rate of Fri, 04 Dec 2026"]), group: "rates")
        case .research:
            JarvisStage.shared.open("Research (preview)", .research(JarvisResearchResult(
                question: "Latest PostgreSQL version and what changed",
                answer: "PostgreSQL 18 is the latest major release (sample text for the preview).",
                points: ["Faster I/O with asynchronous reads", "Virtual generated columns", "uuidv7() built in",
                         "Better upgrade tooling"],
                sources: [JarvisSource(title: "postgresql.org: release notes", url: "https://www.postgresql.org/docs/release/"),
                          JarvisSource(title: "Wikipedia: PostgreSQL", url: "https://en.wikipedia.org/wiki/PostgreSQL")],
                via: "Preview")))
        case .web:
            JarvisStage.shared.open("Apple status (preview)", .web(URL(string: "https://www.apple.com/support/systemstatus/")!))
        case .cycle: break
        }
    }

    static let sampleSVG = """
    <svg viewBox="0 0 460 330" xmlns="http://www.w3.org/2000/svg">
      <g stroke="#5AD8FF" stroke-width="1.5" fill="rgba(90,216,255,0.12)">
        <rect x="20" y="40" width="110" height="44" rx="6"/><rect x="175" y="40" width="110" height="44" rx="6"/>
        <rect x="330" y="40" width="110" height="44" rx="6"/><rect x="175" y="200" width="110" height="44" rx="6"/>
      </g>
      <g stroke="#5AD8FF" stroke-width="1.5" fill="none">
        <path d="M130 62 H175"/><path d="M285 62 H330"/><path d="M385 84 V222 H285"/><path d="M175 222 H75 V84"/>
      </g>
      <g font-size="13" text-anchor="middle"><text x="75" y="67">Commit</text><text x="230" y="67">Build</text>
        <text x="385" y="67">Test</text><text x="230" y="227">Deploy</text></g>
      <text x="230" y="300" font-size="11" text-anchor="middle" opacity="0.6">sample drawing</text>
    </svg>
    """

    func start() {
        guard !JarvisSession.shared.isActive else { return }
        stop(hide: false)
        active = true
        part = .cycle
        JarvisPanelController.shared.show()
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
                        JarvisStage.shared.open("EC2 IPs (preview)",
                            .list(["Test server: 203.0.113.10", "API server: 203.0.113.24", "Staging web: 198.51.100.7"]))
                        JarvisStage.shared.open("Services (preview)",
                            .list(["Redis: running", "Iviva Web: running", "Iviva API: stopped", "Postgres: running"]))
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

    /// Closes every preview window.
    func closeAll() {
        stop()
        part = nil
        JarvisStage.shared.closeAll()
        JarvisDialogController.shared.closeAll()
        if JarvisReminders.shared.showing == nil {
            JarvisDialogController.shared.notice(title: nil, text: "", snoozable: false) { _ in }
            JarvisHealthBubble.shared.hide()
        }
    }

    func stop(hide: Bool = true) {
        task?.cancel(); task = nil
        guard active else { return }
        active = false
        part = nil
        phase = .off; level = 0; ask = nil
        JarvisDialogController.shared.closeAll()
        if JarvisReminders.shared.showing == nil { JarvisDialogController.shared.notice(title: nil, text: "", snoozable: false) { _ in } }
        JarvisStage.shared.closeAll()
        if hide { JarvisPanelController.shared.hide() }
    }
}

// MARK: - Page emblem (the small ring on the Jarvis page)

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
