//
//  JarvisHUDRing.swift
//  DevDash
//
//  The "HUD" look: an original sci-fi assistant interface drawn in one Canvas.
//  Outside in: ticked bezel turning slowly, small readouts, thick arc segments turning opposite ways, a ring of
//  voice bars that follows the sound, a dashed ring, a radar sweep while working, and a glowing core.
//

import SwiftUI

struct JarvisHUDRing: View {
    let phase: JarvisSession.Phase
    let level: CGFloat
    let asking: Bool
    var music = false
    @State private var spin = Spin()

    /// Jarvis's voice fully, the user's faintly (30%). Music playing and nobody talking: a soft beat in the voice
    /// bars (a rhythm, not the real sound).
    static func level(_ raw: CGFloat, speaking: Bool, music: Bool, t: Double) -> Double {
        let lv = Double(min(1, max(0, raw))) * (speaking ? 1 : 0.3)
        guard music, !speaking, lv < 0.1 else { return lv }
        let beat: Double = pow(max(0, sin(t * Double.pi * 1.9)), 6)
        return max(lv, 0.05 + 0.22 * beat)
    }

    /// Turning angle that speeds up and slows down smoothly.
    final class Spin {
        private var value = 0.0, last = 0.0
        func step(_ t: Double, rate: Double) -> Double {
            if last > 0 { value += min(0.1, t - last) * rate }
            last = t
            return value
        }
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: phase == .off)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            let tint = JarvisRingTint.of(phase, asking: asking)
            let busy = phase == .working || phase == .connecting
            // Mostly still when idle. Jarvis's voice drives the motion; your voice shows only faintly; working is steady.
            let speaking = phase == .speaking
            let lv = Self.level(level, speaking: speaking, music: music, t: t)
            let rate = busy ? 0.8 : (speaking ? 0.2 + lv * 0.8 : 0.12)
            let spinT = spin.step(t, rate: rate)       // smooth: no jump when the rate changes
            let speed = 1.0

            Canvas { g, size in
                let c = CGPoint(x: size.width / 2, y: size.height / 2)
                let R = min(size.width, size.height) / 2 - 6

                func arc(_ r: Double, _ from: Double, _ to: Double, _ w: Double, _ color: Color, cap: CGLineCap = .butt) {
                    var p = Path()
                    p.addArc(center: c, radius: r, startAngle: .degrees(from), endAngle: .degrees(to), clockwise: false)
                    g.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: w, lineCap: cap))
                }
                func point(_ r: Double, _ deg: Double) -> CGPoint {
                    CGPoint(x: c.x + r * cos(deg * .pi / 180), y: c.y + r * sin(deg * .pi / 180))
                }

                // 1. Outer bezel: thin circle with 120 ticks, every 10th long. Turns slowly.
                arc(R, 0, 360, 0.8, tint.opacity(0.45))
                let bezel = spinT * 1.5 * speed
                for i in 0..<120 {
                    let a = Double(i) * 3 + bezel
                    let long = i % 10 == 0
                    var p = Path()
                    p.move(to: point(R - (long ? 9 : 4), a)); p.addLine(to: point(R, a))
                    g.stroke(p, with: .color(tint.opacity(long ? 0.8 : 0.35)), lineWidth: long ? 1.3 : 0.7)
                }

                // 2. Readouts on the bezel: small numbers that drift.
                let readouts = [String(format: "%03.0f", (spinT * 3).truncatingRemainder(dividingBy: 360)),
                                String(format: "%.2f", lv),
                                busy ? "PROC" : (phase == .speaking ? "VOX" : "RDY")]
                for (i, s) in readouts.enumerated() {
                    let a = -150.0 + Double(i) * 50
                    g.draw(Text(s).font(.system(size: 7, weight: .medium, design: .monospaced)).foregroundColor(tint.opacity(0.7)),
                           at: point(R - 17, a))
                }

                // 3. Thick arc segments, two rings turning opposite ways.
                let r3 = R - 30
                let s1 = spinT * 9 * speed
                for (from, len) in [(0.0, 70.0), (95.0, 40.0), (160.0, 110.0), (290.0, 45.0)] {
                    arc(r3, from + s1, from + s1 + len, 5, tint.opacity(0.75))
                }
                let r4 = R - 39
                let s2 = -spinT * 13 * speed
                for (from, len) in [(20.0, 30.0), (80.0, 90.0), (200.0, 20.0), (240.0, 85.0)] {
                    arc(r4, from + s2, from + s2 + len, 1.6, tint.opacity(0.55))
                }
                // Bracket marks left and right, fixed.
                arc(R - 23, 160, 200, 2, tint.opacity(0.9), cap: .round)
                arc(R - 23, -20, 20, 2, tint.opacity(0.9), cap: .round)

                // 4. Voice bars: 72 bars around a circle, length from the sound level with some ripple.
                let r5 = R - 50
                let bars = 72
                for i in 0..<bars {
                    let a = Double(i) * 360 / Double(bars) - 90
                    let di = Double(i)
                    let w1: Double = sin(di * 0.9 + t * 4)
                    let w2: Double = sin(di * 0.37 - t * 2.2)
                    let ripple: Double = 0.5 + 0.5 * w1 * w2
                    let len = 2 + lv * 16 * ripple       // flat when nobody is talking
                    var p = Path()
                    p.move(to: point(r5, a)); p.addLine(to: point(r5 + len, a))
                    g.stroke(p, with: .color(tint.opacity(0.5 + 0.5 * ripple * max(lv, 0.2))), lineWidth: 1.5)
                }

                // 5. Dashed inner ring turning fast.
                let r6 = r5 - 7
                let s3 = spinT * 22 * speed
                for i in 0..<24 where i % 3 != 0 {
                    let a = Double(i) * 15 + s3
                    arc(r6, a, a + 8, 1.2, tint.opacity(0.6))
                }

                // 6. Radar sweep while working or connecting.
                if busy {
                    let a = (t * 75).truncatingRemainder(dividingBy: 360)
                    var wedge = Path()
                    wedge.move(to: c)
                    wedge.addArc(center: c, radius: r6, startAngle: .degrees(a - 50), endAngle: .degrees(a), clockwise: false)
                    wedge.closeSubpath()
                    g.fill(wedge, with: .conicGradient(Gradient(colors: [.clear, tint.opacity(0.35)]), center: c,
                                                       angle: .degrees(a - 50)))
                }

                // 7. Core: glow, rings, bright centre. Grows with the sound.
                let core = 16 + lv * 9 + (0.5 + 0.5 * sin(t * 0.8)) * 0.8
                g.fill(Path(ellipseIn: CGRect(x: c.x - core * 2, y: c.y - core * 2, width: core * 4, height: core * 4)),
                       with: .radialGradient(Gradient(colors: [tint.opacity(0.45 + 0.4 * lv), tint.opacity(0.08), .clear]),
                                             center: c, startRadius: 0, endRadius: core * 2))
                arc(core + 7, 0, 360, 1, tint.opacity(0.5))
                arc(core, 0, 360, 2, tint.opacity(0.95))
                g.fill(Path(ellipseIn: CGRect(x: c.x - core * 0.55, y: c.y - core * 0.55, width: core * 1.1, height: core * 1.1)),
                       with: .radialGradient(Gradient(colors: [.white.opacity(0.95), tint.opacity(0.8)]),
                                             center: c, startRadius: 0, endRadius: core * 0.55))
            }
            .blendMode(.screen)
            .shadow(color: tint.opacity(0.55), radius: 8 + 6 * lv)
        }
    }
}
