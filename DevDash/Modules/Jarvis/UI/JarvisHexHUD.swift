//
//  JarvisHexHUD.swift
//  DevDash
//
//  An experimental HUD in the shape of the home page hive: a turning hexagon frame with ticks, a dashed hexagon
//  turning the other way, hexagon segments, a ring of small hexagon dots for the voice, and a honeycomb core of seven
//  cells. The centre cell is the core; the six around it light up in a wave with the voice. Same motion rules and
//  colours as the ring HUD.
//

import SwiftUI

struct JarvisHexHUD: View {
    let phase: JarvisSession.Phase
    let level: CGFloat
    let asking: Bool
    var music = false
    @State private var spin = JarvisHUDRing.Spin()

    /// Pointy-top hexagon around `c`, turned by `deg`.
    static func hex(_ c: CGPoint, _ r: CGFloat, _ deg: Double = 0) -> Path {
        var p = Path()
        for k in 0..<6 {
            let a = (Double(k) * 60 - 90 + deg) * .pi / 180
            let pt = CGPoint(x: c.x + r * cos(a), y: c.y + r * sin(a))
            if k == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        p.closeSubpath()
        return p
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: phase == .off)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            let tint = JarvisRingTint.of(phase, asking: asking)
            let busy = phase == .working || phase == .connecting
            let speaking = phase == .speaking
            let lv = JarvisHUDRing.level(level, speaking: speaking, music: music, t: t)
            let rate = busy ? 0.8 : (speaking ? 0.2 + lv * 0.8 : 0.12)
            let s = spin.step(t, rate: rate)

            Canvas { g, size in
                let c = CGPoint(x: size.width / 2, y: size.height / 2)
                let R = min(size.width, size.height) / 2 - 6

                // 1. Outer hexagon frame with ticks along each edge. It stays still, lined up with the glass; a short
                //    bright light runs along its edges instead.
                let outerTurn = 0.0
                let frame = Self.hex(c, R, outerTurn)
                g.stroke(frame, with: .color(tint.opacity(0.5)), lineWidth: 0.9)
                let run = (s * 0.7).truncatingRemainder(dividingBy: 1)       // ~12 s a lap when idle
                for (start, len, w, a) in [(run, 0.07, 2.2, 0.95), (run - 0.02, 0.02, 4.0, 0.35)] {
                    let from = (start + 1).truncatingRemainder(dividingBy: 1)
                    let to = from + len
                    let glow = to <= 1 ? frame.trimmedPath(from: from, to: to)
                        : { var p = frame.trimmedPath(from: from, to: 1); p.addPath(frame.trimmedPath(from: 0, to: to - 1)); return p }()
                    g.stroke(glow, with: .color(tint.opacity(a)), style: StrokeStyle(lineWidth: w, lineCap: .round))
                }
                for k in 0..<6 {
                    let a1 = (Double(k) * 60 - 90 + outerTurn) * .pi / 180, a2 = (Double(k + 1) * 60 - 90 + outerTurn) * .pi / 180
                    let p1 = CGPoint(x: c.x + R * cos(a1), y: c.y + R * sin(a1)), p2 = CGPoint(x: c.x + R * cos(a2), y: c.y + R * sin(a2))
                    for i in 1..<12 {
                        let f = CGFloat(i) / 12
                        let pt = CGPoint(x: p1.x + (p2.x - p1.x) * f, y: p1.y + (p2.y - p1.y) * f)
                        let toC = CGPoint(x: c.x - pt.x, y: c.y - pt.y)
                        let len = hypot(toC.x, toC.y)
                        let tick: CGFloat = i % 4 == 0 ? 7 : 3
                        var p = Path()
                        p.move(to: pt); p.addLine(to: CGPoint(x: pt.x + toC.x / len * tick, y: pt.y + toC.y / len * tick))
                        g.stroke(p, with: .color(tint.opacity(i % 4 == 0 ? 0.8 : 0.35)), lineWidth: i % 4 == 0 ? 1.2 : 0.7)
                    }
                }

                // 2. Readouts, as on the ring.
                let readouts = [String(format: "%03.0f", (s * 3).truncatingRemainder(dividingBy: 360)),
                                String(format: "%.2f", lv), busy ? "PROC" : (speaking ? "VOX" : "RDY")]
                for (i, txt) in readouts.enumerated() {
                    let a = (-150.0 + Double(i) * 50) * .pi / 180
                    g.draw(Text(txt).font(.system(size: 7, weight: .medium, design: .monospaced)).foregroundColor(tint.opacity(0.7)),
                           at: CGPoint(x: c.x + (R - 20) * cos(a), y: c.y + (R - 20) * sin(a)))
                }

                // 3. A dashed hexagon turning the other way, and thick hexagon segments.
                // Dashes flow along the edges (marching lights); the hexagon itself stays still.
                g.stroke(Self.hex(c, R - 30), with: .color(tint.opacity(0.4)),
                         style: StrokeStyle(lineWidth: 1, dash: [2, 5], dashPhase: -s * 25))
                // Thick segments on fixed edges: each of the six edges lights up in turn.
                let seg = Self.hex(c, R - 38)
                let lit = s * 3
                for k in 0..<6 {
                    let from = Double(k) / 6 + 0.02, to = Double(k + 1) / 6 - 0.02
                    let phase = (lit - Double(k)).truncatingRemainder(dividingBy: 6)
                    let p = phase < 0 ? phase + 6 : phase
                    let bright = max(0.0, 1 - p / 2.2)            // the newest edge brightest, fading over the next two
                    g.stroke(seg.trimmedPath(from: from, to: to), with: .color(tint.opacity(0.18 + 0.7 * bright)),
                             style: StrokeStyle(lineWidth: 4, lineCap: .butt))
                }

                // 4. Voice: small hexagon dots on a circle; they grow with the sound.
                let r5 = R - 54
                for i in 0..<36 {
                    let a = Double(i) * 10 * .pi / 180 - .pi / 2
                    let di = Double(i)
                    let w1: Double = sin(di * 0.9 + t * 4)
                    let w2: Double = sin(di * 0.37 - t * 2.2)
                    let ripple: Double = 0.5 + 0.5 * w1 * w2
                    let dot = 1.6 + lv * 5 * ripple
                    let pt = CGPoint(x: c.x + r5 * cos(a), y: c.y + r5 * sin(a))
                    g.fill(Self.hex(pt, dot), with: .color(tint.opacity(0.35 + 0.65 * ripple * max(lv, 0.25))))
                }

                // 5. Working: a sweep inside the hexagon.
                if busy {
                    let a = (t * 75).truncatingRemainder(dividingBy: 360)
                    var wedge = Path()
                    wedge.move(to: c)
                    wedge.addArc(center: c, radius: R - 40, startAngle: .degrees(a - 50), endAngle: .degrees(a), clockwise: false)
                    wedge.closeSubpath()
                    var inner = g
                    inner.clip(to: Self.hex(c, R - 40))
                    inner.fill(wedge, with: .conicGradient(Gradient(colors: [.clear, tint.opacity(0.35)]), center: c, angle: .degrees(a - 50)))
                }

                // 6. Honeycomb core: the centre cell and six around it, lit in a wave with the voice.
                let cell = 12 + lv * 3
                let step = cell * 1.732 + 2
                for k in 0..<6 {
                    let a = (Double(k) * 60) * .pi / 180
                    let pc = CGPoint(x: c.x + step * cos(a), y: c.y + step * sin(a))
                    let wave = 0.5 + 0.5 * sin(t * 5 - Double(k) * 1.05)
                    let glow = 0.10 + 0.55 * lv * wave + (busy ? 0.1 * wave : 0)
                    g.fill(Self.hex(pc, cell), with: .color(tint.opacity(glow)))
                    g.stroke(Self.hex(pc, cell), with: .color(tint.opacity(0.55)), lineWidth: 1)
                }
                g.fill(Self.hex(c, cell * 2.2), with: .radialGradient(Gradient(colors: [tint.opacity(0.35 + 0.3 * lv), .clear]),
                                                                       center: c, startRadius: 0, endRadius: cell * 2.2))
                g.fill(Self.hex(c, cell), with: .radialGradient(Gradient(colors: [.white.opacity(0.95), tint.opacity(0.85)]),
                                                                 center: c, startRadius: 0, endRadius: cell))
                g.stroke(Self.hex(c, cell), with: .color(tint), lineWidth: 1.4)
            }
            .blendMode(.screen)
            .shadow(color: tint.opacity(0.55), radius: 8 + 6 * lv)
        }
    }
}
