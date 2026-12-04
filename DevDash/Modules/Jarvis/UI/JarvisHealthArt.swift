//
//  JarvisHealthArt.swift
//  DevDash
//
//  Health reminders as a small floating hexagon where the HUD sits: a semi-transparent hexagon with a glowing
//  edge, a short looping animation, and two or three words. Click it to dismiss; hover for Done and Snooze.
//  Each has a small countdown: the edge runs down and the hexagon closes at zero.
//  - Eyes (20 s): two eyes look far away and blink.
//  - Water (15 s): a drop falls into a glass that fills with a small wave.
//  - Break (30 s): a figure stands and stretches, with soft arrows rising behind it.
//  Each loop is about 3 seconds. Nothing runs while it is closed.
//

import AppKit
import SwiftUI
import Combine

enum JarvisHealthArt: Equatable {
    case eyes, water, walk

    var name: String {
        switch self {
        case .eyes: "Eyes"
        case .water: "Water"
        case .walk: "Break"
        }
    }

    /// How many drawings there are to pick from.
    var versions: Int { 1 }

    /// Which drawing is used. Picked on the Jarvis Look and Preview page.
    var version: Int {
        get { max(1, min(versions, UserDefaults.standard.integer(forKey: "jarvis.health.\(name).version"))) }
        nonmutating set { UserDefaults.standard.set(newValue, forKey: "jarvis.health.\(name).version") }
    }

    /// The name of each drawing, for the picker.
    func style(_ version: Int) -> String {
        switch (self, version) {
        case (.eyes, _): "Horizon"
        case (.water, _): "Drop"
        case (.walk, _): "Take a walk"
        }
    }

    /// What Jarvis says when it shows.
    func spoken(breakMinutes: Int) -> String {
        switch self {
        case .eyes: "Look away and rest your eyes."
        case .water: "Drink up and hydrate."
        case .walk: "Stand up, stretch, and take a walk."
        }
    }

    /// The words under the drawing.
    func words(_ version: Int) -> String {
        switch self {
        case .eyes: "Rest your eyes"
        case .water: "Hydrate"
        case .walk: "Take a walk"
        }
    }

    /// How long the hexagon stays before it closes by itself.
    var seconds: Double {
        switch self {
        case .eyes: 20
        case .water: 15
        case .walk: 30
        }
    }

    var tint: Color {
        switch self {
        case .eyes: Color(red: 0.35, green: 0.85, blue: 1.0)
        case .water: Color(red: 0.3, green: 0.7, blue: 1.0)
        case .walk: Color(red: 0.4, green: 0.95, blue: 0.7)
        }
    }
}

// MARK: - Controller

@MainActor
final class JarvisHealthBubble: ObservableObject {
    static let shared = JarvisHealthBubble()
    @Published private(set) var art: JarvisHealthArt?
    @Published private(set) var version = 1
    @Published private(set) var shownAt = Date()
    private var onDone: () -> Void = {}
    private var onSnooze: () -> Void = {}
    private var panel: JarvisHealthPanel?

    /// Shows the reminder in its chosen drawing, or in `version` (for the preview).
    func show(_ art: JarvisHealthArt, version: Int? = nil, done: @escaping () -> Void, snooze: @escaping () -> Void) {
        onDone = done
        onSnooze = snooze
        self.version = min(art.versions, version ?? art.version)
        self.art = art
        shownAt = Date()
        let p = panel ?? JarvisHealthPanel()
        panel = p
        p.present()
    }

    func done() { let f = onDone; hide(); f() }
    func snooze() { let f = onSnooze; hide(); f() }

    func hide() {
        JarvisVoice.shared.stop()
        guard art != nil else { return }
        art = nil
        panel?.dismiss()
    }
}

final class JarvisHealthPanel: NSPanel {
    static let size = NSSize(width: 260, height: 290)

    init() {
        super.init(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = true
        // Never part of a screen share or recording.
        sharingType = .none
        let host = NSHostingView(rootView: JarvisHealthBubbleView())
        host.sizingOptions = []
        contentView = host
    }

    /// Where the HUD sits: the middle of the screen.
    func present() {
        let hud = JarvisPanelController.shared.hudFrame
        let s = Self.size
        setFrame(NSRect(x: hud.midX - s.width / 2, y: hud.midY - s.height / 2, width: s.width, height: s.height), display: false)
        alphaValue = 0
        orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.25; animator().alphaValue = 1 }
    }

    func dismiss() {
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; animator().alphaValue = 0 }) { [weak self] in
            Task { @MainActor in
                if JarvisHealthBubble.shared.art == nil { self?.orderOut(nil) }
            }
        }
    }
}

// MARK: - Bubble

private struct JarvisHealthBubbleView: View {
    @ObservedObject private var b = JarvisHealthBubble.shared
    @AppStorage("jarvis.hud.shape") private var hudShape = "hex"
    @State private var hover = false
    @State private var appeared = false

