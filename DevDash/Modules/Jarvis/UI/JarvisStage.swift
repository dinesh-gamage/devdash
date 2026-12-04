//
//  JarvisStage.swift
//  DevDash
//
//  The stage: the HUD sits in the middle of the screen; windows open at the four corners around it (top-right,
//  top-left, bottom-right, bottom-left; the oldest closes first), each joined to the ring by a glowing line.
//  Each window uses the same glass as the confirm window. Windows close by themselves after a while (not while the
//  pointer is on them), or with ✕ / Esc.
//

import AppKit
import SwiftUI
import Combine
import Charts

/// A live number from DevDash's Resource Monitor.
enum JarvisMetric: String, CaseIterable {
    case cpu, memory, network, disk

    var title: String {
        switch self { case .cpu: "CPU"; case .memory: "Memory"; case .network: "Network"; case .disk: "Disk I/O" }
    }
    var unit: String {
        switch self { case .cpu: "%"; case .memory: "GB"; case .network, .disk: "MB/s" }
    }
    /// Main value, and a second one drawn as a thinner line (upload, writes).
    func values(_ m: SystemMetrics) -> (Double, Double?) {
        switch self {
        case .cpu: (m.cpuUsagePercent, nil)
        case .memory: (m.memoryUsedGB, nil)
        case .network: (m.networkDownloadMBps, m.networkUploadMBps)
        case .disk: (m.diskReadMBps, m.diskWriteMBps)
        }
    }
    var names: (String, String?) {
        switch self {
        case .cpu: ("CPU", nil); case .memory: ("Used", nil)
        case .network: ("Down", "Up"); case .disk: ("Read", "Write")
        }
    }
}

struct JarvisBar: Equatable { let label: String; let value: Double }

/// What a side window shows. More kinds (chart, drawing, media) come next.
enum JarvisSideContent: Equatable {
    case list([String])
    case live(JarvisMetric)
    case bars([JarvisBar], unit: String)
    case nowPlaying
    case drawing(String)
    case web(URL)
    case research(JarvisResearchResult)
    /// The open todos, live: changes show at once.
    case todos
    /// The user's defaults, live.
    case defaults

    var width: CGFloat {
        switch self {
        case .drawing: 480; case .research: 460
        case .web(let u): u.host?.contains("google.") == true ? 620 : 560
        default: JarvisStage.width
        }
    }

    var height: CGFloat {
        switch self {
        case .nowPlaying: 200
        case .drawing: 380
        case .web(let u): u.host?.contains("google.") == true ? 560 : 420
        case .todos: min(380, 96 + CGFloat(max(1, JarvisReminders.shared.open.count)) * 26)
        case .defaults: min(320, 96 + CGFloat(max(1, JarvisDefaults.shared.items.count)) * 26)
        case .research(let r):
            min(470, 130 + CGFloat(r.answer.count / 55 + 1) * 18 + CGFloat(r.points.count) * 36 + CGFloat(r.sources.count) * 20)
        case .list(let lines): min(360, 92 + CGFloat(lines.count) * 22)
        case .live: 250
        case .bars(let bars, _): min(380, 110 + CGFloat(bars.count) * 26)
        }
    }

    var copyText: String? {
        switch self {
        case .list(let lines): lines.joined(separator: "\n")
        case .live, .nowPlaying, .drawing: nil
        case .todos: JarvisReminders.shared.open.map(\.text).joined(separator: "\n")
        case .defaults: JarvisDefaults.shared.list.map { "\($0.name): \($0.value)" }.joined(separator: "\n")
        case .web(let url): url.absoluteString
        case .research(let r): ([r.answer] + r.points.map { "- \($0)" } + r.sources.map { "\($0.title): \($0.url)" }).joined(separator: "\n")
        case .bars(let bars, let unit): bars.map { "\($0.label): \(JarvisBarFormat.text($0.value)) \(unit)" }.joined(separator: "\n")
        }
    }
}

extension JarvisSideContent {
    /// Which column it joins when a window of the same kind is open.
    var defaultGroup: String? {
        switch self {
        case .live: "charts"
        case .research: "research"
        case .web(let u): u.host?.contains("google.") == true ? "google" : nil
        default: nil
        }
    }

