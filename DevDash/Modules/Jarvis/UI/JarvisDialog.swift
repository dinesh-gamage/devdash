//
//  JarvisDialog.swift
//  DevDash
//
//  A centred, semi-transparent "cyber" window for two things:
//  - Confirm: a change waiting for a yes (Yes / No; Return = Yes, Esc = No).
//  - Screen: something worth seeing (IPs, a status list, a command), with Copy and Close. Closes by itself after a
//    while unless the pointer is over it.
//  Same look as the HUD ring: dark glass, thin glowing cyan lines, ticks, monospaced header.
//

import AppKit
import SwiftUI
import Combine

struct JarvisScreen: Equatable {
    var title: String
    var lines: [String]
}

@MainActor
final class JarvisDialogModel: ObservableObject {
    static let shared = JarvisDialogModel()
    @Published var ask: String?
    @Published var screen: JarvisScreen?
    /// A reminder or health nudge: Done / Snooze.
    @Published var notice: (title: String, text: String, snoozable: Bool)?
    /// Health reminders show a small animation above the text.
    @Published var art: JarvisHealthArt?
    var noticeAction: (JarvisNoticeAction) -> Void = { _ in }
    /// Where Yes / No go (the session, or the preview).
    var answer: (Bool) -> Void = { _ in }
}

enum JarvisNoticeAction { case done, snooze }

@MainActor
final class JarvisDialogController {
    static let shared = JarvisDialogController()
    private var panel: JarvisDialogPanel?
    private var autoClose: Task<Void, Never>?
    var hovering = false

    func confirm(_ question: String?, answer: @escaping (Bool) -> Void) {
        let m = JarvisDialogModel.shared
        m.answer = answer
        m.ask = question
        if question != nil { m.screen = nil }
        refresh()
    }

    func show(_ screen: JarvisScreen?) {
        let m = JarvisDialogModel.shared
        guard m.ask == nil else { return }      // a question stays in front
        m.screen = screen
        refresh()
        autoClose?.cancel()
        guard screen != nil else { return }
        autoClose = Task { [weak self] in
            var left = 25.0
            while left > 0 {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
                if self?.hovering != true { left -= 1 }
            }
            if JarvisDialogModel.shared.ask == nil { self?.show(nil) }
        }
    }

    /// Shows a reminder (title nil clears it).
    func notice(title: String?, text: String, snoozable: Bool, art: JarvisHealthArt? = nil,
                action: @escaping (JarvisNoticeAction) -> Void) {
        let m = JarvisDialogModel.shared
        m.noticeAction = action
        m.art = title == nil ? nil : art
        m.notice = title.map { ($0, text, snoozable) }
        refresh()
    }

    func closeAll() {
        autoClose?.cancel()
        JarvisDialogModel.shared.ask = nil
        JarvisDialogModel.shared.screen = nil
        refresh()
    }

    private func refresh() {
        let m = JarvisDialogModel.shared
        if m.ask == nil && m.screen == nil && m.notice == nil { panel?.dismiss(); return }
        let p = panel ?? JarvisDialogPanel()
        panel = p
        p.present(asking: m.ask != nil || m.notice != nil, lines: m.screen?.lines.count ?? 0, art: m.ask == nil && m.art != nil)
    }
}

final class JarvisDialogPanel: NSPanel {
    private let host = NSHostingView(rootView: AnyView(JarvisDialogView()))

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

    override func keyDown(with e: NSEvent) {
        let m = JarvisDialogModel.shared
        switch e.keyCode {
        case 36, 76:                                                           // Return, Enter
            if m.ask != nil { m.answer(true) } else if m.notice != nil { m.noticeAction(.done) }
        case 53:                                                               // Esc
            if m.ask != nil { m.answer(false) }
            else if let n = m.notice { m.noticeAction(n.snoozable ? .snooze : .done) }
            else { JarvisDialogController.shared.closeAll() }
        default: super.keyDown(with: e)
        }
    }

    func present(asking: Bool, lines: Int, art: Bool = false) {
        guard let area = NSScreen.main?.visibleFrame else { return }
        let w: CGFloat = 480
        let h: CGFloat = art ? 360 : (asking ? 210 : min(440, 150 + CGFloat(lines) * 22))
        // With side windows open the HUD is in the middle: put the question just below it.
        let hud = JarvisPanelController.shared.frame(center: true)
        // The HUD sits in the middle: put the question just below it.
        let y = max(area.minY + 20, hud.minY - h - 12)
        let frame = NSRect(x: area.midX - w / 2, y: y, width: w, height: h)
        if isVisible { setFrame(frame, display: true, animate: true); makeKey(); return }
        setFrame(frame, display: false)
        alphaValue = 0
        orderFrontRegardless()
        makeKey()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.2; animator().alphaValue = 1 }
    }

    func dismiss() {
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.15; animator().alphaValue = 0 }) { [weak self] in
            Task { @MainActor in
                let m = JarvisDialogModel.shared
                if m.ask == nil && m.screen == nil && m.notice == nil { self?.orderOut(nil) }
            }
        }
    }
}

// MARK: - View

struct JarvisDialogView: View {
    @ObservedObject private var m = JarvisDialogModel.shared
    @State private var copied = false

