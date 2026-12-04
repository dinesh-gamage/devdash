//
//  JarvisMiniHUD.swift
//  DevDash
//
//  The small HUD, for when Jarvis lives in the menu bar or on the Dock icon instead of the middle of the screen.
//  The same HUD (hexagon or ring), scaled down, moving with Jarvis's state. In the menu bar a click ends the
//  conversation. On the Dock the icon becomes the HUD while Jarvis is open, then goes back.
//  Windows still open around the middle of the screen, without lines.
//

import AppKit
import SwiftUI

/// Lets a borderless window be dragged by any part that is not a control.
final class JarvisDragHost<Content: View>: NSHostingView<Content> {
    override var mouseDownCanMoveWindow: Bool { true }
}

/// A view that lets clicks through to what is under it (the menu bar button).
private final class PassThroughHost<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
final class JarvisMiniHUD: NSObject {
    static let shared = JarvisMiniHUD()
    private var item: NSStatusItem?
    private var dockTimer: Timer?
    private var place = ""

    func show(_ place: String) {
        guard place != self.place else { return }
        hide()
        self.place = place
        if place == "menu" {
            let item = NSStatusBar.system.statusItem(withLength: 30)
            if let button = item.button {
                let host = PassThroughHost(rootView: JarvisMiniView(size: 22))
                host.frame = NSRect(x: 4, y: 0, width: 22, height: 22)
                host.autoresizingMask = [.minYMargin, .maxYMargin]
                button.addSubview(host)
                host.frame.origin.y = (button.bounds.height - 22) / 2
                button.target = self
                button.action = #selector(clicked)
                button.toolTip = "Jarvis: click to end"
            }
            self.item = item
            JarvisLog.write("hud", "small HUD in the menu bar")
        } else if place == "dock" {
            let host = PassThroughHost(rootView: JarvisMiniView(size: 112).padding(8))
            host.frame = NSRect(x: 0, y: 0, width: 128, height: 128)
            NSApp.dockTile.contentView = host
            NSApp.dockTile.display()
            // The Dock only redraws when asked.
            dockTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 12, repeats: true) { _ in
                MainActor.assumeIsolated { NSApp.dockTile.display() }
            }
            JarvisLog.write("hud", "small HUD on the Dock icon")
        }
    }

    func hide() {
        if let item { NSStatusBar.system.removeStatusItem(item) }
        item = nil
        if dockTimer != nil || NSApp.dockTile.contentView != nil {
            dockTimer?.invalidate()
            dockTimer = nil
            NSApp.dockTile.contentView = nil
            NSApp.dockTile.display()
        }
        place = ""
    }

    @objc private func clicked() { JarvisPanelRoot.close() }
}

/// The HUD scaled down to `size` points, following the live session or the preview.
struct JarvisMiniView: View {
    let size: CGFloat
    @ObservedObject private var session = JarvisSession.shared
    @ObservedObject private var preview = JarvisPreview.shared
    @ObservedObject private var music = JarvisMusic.shared
    @AppStorage("jarvis.hud.shape") private var shape = "hex"

    var body: some View {
        let d = JarvisPanelRoot.display(session, preview, music)
        let level = CGFloat(d.phase == .speaking ? d.voice : (d.phase == .listening ? d.mic : 0))
        let tint = JarvisRingTint.of(d.phase, asking: d.ask != nil)
        let speaking = d.phase == .speaking
        let awake = speaking || d.phase == .listening || d.phase == .working || d.ask != nil
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !awake)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            // Speaking: grows and shrinks with the voice. Listening: lit, breathing gently. Otherwise: small and dim.
            let scale: CGFloat = speaking ? 0.84 + 0.16 * min(1, level * 1.6)
                : (awake ? 0.9 + 0.03 * CGFloat(sin(t * 2.2)) : 0.84)
            let glow = speaking ? 0.6 + 0.4 * Double(min(1, level * 1.6)) : (awake ? 0.55 + 0.15 * sin(t * 2.2) : 0.2)
            ZStack {
                // A light, not a dark disc: a glow in Jarvis's colour behind the HUD.
                Circle()
                    .fill(RadialGradient(colors: [tint.opacity(0.55 * glow), tint.opacity(0.15 * glow), .clear],
                                         center: .center, startRadius: 0, endRadius: 120))
                    .frame(width: 240, height: 240)
                Group {
                    if shape == "hex" {
                        JarvisHexHUD(phase: d.phase, level: level, asking: d.ask != nil, music: d.music)
                    } else {
                        JarvisHUDRing(phase: d.phase, level: level, asking: d.ask != nil, music: d.music)
                    }
                }
                .frame(width: 220, height: 220)
                .brightness(awake ? 0.12 : 0)
                .saturation(awake ? 1.3 : 0.8)
                .opacity(awake ? 1 : 0.6)
            }
            .frame(width: 240, height: 240)
            .scaleEffect(scale * size / 240)
            .frame(width: size, height: size)
            .shadow(color: tint.opacity(glow * 0.9), radius: size * 0.12)
        }
        .environment(\.colorScheme, .dark)
    }
}