    /// Words the user may use for this kind of window.
    var kindName: String {
        switch self {
        case .list: "list window"
        case .live(let m): "live chart graph \(m.rawValue)"
        case .bars: "chart graph bars"
        case .nowPlaying: "now playing music player"
        case .drawing: "drawing diagram sketch picture"
        case .web(let url): "web page site browser \(url.host ?? "")"
        case .research(let r): "research search results answer \(r.question)"
        case .todos: "todos todo list tasks reminders"
        case .defaults: "defaults settings preferences"
        }
    }

    /// Windows that follow something live; only one of each is kept.
    var isLive: Bool {
        switch self { case .live, .nowPlaying, .todos, .defaults: true; default: false }
    }
}

enum JarvisBarFormat {
    static func text(_ v: Double) -> String { v >= 100 || v == v.rounded() ? String(format: "%.0f", v) : String(format: "%.1f", v) }
}

@MainActor
final class JarvisSideWindow: ObservableObject, Identifiable {
    let id = UUID()
    let title: String
    let content: JarvisSideContent
    let opened = Date()
    var panel: JarvisSidePanel?
    var hovering = false
    var lifetime: TimeInterval = 90
    /// Where the arranger put it; kept while it is open, so windows never jump.
    var frame: NSRect?
    /// Windows of the same kind (rates, weather…) stack in one column; `parent` is the window it sits under or over.
    var group: String?
    var parent: UUID?

    init(title: String, content: JarvisSideContent) {
        self.title = title
        self.content = content
    }
}

@MainActor
final class JarvisStage: ObservableObject {
    static let shared = JarvisStage()
    static let width: CGFloat = 400
    static let gap: CGFloat = 28
    static let maxWindows = 6

    @Published private(set) var windows: [JarvisSideWindow] = []
    /// Lines from the ring to each window, in screen coordinates.
    @Published private(set) var links: [JarvisLink] = []
    private var overlay: JarvisLinkOverlay?
    private var timer: Task<Void, Never>?

    var isActive: Bool { !windows.isEmpty }

    func open(_ title: String, _ content: JarvisSideContent, group: String? = nil) {
        // The same live window, or a window with the same title (the same day's calendar, the same rate):
        // replace the old one in the same spot instead of adding another.
        var keepFrame: NSRect?
        if let old = windows.first(where: { (content.isLive && $0.content == content) || $0.title.caseInsensitiveCompare(title) == .orderedSame }) {
            keepFrame = old.frame
            close(old, relayout: false)
        }
        let w = JarvisSideWindow(title: title, content: content)
        if let f = keepFrame {
            // Same top edge; the height follows the new content.
            w.frame = NSRect(x: f.minX, y: f.maxY - content.height, width: content.width, height: content.height)
        }
        w.group = group ?? content.defaultGroup
        if case .live = content { ResourceMonitorState.shared.monitor.startMonitoring() }
        if case .nowPlaying = content { JarvisMusic.shared.startWatching() }
        windows.append(w)
        while windows.count > Self.maxWindows { close(windows[0], relayout: false) }
        // Same kind as an open window: stack under (or over) that column.
        if w.frame == nil, let g = w.group, let area = NSScreen.main?.visibleFrame {
            let hud = JarvisPanelController.shared.hudFrame
            let column = windows.dropLast().filter { $0.group == g && $0.frame != nil }
            if !column.isEmpty, let spot = Self.stack(size: CGSize(width: content.width, height: content.height),
                                                       column: column.compactMap(\.frame), hud: hud,
                                                       taken: windows.dropLast().compactMap(\.frame), area: area) {
                w.frame = spot.frame
                w.parent = (spot.below ? column.min { $0.frame!.minY < $1.frame!.minY } : column.max { $0.frame!.maxY < $1.frame!.maxY })?.id
            }
        }
        // Find a free spot; if there is none, close the oldest and try again.
        while w.frame == nil {
            if let area = NSScreen.main?.visibleFrame {
                let hud = JarvisPanelController.shared.hudFrame
                let ring = CGPoint(x: hud.midX, y: hud.maxY - 115)
                w.frame = Self.place(size: CGSize(width: content.width, height: content.height), hud: hud, ring: ring,
                                     taken: windows.dropLast().compactMap(\.frame), area: area)
            }
            if w.frame == nil {
                guard windows.count > 1 else {
                    // Screen too small for any free spot: right of the HUD, on screen.
                    let area = NSScreen.main?.visibleFrame ?? .zero
                    let hud = JarvisPanelController.shared.hudFrame
                    w.frame = NSRect(x: min(area.maxX - content.width - 16, hud.maxX + 20), y: hud.midY - content.height / 2,
                                     width: content.width, height: content.height)
                    break
                }
                close(windows[0], relayout: false)
            }
        }
        let p = JarvisSidePanel(window: w)
        w.panel = p
        layout()
        p.appear()
        startTimer()
        JarvisLog.write("stage", "opened \(title) (\(windows.count) open)")
    }

