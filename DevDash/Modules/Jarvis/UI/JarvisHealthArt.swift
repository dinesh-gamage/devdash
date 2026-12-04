//
//  JarvisHealthArt.swift
//  DevDash
//
//  Small looping animations for the health reminders, in the HUD's cyan, shown in the reminder window:
//  - Eyes: two eyes turn toward a far horizon and blink, with a 20-second ring that closes the window at zero.
//  - Water: a bottle tips and pours into a glass that fills.
//  - Break: a figure stands up from a chair, stretches, and walks away.
//

import SwiftUI

enum JarvisHealthArt: Equatable {
    case eyes, water, walk
}

struct JarvisHealthArtView: View {
    let art: JarvisHealthArt
    /// Called when the 20-second eye rest is over.
    var finished: () -> Void = {}

    var body: some View {
        switch art {
        case .eyes: EyesArt(finished: finished)
        case .water: WaterArt()
        case .walk: WalkArt()
        }
    }
}

private let cyan = Color(red: 0.35, green: 0.85, blue: 1.0)

// MARK: - Eyes

private struct EyesArt: View {
    let finished: () -> Void
    @State private var start = Date()
    @State private var done = false
    private let total = 20.0

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { ctx in
            let t = ctx.date.timeIntervalSince(start)
            let left = max(0, total - t)
            HStack(spacing: 28) {
                ZStack {
                    // Far horizon: mountains and a small sun, where the eyes look.
                    Canvas { g, size in
                        let w = size.width, h = size.height
                        var m = Path()
                        m.move(to: CGPoint(x: 0, y: h))
                        m.addLine(to: CGPoint(x: w * 0.25, y: h * 0.45))
                        m.addLine(to: CGPoint(x: w * 0.42, y: h * 0.7))
                        m.addLine(to: CGPoint(x: w * 0.62, y: h * 0.3))
                        m.addLine(to: CGPoint(x: w, y: h))
                        g.stroke(m, with: .color(cyan.opacity(0.45)), lineWidth: 1.4)
                        g.fill(Path(ellipseIn: CGRect(x: w * 0.78, y: h * 0.1, width: 14, height: 14)), with: .color(.orange.opacity(0.8)))
                    }
                    .frame(width: 150, height: 60)
                    .offset(y: -34)
                    HStack(spacing: 14) { eye(t); eye(t) }
                        .offset(y: 24)
                }
                .frame(width: 170, height: 130)
                // Countdown ring.
                ZStack {
                    Circle().stroke(cyan.opacity(0.15), lineWidth: 5)
                    Circle().trim(from: 0, to: left / total)
                        .stroke(cyan, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .shadow(color: cyan.opacity(0.7), radius: 4)
                    Text("\(Int(left.rounded(.up)))").font(.system(size: 26, weight: .semibold, design: .monospaced)).foregroundColor(.white)
                }
                .frame(width: 84, height: 84)
            }
            .onChange(of: left == 0) { _, zero in
                if zero && !done { done = true; finished() }
            }
        }
    }

    /// An eye whose pupil drifts up and to the right (toward the far sun) and blinks now and then.
    private func eye(_ t: Double) -> some View {
        let look = min(1, t / 2.5)                              // turns toward the horizon in the first seconds
        let drift = sin(t * 0.6) * 2
        let blink = (t.truncatingRemainder(dividingBy: 4.5)) < 0.15 ? 0.1 : 1.0
        return ZStack {
            Ellipse().stroke(cyan, lineWidth: 2).frame(width: 52, height: 32)
            Circle().fill(cyan)
                .frame(width: 16, height: 16)
                .overlay(Circle().fill(Color.black.opacity(0.7)).frame(width: 6, height: 6))
                .offset(x: 9 * look + drift, y: -5 * look)
        }
        .scaleEffect(x: 1, y: blink)
    }
}

// MARK: - Water