    private var tint: Color { m.ask != nil || m.notice != nil ? .orange : CyberFrame.blue }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Circle().fill(tint).frame(width: 6, height: 6).shadow(color: tint, radius: 4)
                Text(m.ask != nil ? "JARVIS // CONFIRM"
                     : "JARVIS // \((m.notice?.title ?? m.screen?.title ?? "").uppercased())")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced)).tracking(2.5)
                    .foregroundColor(tint).lineLimit(1)
                Spacer()
                if m.ask == nil && m.notice == nil {
                    Button { JarvisDialogController.shared.closeAll() } label: {
                        Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundColor(.white.opacity(0.6))
                    }
                    .buttonStyle(.plain).pointerStyle(.link).tip("Close (Esc)")
                }
            }
            Rectangle().fill(LinearGradient(colors: [CyberFrame.blue.opacity(0.8), CyberFrame.blue.opacity(0)],
                                            startPoint: .leading, endPoint: .trailing))
                .frame(height: 1)

            if let ask = m.ask {
                Text(ask).font(.system(size: 17, weight: .medium)).foregroundColor(.white.opacity(0.95))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                HStack(spacing: 12) {
                    Text("RETURN = YES   ESC = NO").font(.system(size: 9, design: .monospaced)).foregroundColor(.white.opacity(0.35))
                    Spacer()
                    CyberButton(title: "NO", color: .red) { m.answer(false) }
                    CyberButton(title: "YES", color: .green) { m.answer(true) }
                }
            } else if let n = m.notice {
                if let art = m.art {
                    JarvisHealthArtView(art: art) { m.noticeAction(.done) }
                        .frame(maxWidth: .infinity)
                }
                Text(n.text).font(.system(size: 17, weight: .medium)).foregroundColor(.white.opacity(0.95))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                HStack(spacing: 12) {
                    Text(n.snoozable ? "RETURN = DONE   ESC = SNOOZE" : "RETURN = DONE")
                        .font(.system(size: 9, design: .monospaced)).foregroundColor(.white.opacity(0.35))
                    Spacer()
                    if n.snoozable { CyberButton(title: "SNOOZE 10 MIN", color: CyberFrame.blue) { m.noticeAction(.snooze) } }
                    CyberButton(title: "DONE", color: .green) { m.noticeAction(.done) }
                }
            } else if let screen = m.screen {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(screen.lines.enumerated()), id: \.offset) { _, line in
                            HStack(alignment: .top, spacing: 8) {
                                Text("›").foregroundColor(tint.opacity(0.8))
                                Text(line).foregroundColor(.white.opacity(0.92)).textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .font(.system(size: 13, design: .monospaced))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack {
                    Spacer()
                    CyberButton(title: copied ? "COPIED" : "COPY", color: tint) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(screen.lines.joined(separator: "\n"), forType: .string)
                        copied = true
                    }
                }
            }
        }
        .padding(20)
        .background(CyberFrame(tint: tint))
        .padding(4)      // room for the line glow, nothing more
        .environment(\.colorScheme, .dark)
        .onHover { JarvisDialogController.shared.hovering = $0 }
        .onChange(of: m.screen) { copied = false }
    }
}

/// The one glass used by the windows and the HUD disc: a full blur (so text reads over bright pages), a light
/// dark layer and a blue wash (so it still looks see-through and bluish over dark ones).
struct JarvisGlass<S: Shape>: View {
    let shape: S
    var body: some View {
        ZStack {
            shape.fill(.ultraThinMaterial)
            shape.fill(Color.black.opacity(0.32))
            shape.fill(LinearGradient(colors: [Color(red: 0.10, green: 0.45, blue: 0.85).opacity(0.22),
                                               Color(red: 0.05, green: 0.25, blue: 0.60).opacity(0.16)],
                                      startPoint: .top, endPoint: .bottom))
        }
    }
}

/// Same look as the HUD: the dark glass of the disc behind the ring, thin cyan lines that glow, HUD ticks.
/// No halo outside the window.
struct CyberFrame: View {
    let tint: Color
    static let blue = JarvisRingTint.of(.listening, asking: false)

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let blue = Self.blue
        ZStack {
            JarvisGlass(shape: shape)
            shape.stroke(blue.opacity(0.45), lineWidth: 1)
            // HUD accents: brighter corner arcs and a row of ticks along the top edge.
            Canvas { g, size in
                let w = size.width, h = size.height, l: CGFloat = 22
                var p = Path()
                p.move(to: CGPoint(x: 0, y: l)); p.addLine(to: CGPoint(x: 0, y: 8)); p.addQuadCurve(to: CGPoint(x: 8, y: 0), control: .zero)
                p.addLine(to: CGPoint(x: l, y: 0))
                p.move(to: CGPoint(x: w - l, y: h)); p.addLine(to: CGPoint(x: w - 8, y: h))
                p.addQuadCurve(to: CGPoint(x: w, y: h - 8), control: CGPoint(x: w, y: h)); p.addLine(to: CGPoint(x: w, y: h - l))
                g.stroke(p, with: .color(blue), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                for i in 0..<24 {
                    let x = w - 30 - CGFloat(i) * 5
                    var t = Path(); t.move(to: CGPoint(x: x, y: 0)); t.addLine(to: CGPoint(x: x, y: i % 6 == 0 ? 6 : 3))
                    g.stroke(t, with: .color(blue.opacity(i % 6 == 0 ? 0.8 : 0.4)), lineWidth: 1)
                }
            }
            .shadow(color: blue.opacity(0.6), radius: 3)     // glow on the lines only
        }
        .compositingGroup()
    }
}

struct CyberButton: View {
    let title: String
    let color: Color
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 12, weight: .bold, design: .monospaced)).tracking(2)
                .foregroundColor(hover ? .black : color)
                .padding(.horizontal, 18).padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hover ? color : color.opacity(0.14)))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(color.opacity(0.8), lineWidth: 1))
                .shadow(color: color.opacity(hover ? 0.5 : 0), radius: 3)
        }
        .buttonStyle(.plain).pointerStyle(.link)
        .onHover { hover = $0 }
    }
}