    func close(_ w: JarvisSideWindow, relayout: Bool = true) {
        guard windows.contains(where: { $0.id == w.id }) else { return }
        windows.removeAll { $0.id == w.id }
        // Windows hung under this one now link straight to the ring.
        for o in windows where o.parent == w.id { o.parent = nil }
        if case .live = w.content { ResourceMonitorState.shared.monitor.stopMonitoring() }
        if case .nowPlaying = w.content, !windows.contains(where: { $0.content == .nowPlaying }) { JarvisMusic.shared.stopWatching() }
        if case .web(let u) = w.content, !windows.contains(where: { $0.content == .web(u) }) { JarvisWebPages.shared.release(u) }
        w.panel?.disappear()
        w.panel = nil
        if relayout { layout() }
    }

    /// Closes windows by what the user said: "all", "last"/"that" (the newest), or words from a title or kind
    /// ("chart", "now playing", "drawing", "list"). Returns the titles closed.
    func close(matching spoken: String) -> [String] {
        let q = spoken.lowercased().trimmingCharacters(in: .whitespaces)
        if windows.isEmpty { return [] }
        if q.isEmpty || ["all", "everything", "all windows", "them all", "every window"].contains(q) {
            let titles = windows.map(\.title); closeAll(); return titles
        }
        if ["last", "that", "this", "it", "newest", "latest", "the last one"].contains(q), let w = windows.last {
            close(w); return [w.title]
        }
        let names = windows.map { "\($0.title) \($0.content.kindName)" }
        let hits = JarvisDevDash.match(q, in: names).map { windows[$0] }
        for w in hits { close(w, relayout: false) }
        if !hits.isEmpty { layout() }
        return hits.map(\.title)
    }

    func closeAll() {
        for w in windows { close(w, relayout: false) }
        layout()
    }

    /// The user dragged a window: keep it there.
    func userMoved(_ w: JarvisSideWindow, to f: NSRect) {
        w.frame = f
        if let area = NSScreen.main?.visibleFrame { updateLinks(area: area) }
    }

    /// Positions the HUD (centre when anything is open, top otherwise), the side windows and the confirm window.
    /// The four corners around the HUD, in the order windows fill them.
    /// Moves each window to its arranged spot and redraws the lines.
    func layout() {
        guard let area = NSScreen.main?.visibleFrame else { return }
        for w in windows { if let f = w.frame { w.panel?.move(to: f) } }
        updateLinks(area: area)
    }