private struct WaterArt: View {
    @State private var start = Date()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { ctx in
            let t = ctx.date.timeIntervalSince(start).truncatingRemainder(dividingBy: 6)
            let tilt = min(1, t / 1.0)                                     // bottle tips over a second
            let pouring = t > 1.0 && t < 4.5
            let fill = min(1, max(0, (t - 1.0) / 3.5)) * 0.8                // glass fills to 80%
            Canvas { g, size in
                let gx = size.width * 0.62, gy = size.height - 10           // glass bottom centre
                let gw: CGFloat = 54, gh: CGFloat = 70
                // Glass: slightly tapered.
                var glass = Path()
                glass.move(to: CGPoint(x: gx - gw / 2, y: gy - gh))
                glass.addLine(to: CGPoint(x: gx - gw / 2 + 6, y: gy))
                glass.addLine(to: CGPoint(x: gx + gw / 2 - 6, y: gy))
                glass.addLine(to: CGPoint(x: gx + gw / 2, y: gy - gh))
                // Water inside, with a little wave on top.
                let level = gy - gh * fill
                var water = Path()
                water.move(to: CGPoint(x: gx - gw / 2 + 6 * (1 - fill) + 2, y: level))
                for i in 0...20 {
                    let x = gx - gw / 2 + 3 + CGFloat(i) / 20 * (gw - 6)
                    water.addLine(to: CGPoint(x: x, y: level + sin(Double(i) * 0.9 + t * 8) * (pouring ? 1.5 : 0.6)))
                }
                water.addLine(to: CGPoint(x: gx + gw / 2 - 8, y: gy - 2))
                water.addLine(to: CGPoint(x: gx - gw / 2 + 8, y: gy - 2))
                water.closeSubpath()
                if fill > 0 {
                    g.fill(water, with: .linearGradient(Gradient(colors: [cyan.opacity(0.75), Color.blue.opacity(0.55)]),
                                                        startPoint: CGPoint(x: gx, y: level), endPoint: CGPoint(x: gx, y: gy)))
                }
                g.stroke(glass, with: .color(.white.opacity(0.85)), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                // Stream from the bottle mouth into the glass.
                let mouth = CGPoint(x: gx - 30, y: gy - gh - 34)
                if pouring {
                    var s = Path()
                    s.move(to: mouth)
                    s.addQuadCurve(to: CGPoint(x: gx - 4, y: level), control: CGPoint(x: gx - 6, y: mouth.y))
                    g.stroke(s, with: .color(cyan.opacity(0.85)), style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [6, 4], dashPhase: -t * 60))
                }
                // Bottle: rotated around its mouth.
                var bottle = Path()
                bottle.addRoundedRect(in: CGRect(x: -16, y: -92, width: 32, height: 70), cornerSize: CGSize(width: 8, height: 8))
                bottle.addRect(CGRect(x: -7, y: -22, width: 14, height: 18))
                bottle.addRoundedRect(in: CGRect(x: -9, y: -6, width: 18, height: 6), cornerSize: CGSize(width: 2, height: 2))
                let angle = Angle.degrees(-15 - 110 * tilt).radians
                let tr = CGAffineTransform(translationX: mouth.x, y: mouth.y).rotated(by: angle)
                g.fill(bottle.applying(tr), with: .color(cyan.opacity(0.18)))
                g.stroke(bottle.applying(tr), with: .color(cyan), style: StrokeStyle(lineWidth: 2, lineJoin: .round))
            }
            .frame(width: 260, height: 140)
        }
    }
}

// MARK: - Walk

private struct WalkArt: View {
    @State private var start = Date()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { ctx in
            let t = ctx.date.timeIntervalSince(start).truncatingRemainder(dividingBy: 7)
            // 0–1.2 s seated, 1.2–2.6 s stand and stretch, 2.6–6 s walk away, then fade and loop.
            let walking = t > 2.6
            let x: CGFloat = walking ? CGFloat(min(1, (t - 2.6) / 3.4)) * 150 : 0
            let bob: CGFloat = walking ? CGFloat(abs(sin(t * 9))) * -3 : 0
            let symbol = t < 1.2 ? "figure.seated.side.left" : (t < 1.9 ? "figure.stand" : (t < 2.6 ? "figure.arms.open" : "figure.walk"))
            ZStack(alignment: .bottomLeading) {
                Rectangle().fill(cyan.opacity(0.35)).frame(width: 250, height: 1.5)
                Image(systemName: "chair.lounge").font(.system(size: 34)).foregroundColor(cyan.opacity(0.45))
                    .offset(x: 8, y: -2)
                Image(systemName: symbol).font(.system(size: 54, weight: .regular)).foregroundColor(.white)
                    .shadow(color: cyan.opacity(0.7), radius: 5)
                    .offset(x: 40 + x, y: -2 + bob)
                    .opacity(t > 6.2 ? max(0, 1 - (t - 6.2) / 0.8) : 1)
                Text(walking ? "→" : "").font(.title).foregroundColor(cyan.opacity(0.6)).offset(x: 220, y: -20)
            }
            .frame(width: 260, height: 110, alignment: .bottomLeading)
        }
    }
}