    var body: some View {
        if let art = b.art {
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { ctx in
                let t = ctx.date.timeIntervalSince(b.shownAt)
                let left = max(0, art.seconds - t)
                let hex = hudShape == "hex"
                let shape = hex ? AnyShape(HexagonShape()) : AnyShape(Circle())
                ZStack {
                    // Blur what is behind the window, then the HUD's glass and its rings, faint, so the drawing
                    // stands out and it looks like Jarvis.
                    BehindBlur().clipShape(shape)
                    JarvisGlass(shape: shape)
                    // Moving like Jarvis talking: spinning rings and a gentle pulse.
                    let pulse = CGFloat(0.35 + 0.25 * sin(t * 3.1) + 0.1 * sin(t * 7.3))
                    Group {
                        if hex {
                            JarvisHexHUD(phase: .speaking, level: pulse, asking: false)
                        } else {
                            JarvisHUDRing(phase: .speaking, level: pulse, asking: false)
                        }
                    }
                    .frame(width: 220, height: 220)
                    .opacity(0.32)
                    .allowsHitTesting(false)
                    shape.fill(RadialGradient(colors: [Color.black.opacity(0.35), .clear], center: .center,
                                              startRadius: 0, endRadius: 90))
                    shape.stroke(art.tint.opacity(0.25), lineWidth: 1.5)
                    // The edge counts down, from the top, clockwise.
                    shape
                        .trim(from: 0, to: left / art.seconds)
                        .stroke(art.tint, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                        .rotationEffect(.degrees(hex ? 0 : -90))
                        .shadow(color: art.tint.opacity(0.8), radius: 6)
                    VStack(spacing: 10) {
                        Group {
                            switch (art, b.version) {
                            case (.eyes, _): HorizonLoop(t: t, tint: art.tint)
                            case (.water, _): DropLoop(t: t, tint: art.tint)
                            case (.walk, _): WalkLoop(t: t, tint: art.tint)
                            }
                        }
                        .frame(width: 140, height: 104)
                        Text(art.words(b.version))
                            .font(.system(size: 17, weight: .semibold, design: .rounded))
                            .foregroundColor(.white)
                        Text("\(Int(left.rounded(.up)))")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundColor(art.tint.opacity(0.8))
                    }
                    .offset(y: 4)
                    if hover {
                        // A soft dim, and two clear buttons in the middle.
                        shape.fill(Color.black.opacity(0.4)).transition(.opacity)
                        VStack(spacing: 10) {
                            pill("checkmark", "Done", tip: "Done") { b.done() }
                            pill("moon.zzz", "Snooze", tip: "Snooze 10 minutes") { b.snooze() }
                        }
                        .transition(.opacity)
                    }
                }
                .frame(width: hex ? 230 : 250, height: hex ? 266 : 250)
                .onChange(of: left == 0) { _, over in if over { b.done() } }
            }
            .scaleEffect(appeared ? 1 : 0.85)
            .opacity(appeared ? 1 : 0)
            .contentShape(hudShape == "hex" ? AnyShape(HexagonShape()) : AnyShape(Circle()))
            .onTapGesture { b.done() }
            .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hover = h } }
            .onAppear { withAnimation(.spring(response: 0.45, dampingFraction: 0.7)) { appeared = true } }
            .onDisappear { appeared = false }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .environment(\.colorScheme, .dark)
        }
    }

    private func pill(_ icon: String, _ label: String, tip: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 13, weight: .bold))
                Text(label).font(.system(size: 13, weight: .semibold, design: .rounded))
            }
            .foregroundColor(.white)
            .frame(width: 120, height: 36)
            .background(Capsule().fill(Color.black.opacity(0.55)))
            .overlay(Capsule().stroke(Color.white.opacity(0.3)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .tip(tip)
    }
}

/// 0…1 eased in and out.
private func ease(_ x: Double) -> Double { let c = min(1, max(0, x)); return c * c * (3 - 2 * c) }

// MARK: - Take a walk (break)

/// Walks in place while the ground slides by, with a soft trail of steps. Continuous.
private struct WalkLoop: View {
    let t: Double
    let tint: Color