    /// The best free spot for a window of `size` around the HUD. Tries positions on circles around the ring and keeps
    /// those on screen and clear of the HUD and other windows. Prefers: close to the HUD, away from the other windows'
    /// directions, near a diagonal, and not a mirror image of another window. Pure, so it is tested.
    nonisolated static func place(size: CGSize, hud: CGRect, ring: CGPoint, taken: [CGRect], area: CGRect) -> CGRect? {
        let bounds = area.insetBy(dx: 16, dy: 16)
        let keepOut = hud.insetBy(dx: -24, dy: -24)
        func angle(of r: CGRect) -> CGFloat { atan2(r.midY - ring.y, r.midX - ring.x) * 180 / .pi }
        func sep(_ a: CGFloat, _ b: CGFloat) -> CGFloat { let d = abs(a - b).truncatingRemainder(dividingBy: 360); return min(d, 360 - d) }
        let others = taken.map(angle)
        var best: (CGRect, CGFloat)?
        let start = max(size.width, size.height) / 2 + 120
        for d in stride(from: start, through: start + 420, by: 30) {
            for deg in stride(from: 0.0, to: 360.0, by: 8.0) {
                let t = CGFloat(deg) * .pi / 180
                let c = CGPoint(x: ring.x + d * cos(t), y: ring.y + d * sin(t) * 0.75)      // a flatter orbit
                let f = CGRect(x: c.x - size.width / 2, y: c.y - size.height / 2, width: size.width, height: size.height)
                guard bounds.contains(f), !f.intersects(keepOut),
                      !taken.contains(where: { $0.insetBy(dx: -18, dy: -18).intersects(f) }) else { continue }
                let a = angle(of: f)
                var score = d                                                   // closer is better
                // Keep out of the column above and below the HUD, so windows sit beside it, not over it.
                let overlapX = min(f.maxX, hud.maxX + 30) - max(f.minX, hud.minX - 30)
                if overlapX > 0 { score += 400 + overlapX * 2 }
                let diag = [45.0, 135.0, -45.0, -135.0].map { sep(a, CGFloat($0)) }.min() ?? 0
                score += diag * 1.2                                             // lean toward diagonals
                for o in others {
                    score += max(0, 80 - sep(a, o)) * 4                         // spread out around the ring
                    if sep(a, 180 - o) < 14 { score += 90 }                     // left/right mirror image
                    if sep(a, -o) < 14 { score += 60 }                          // up/down mirror image
                }
                if others.isEmpty && cos(t) < 0 { score += 25 }                // first window: right side
                if best == nil || score < best!.1 { best = (f, score) }
            }
        }
        return best?.0
    }

    func hudHidden() { links = []; overlay?.orderOut(nil) }

    /// One line per window: out of the ring toward the window, a diagonal, one bend, then straight into the window's
    /// edge that faces the HUD, ending in a dot there.
    private func updateLinks(area: NSRect) {
        let placed = windows.compactMap { w in w.frame.map { (w, $0) } }.filter { $0.1 != .zero }
        guard let ring = JarvisPanelController.shared.ring, !placed.isEmpty else { hudHidden(); return }
        links = placed.map { w, f in
            if let pid = w.parent, let pf = windows.first(where: { $0.id == pid })?.frame {
                return JarvisLink(id: w.id, points: Self.stackLink(from: pf, to: f))
            }
            return JarvisLink(id: w.id, points: Self.linkPath(ring: ring.center, radius: ring.radius, to: f))
        }
        let o = overlay ?? JarvisLinkOverlay()
        overlay = o
        o.cover(area)
    }

    /// A spot directly under the column's lowest window (same edge toward the HUD), or over its highest one.
    /// Nil if neither fits on screen clear of the HUD and other windows. Pure, so it is tested.
    nonisolated static func stack(size: CGSize, column: [CGRect], hud: CGRect, taken: [CGRect], area: CGRect)
        -> (frame: CGRect, below: Bool)? {
        guard let low = column.min(by: { $0.minY < $1.minY }), let high = column.max(by: { $0.maxY < $1.maxY }) else { return nil }
        let bounds = area.insetBy(dx: 16, dy: 16)
        let keepOut = hud.insetBy(dx: -24, dy: -24)
        let gap: CGFloat = 14
        // Keep the edge that faces the HUD in line.
        let rightSide = low.midX >= hud.midX
        let x = rightSide ? low.minX : low.maxX - size.width
        let tries = [(CGRect(x: x, y: low.minY - gap - size.height, width: size.width, height: size.height), true),
                     (CGRect(x: x, y: high.maxY + gap, width: size.width, height: size.height), false)]
        for (f, below) in tries where bounds.contains(f) && !f.intersects(keepOut)
            && !taken.contains(where: { $0.insetBy(dx: -8, dy: -8).intersects(f) }) {
            return (f, below)
        }
        return nil
    }

