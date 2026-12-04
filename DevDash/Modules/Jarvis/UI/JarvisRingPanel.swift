//
//  JarvisRingPanel.swift
//  DevDash
//
//  The minimal Jarvis panel: the HUD ring on a frosted disc, no text box.
//  Text appears only when needed: a yes/no question, or an error.
//

import SwiftUI

struct JarvisRingPanel: View {
    let d: JarvisDisplay
    let answer: (Bool) -> Void
    @State private var hover = false
    @AppStorage("jarvis.hud.shape") private var shape = "hex"

    var body: some View {
        VStack(spacing: 6) {
            ZStack(alignment: .topTrailing) {
                let level = CGFloat(d.phase == .speaking ? d.voice : (d.phase == .listening ? d.mic : 0))
                ZStack {
                    if shape == "hex" {
                        JarvisBackdrop(tint: JarvisRingTint.of(d.phase, asking: d.ask != nil), hex: true).frame(width: 232, height: 232)
                    } else {
                        JarvisBackdrop(tint: JarvisRingTint.of(d.phase, asking: d.ask != nil)).frame(width: 226, height: 226)
                    }
                    Group {
                        if shape == "hex" {
                            JarvisHexHUD(phase: d.phase, level: level, asking: d.ask != nil, music: d.music)
                        } else {
                            JarvisHUDRing(phase: d.phase, level: level, asking: d.ask != nil, music: d.music)
                        }
                    }
                        .frame(width: 220, height: 220)
                        // Waiting: dimmer. Hearing a voice, speaking, working or asking: full brightness.
                        .opacity(d.phase == .listening && !d.hearing && d.ask == nil ? 0.5 : 1)
                        .animation(.easeOut(duration: 0.25), value: d.hearing)
                }
                .frame(width: 230, height: 230)
                JarvisCloseButton().opacity(hover ? 1 : 0).padding(.top, 4)
            }
            Group {
                if d.ask != nil {
                    Text("AWAITING YES / NO").font(.system(size: 9, weight: .medium, design: .monospaced)).tracking(4)
                        .foregroundColor(.orange.opacity(0.8))
                } else if case .failed(let why) = d.phase {
                    Text(why).font(.system(size: 11, weight: .medium)).foregroundColor(.red)
                        .multilineTextAlignment(.center).lineLimit(2)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Capsule().fill(Color.black.opacity(0.55)))
                } else {
                    Text(status).font(.system(size: 9, weight: .medium, design: .monospaced)).tracking(4)
                        .foregroundColor(JarvisRingTint.of(d.phase, asking: false).opacity(d.hearing ? 1 : 0.55))
                }
            }
            .frame(maxWidth: 240)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
    }

    private var status: String {
        switch d.phase {
        case .off: ""
        case .connecting: "CONNECTING"
        case .listening: d.hearing ? "HEARING YOU" : "LISTENING"
        case .speaking: "SPEAKING"
        case .working: "WORKING"
        case .failed: "ERROR"
        }
    }
}

/// Ring colours: blue normally, orange only when asking for a yes or no, red on an error.
enum JarvisRingTint {
    static func of(_ phase: JarvisSession.Phase, asking: Bool) -> Color {
        if case .failed = phase { return .red }
        if asking { return .orange }
        return Color(red: 0.35, green: 0.85, blue: 1.0)
    }
}

/// A frosted dark disc behind the ring, fading out at the edge, so it reads on any background.
struct JarvisBackdrop: View {
    let tint: Color
    var hex = false
    var body: some View {
        // The same glass as the windows, as a disc with a thin glowing edge, so the ring reads on any background.
        ZStack {
            if hex {
                JarvisGlass(shape: HexagonShape())
                HexagonShape().stroke(tint.opacity(0.45), lineWidth: 1).shadow(color: tint.opacity(0.6), radius: 3)
            } else {
                JarvisGlass(shape: Circle())
                Circle().stroke(tint.opacity(0.45), lineWidth: 1).shadow(color: tint.opacity(0.6), radius: 3)
            }
        }
        .allowsHitTesting(false)
    }
}