    var body: some View {
        let bob = CGFloat(abs(sin(t * 7))) * -3
        ZStack(alignment: .bottom) {
            Canvas { g, size in
                let y = size.height - 2
                let shift = CGFloat((t * 40).truncatingRemainder(dividingBy: 24))
                var x = -shift
                while x < size.width {
                    let mid = abs((x + 6) - size.width / 2) / (size.width / 2)
                    g.stroke(Path { $0.move(to: CGPoint(x: x, y: y)); $0.addLine(to: CGPoint(x: x + 12, y: y)) },
                             with: .color(tint.opacity(Double(0.6 * (1 - mid)))), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    x += 24
                }
                // Little motion lines behind.
                for i in 0..<3 {
                    let ly = size.height * (0.35 + CGFloat(i) * 0.16)
                    let len = CGFloat(10 + 6 * sin(t * 4 + Double(i)))
                    g.stroke(Path { $0.move(to: CGPoint(x: size.width / 2 - 34 - len, y: ly)); $0.addLine(to: CGPoint(x: size.width / 2 - 34, y: ly)) },
                             with: .color(tint.opacity(0.45)), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                }
            }
            Image(systemName: "figure.walk")
                .font(.system(size: 58, weight: .regular))
                .foregroundStyle(.white, tint)
                .shadow(color: tint.opacity(0.8), radius: 8)
                .offset(y: -6 + bob)
        }
    }
}

// MARK: - Horizon (eyes, 1)

/// A calm far view: mountains on the horizon and a sun that glows and sends out soft rays. Continuous.
private struct HorizonLoop: View {
    let t: Double
    let tint: Color

    var body: some View {
        let glow = 0.5 + 0.5 * sin(t * 1.4)
        Canvas { g, size in
            let w = size.width, h = size.height
            let sun = CGPoint(x: w * 0.64, y: h * 0.42)
            // Rays turning slowly.
            for i in 0..<8 {
                let a = Double(i) / 8 * 2 * .pi + t * 0.3
                let r1: CGFloat = 16, r2 = 22 + 4 * CGFloat(glow)
                g.stroke(Path { $0.move(to: CGPoint(x: sun.x + cos(a) * r1, y: sun.y + sin(a) * r1))
                                $0.addLine(to: CGPoint(x: sun.x + cos(a) * r2, y: sun.y + sin(a) * r2)) },
                         with: .color(Color.orange.opacity(0.35 + 0.4 * glow)), style: StrokeStyle(lineWidth: 2, lineCap: .round))
            }
            g.fill(Path(ellipseIn: CGRect(x: sun.x - 10, y: sun.y - 10, width: 20, height: 20)), with: .color(.orange.opacity(0.9)))
            // Mountains: a far faint range and a nearer one.
            var far = Path()
            far.move(to: CGPoint(x: w * 0.05, y: h * 0.82))
            far.addLine(to: CGPoint(x: w * 0.3, y: h * 0.5))
            far.addLine(to: CGPoint(x: w * 0.48, y: h * 0.68))
            far.addLine(to: CGPoint(x: w * 0.7, y: h * 0.46))
            far.addLine(to: CGPoint(x: w * 0.95, y: h * 0.82))
            g.stroke(far, with: .color(tint.opacity(0.45)), style: StrokeStyle(lineWidth: 1.6, lineJoin: .round))
            var near = Path()
            near.move(to: CGPoint(x: w * 0.02, y: h * 0.9))
            near.addLine(to: CGPoint(x: w * 0.22, y: h * 0.66))
            near.addLine(to: CGPoint(x: w * 0.4, y: h * 0.9))
            g.stroke(near, with: .color(tint), style: StrokeStyle(lineWidth: 2.2, lineJoin: .round))
            // The horizon.
            g.stroke(Path { $0.move(to: CGPoint(x: 0, y: h * 0.9)); $0.addLine(to: CGPoint(x: w, y: h * 0.9)) },
                     with: .linearGradient(Gradient(colors: [tint.opacity(0), tint.opacity(0.6), tint.opacity(0)]),
                                           startPoint: CGPoint(x: 0, y: h * 0.9), endPoint: CGPoint(x: w, y: h * 0.9)), lineWidth: 1.4)
            // A bird gliding far away.
            let bx = w * CGFloat((t / 6).truncatingRemainder(dividingBy: 1)), by = h * 0.22 + CGFloat(sin(t * 2)) * 2
            g.stroke(Path { $0.move(to: CGPoint(x: bx - 5, y: by - 2)); $0.addQuadCurve(to: CGPoint(x: bx, y: by), control: CGPoint(x: bx - 2, y: by - 3))
                            $0.addQuadCurve(to: CGPoint(x: bx + 5, y: by - 2), control: CGPoint(x: bx + 2, y: by - 3)) },
                     with: .color(.white.opacity(0.7)), lineWidth: 1.2)
        }
    }
}

// MARK: - Drop (water, 1)

/// A water drop bobs gently while ripples spread below it. Continuous.
private struct DropLoop: View {
    let t: Double
    let tint: Color

    var body: some View {
        let bob = CGFloat(sin(t * 2.4)) * 5
        ZStack(alignment: .bottom) {
            Canvas { g, size in
                let c = CGPoint(x: size.width / 2, y: size.height - 8)
                for i in 0..<3 {
                    let f = CGFloat((t / 2.2 + Double(i) / 3).truncatingRemainder(dividingBy: 1))
                    let w = 24 + f * 90
                    g.stroke(Path(ellipseIn: CGRect(x: c.x - w / 2, y: c.y - w * 0.09, width: w, height: w * 0.18)),
                             with: .color(tint.opacity(Double(0.6 * (1 - f)))), lineWidth: 1.5)
                }
            }
            Image(systemName: "drop.fill")
                .font(.system(size: 50, weight: .regular))
                .foregroundStyle(tint)
                .shadow(color: tint.opacity(0.8), radius: 8)
                .offset(y: -22 + bob)
        }
    }
}

// MARK: - Blur

/// Blurs the desktop and windows behind the panel.
private struct BehindBlur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}