    /// Short straight line from a window to the one stacked under or over it, near the edge facing the HUD.
    nonisolated static func stackLink(from p: CGRect, to f: CGRect) -> [CGPoint] {
        let x = (p.midX >= f.midX ? min(p.maxX, f.maxX) : max(p.minX, f.minX)) + 28
        let below = f.maxY <= p.minY
        return [CGPoint(x: x, y: below ? p.minY + 2 : p.maxY - 2), CGPoint(x: x, y: below ? f.maxY - 4 : f.minY + 4)]
    }

    /// Always one bend. A window beside the ring: leave the ring 30° toward it, diagonal, bend, straight into the side
    /// edge facing the HUD. A window above or below the ring: leave 60° toward it, diagonal, bend, straight up or down
    /// into the near top or bottom edge.
    nonisolated static func linkPath(ring c: CGPoint, radius: CGFloat, to f: CGRect) -> [CGPoint] {
        let dir: CGFloat = f.midX >= c.x ? 1 : -1
        let up: CGFloat = f.midY >= c.y ? 1 : -1
        let beside = f.minX > c.x + radius * 0.6 || f.maxX < c.x - radius * 0.6
        if beside {
            let a = CGFloat.pi / 6
            let start = CGPoint(x: c.x + dir * radius * cos(a), y: c.y + up * radius * sin(a))
            let edgeX = dir > 0 ? f.minX + 4 : f.maxX - 4
            let endY = min(max(start.y + up * 40, f.minY + 30), f.maxY - 30)
            let run = abs(edgeX - start.x)
            let rise = max(abs(endY - start.y), 24)
            let bend = CGPoint(x: start.x + dir * min(rise, max(run - 30, run * 0.5)), y: endY)
            return [start, bend, CGPoint(x: edgeX, y: endY)]
        }
        let a = CGFloat.pi / 3
        let start = CGPoint(x: c.x + dir * radius * cos(a), y: c.y + up * radius * sin(a))
        let edgeY = up > 0 ? f.minY + 4 : f.maxY - 4
        let endX = min(max(start.x + dir * 40, f.minX + 30), f.maxX - 30)
        let rise = abs(edgeY - start.y)
        let run = max(abs(endX - start.x), 24)
        let bend = CGPoint(x: endX, y: start.y + up * min(run, max(rise - 30, rise * 0.5)))
        return [start, bend, CGPoint(x: endX, y: edgeY)]
    }

    private func startTimer() {
        guard timer == nil else { return }
        timer = Task { [weak self] in
            while let self, !self.windows.isEmpty {
                try? await Task.sleep(for: .seconds(1))
                for w in self.windows where w.hovering { w.lifetime += 1 }
                if let old = self.windows.first(where: { Date().timeIntervalSince($0.opened) > $0.lifetime }) { self.close(old) }
            }
            self?.timer = nil
        }
    }
}

final class JarvisSidePanel: NSPanel {
    private weak var model: JarvisSideWindow?

    @MainActor
    init(window: JarvisSideWindow) {
        model = window
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = true
        let host = JarvisDragHost(rootView: JarvisSideView(w: window))
        host.sizingOptions = []
        contentView = host
    }

    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) {
        Task { @MainActor in if let m = self.model { JarvisStage.shared.close(m) } }
    }

    /// Dragged by the user: it stays where it is dropped, and its line follows.
    override func sendEvent(_ event: NSEvent) {
        let before = frame.origin
        super.sendEvent(event)
        if frame.origin != before, [.leftMouseDown, .leftMouseDragged, .leftMouseUp].contains(event.type), let m = model {
            targetFrame = frame
            JarvisStage.shared.userMoved(m, to: frame)
        }
    }

    func appear() {
        alphaValue = 0
        orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.25; animator().alphaValue = 1 }
    }

    /// Where the window is going (its frame may still be animating there).
    private(set) var targetFrame: NSRect?

    func move(to frame: NSRect) {
        targetFrame = frame
        if isVisible && alphaValue > 0 { setFrame(frame, display: true, animate: true) } else { setFrame(frame, display: false) }
    }

    func disappear() {
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.2; animator().alphaValue = 0 }) { [weak self] in
            self?.orderOut(nil)
        }
    }
}

struct JarvisSideView: View {
    @ObservedObject var w: JarvisSideWindow
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle().fill(CyberFrame.blue).frame(width: 6, height: 6).shadow(color: CyberFrame.blue, radius: 4)
                Text("JARVIS // \(w.title.uppercased())")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced)).tracking(2.5)
                    .foregroundColor(CyberFrame.blue).lineLimit(1)
                Spacer()
                if let text = w.content.copyText {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                        copied = true
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.system(size: 10, weight: .bold))
                            .foregroundColor(.white.opacity(0.6))
                    }
                    .buttonStyle(.plain).pointerStyle(.link).tip(copied ? "Copied" : "Copy")
                }
                Button { JarvisStage.shared.close(w) } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundColor(.white.opacity(0.6))
                }
                .buttonStyle(.plain).pointerStyle(.link).tip("Close (Esc)")
            }
            Rectangle().fill(LinearGradient(colors: [CyberFrame.blue.opacity(0.8), CyberFrame.blue.opacity(0)],
                                            startPoint: .leading, endPoint: .trailing))
                .frame(height: 1)
            switch w.content {
            case .live(let metric):
                JarvisLiveChart(metric: metric)
            case .bars(let bars, let unit):
                JarvisBarChart(bars: bars, unit: unit)
            case .nowPlaying:
                JarvisNowPlayingView()
            case .drawing(let svg):
                JarvisDrawingView(svg: svg)
            case .research(let r):
                JarvisResearchView(r: r)
            case .todos:
                JarvisTodosWindowView()
            case .defaults:
                JarvisDefaultsWindowView()
            case .web(let url):
                JarvisWebView(url: url)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(CyberFrame.blue.opacity(0.3), lineWidth: 1))
            case .list(let lines):
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                            HStack(alignment: .top, spacing: 8) {
                                Text("›").foregroundColor(CyberFrame.blue.opacity(0.8))
                                Text(line).foregroundColor(.white.opacity(0.92)).textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .font(.system(size: 13, design: .monospaced))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(18)
        .background(CyberFrame(tint: CyberFrame.blue))
        .padding(4)
        .environment(\.colorScheme, .dark)
        .onHover { w.hovering = $0 }
    }
}

// MARK: - Charts

/// Last 60 s of one metric, updating every second. Cyan line and fill like the HUD.
struct JarvisLiveChart: View {
    let metric: JarvisMetric
    @ObservedObject private var monitor = ResourceMonitorState.shared.monitor

    /// CPU 0–100 %, memory 0–total, rates up to a bit above the highest value seen.
    private var yTop: Double {
        switch metric {
        case .cpu: return 100
        case .memory: return monitor.currentMetrics?.memoryTotalGB ?? 16
        case .network, .disk:
            let top = monitor.history.map { m -> Double in let (a, b) = metric.values(m); return max(a, b ?? 0) }.max() ?? 0
            return max(1, top * 1.2)
        }
    }

    var body: some View {
        let points = Array(monitor.history.enumerated())
        let blue = CyberFrame.blue
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if let m = monitor.currentMetrics {
                    let (a, b) = metric.values(m)
                    Text("\(JarvisBarFormat.text(a))").font(.system(size: 26, weight: .semibold, design: .monospaced)).foregroundColor(.white)
                    Text(metric == .memory ? "of \(JarvisBarFormat.text(m.memoryTotalGB)) GB" : metric.unit)
                        .font(.system(size: 11, design: .monospaced)).foregroundColor(blue.opacity(0.8))
                    if let b, let n = metric.names.1 {
                        Text("\(n) \(JarvisBarFormat.text(b))").font(.system(size: 11, design: .monospaced)).foregroundColor(.white.opacity(0.6))
                    }
                } else {
                    Text("Reading…").font(.system(size: 13, design: .monospaced)).foregroundColor(.white.opacity(0.6))
                }
                Spacer()
                Text("60 S").font(.system(size: 9, design: .monospaced)).tracking(2).foregroundColor(blue.opacity(0.6))
            }
            Chart {
                ForEach(points, id: \.offset) { i, m in
                    let (a, _) = metric.values(m)
                    AreaMark(x: .value("t", i), y: .value(metric.names.0, a))
                        .foregroundStyle(LinearGradient(colors: [blue.opacity(0.35), blue.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                        .interpolationMethod(.monotone)
                    LineMark(x: .value("t", i), y: .value(metric.names.0, a), series: .value("s", metric.names.0))
                        .foregroundStyle(blue).lineStyle(StrokeStyle(lineWidth: 1.6)).interpolationMethod(.monotone)
                }
                if let second = metric.names.1 {
                    ForEach(points, id: \.offset) { i, m in
                        LineMark(x: .value("t", i), y: .value(second, metric.values(m).1 ?? 0), series: .value("s", second))
                            .foregroundStyle(Color.white.opacity(0.55)).lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                            .interpolationMethod(.monotone)
                    }
                }
            }
            .chartXAxis(.hidden)
            .chartXScale(domain: 0...max(59, points.count - 1))
            .chartYScale(domain: 0...yTop)
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { _ in
                    AxisGridLine().foregroundStyle(blue.opacity(0.15))
                    AxisValueLabel().foregroundStyle(blue.opacity(0.6)).font(.system(size: 9, design: .monospaced))
                }
            }
        }
    }
}

/// Labelled bars from data Jarvis was given (disk per server, counts, sizes).
struct JarvisBarChart: View {
    let bars: [JarvisBar]
    let unit: String

    var body: some View {
        let blue = CyberFrame.blue
        let top = max(bars.map(\.value).max() ?? 1, 0.0001)
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(bars.enumerated()), id: \.offset) { _, b in
                    HStack(spacing: 8) {
                        Text(b.label).font(.system(size: 11, design: .monospaced)).foregroundColor(.white.opacity(0.85))
                            .frame(width: 110, alignment: .leading).lineLimit(1)
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Rectangle().fill(blue.opacity(0.08))
                                Rectangle().fill(LinearGradient(colors: [blue.opacity(0.35), blue.opacity(0.85)], startPoint: .leading, endPoint: .trailing))
                                    .frame(width: max(2, g.size.width * b.value / top))
                                    .shadow(color: blue.opacity(0.6), radius: 3)
                            }
                        }
                        .frame(height: 10)
                        Text("\(JarvisBarFormat.text(b.value)) \(unit)").font(.system(size: 11, design: .monospaced))
                            .foregroundColor(blue).frame(width: 70, alignment: .trailing)
                    }
                }
            }
        }
    }
}

// MARK: - Connector lines

struct JarvisLink: Identifiable, Equatable {
    let id: UUID
    let points: [CGPoint]      // screen coordinates, the last one at the window
}

/// A click-through layer under the windows that draws the lines from the ring to each window.
final class JarvisLinkOverlay: NSPanel {
    @MainActor
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue - 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        let host = NSHostingView(rootView: JarvisLinksView())
        host.sizingOptions = []
        contentView = host
    }

    func cover(_ area: NSRect) {
        if frame != area { setFrame(area, display: true) }
        if !isVisible { orderFrontRegardless() }
    }
}

struct JarvisLinksView: View {
    @ObservedObject private var stage = JarvisStage.shared

    var body: some View {
        GeometryReader { g in
            let origin = NSScreen.main?.visibleFrame.origin ?? .zero
            let h = g.size.height
            // Screen coordinates (y up) → view coordinates (y down).
            let pts = { (l: JarvisLink) in l.points.map { CGPoint(x: $0.x - origin.x, y: h - ($0.y - origin.y)) } }
            let blue = CyberFrame.blue
            ZStack {
                ForEach(stage.links) { link in
                    let p = pts(link)
                    Path { path in path.addLines(p) }
                        .stroke(blue.opacity(0.7), style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
                        .shadow(color: blue.opacity(0.8), radius: 3)
                    if let end = p.last {
                        Circle().fill(blue).frame(width: 7, height: 7).position(end).shadow(color: blue, radius: 4)
                        Circle().stroke(blue.opacity(0.5), lineWidth: 1).frame(width: 13, height: 13).position(end)
                    }
                }
            }
            .animation(.easeInOut(duration: 0.25), value: stage.links)
        }
    }
}
