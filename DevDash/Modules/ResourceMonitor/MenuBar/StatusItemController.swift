//
//  StatusItemController.swift
//  DevDash
//
//  The menu bar readout (CPU, memory, swap). Click opens the stats panel on the right edge.
//  Runs from launch, before the Touch ID login: these numbers are not secret.
//

import AppKit
import SwiftUI
import Combine
import Carbon.HIToolbox

@MainActor
final class StatusItemController {
    static let shared = StatusItemController()
    static let enabledKey = "menuBar.statsEnabled"
    static let styleKey = "menuBar.style"

    /// What each stat shows next to its icon.
    enum Style: String, CaseIterable { case numbers = "Numbers", charts = "Charts", both = "Both", rings = "Icon in Ring" }
    /// For the settings in the Resource Monitor Overview.
    var currentStyle: Style { style }
    func setStyle(_ s: Style) { style = s }

    private var style: Style {
        get { Style(rawValue: UserDefaults.standard.string(forKey: Self.styleKey) ?? "") ?? .rings }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: Self.styleKey); if monitor.history.last != nil { render() } }
    }

    private var item: NSStatusItem?
    private var panel: StatsPanel?
    private var cancellable: AnyCancellable?
    private var monitor: SystemMetricsMonitor { ResourceMonitorState.shared.monitor }

    /// Shows or hides the item to match the setting (default on).
    func apply() {
        let enabled = UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true
        enabled ? show() : hide()
    }

    private func show() {
        guard item == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        self.item = item
        registerHotKey()
        monitor.startMonitoring()
        cancellable = monitor.$history.receive(on: RunLoop.main).sink { [weak self] h in
            if !h.isEmpty { self?.render() }
        }
    }

    private func hide() {
        cancellable = nil
        panel?.close()
        if let item { NSStatusBar.system.removeStatusItem(item); monitor.stopMonitoring() }
        HotKeys.unregister(id: 1)
        item = nil
    }

    private func render() {
        guard let m = monitor.history.last else { return }
        let font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        let pressure: NSColor = m.memoryPressure >= 4 ? .systemRed : m.memoryPressure >= 2 ? .systemOrange : .labelColor
        let s = NSMutableAttributedString()
        func part(_ symbol: String, _ name: String, _ value: String, _ color: NSColor = .labelColor,
                  chart: KeyPath<SystemMetrics, Double>, max: Double) {
            if s.length > 0 { s.append(NSAttributedString(string: "   ", attributes: [.font: font])) }
            let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular).applying(.init(paletteColors: [color]))
            if style == .rings {
                let inner = NSImage(systemSymbolName: symbol, accessibilityDescription: name)?
                    .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold).applying(.init(paletteColors: [color])))
                let ring = NSTextAttachment()
                ring.image = Self.donut(m[keyPath: chart] / max, color: color, size: 21, line: 2.4, inner: inner)
                ring.bounds = NSRect(x: 0, y: -5, width: 21, height: 21)
                s.append(NSAttributedString(attachment: ring))
                return
            }
            if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: name)?.withSymbolConfiguration(config) {
                let icon = NSTextAttachment()
                icon.image = image
                icon.bounds = NSRect(x: 0, y: -3, width: image.size.width, height: image.size.height)
                s.append(NSAttributedString(attachment: icon))
                s.append(NSAttributedString(string: " ", attributes: [.font: font]))
            }
            if style != .numbers {
                let bars = NSTextAttachment()
                bars.image = Self.donut(m[keyPath: chart] / max, color: color)
                bars.bounds = NSRect(x: 0, y: -4, width: 17, height: 17)
                s.append(NSAttributedString(attachment: bars))
                if style == .both { s.append(NSAttributedString(string: " ", attributes: [.font: font])) }
            }
            if style != .charts {
                s.append(NSAttributedString(string: value, attributes: [.font: font, .foregroundColor: color]))
            }
        }
        part("cpu", "CPU", String(format: "%2.0f%%", m.cpuUsagePercent), chart: \.cpuUsagePercent, max: 100)
        part("memorychip", "Memory", String(format: "%2.0f%%", m.memoryUsagePercent), pressure, chart: \.memoryUsagePercent, max: 100)
        // Swap: hidden when unused (under 50 MB); red above 2 GB. ponytail: fixed 2 GB line, fine for this 32 GB Mac.
        if m.swapUsedGB >= 0.05 {
        part("arrow.left.arrow.right.square", "Swap", String(format: "%.1fG", m.swapUsedGB), m.swapUsedGB > 2 ? .systemRed : .labelColor,
             chart: \.swapUsedGB, max: Swift.max(1, m.swapTotalGB))
        }
        item?.button?.attributedTitle = s
        item?.button?.toolTip = String(format: "CPU %.0f%% · Memory %.0f%% (%.1f of %.0f GB) · Swap %.1f GB",
                                       m.cpuUsagePercent, m.memoryUsagePercent, m.memoryUsedGB, m.memoryTotalGB, m.swapUsedGB)
    }

    /// A ring filled clockwise from the top. `fraction` is 0...1.
    static func donut(_ fraction: Double, color: NSColor, size: CGFloat = 17, line: CGFloat = 3.2, inner: NSImage? = nil) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            if let inner {
                inner.draw(in: NSRect(x: rect.midX - inner.size.width / 2, y: rect.midY - inner.size.height / 2,
                                      width: inner.size.width, height: inner.size.height))
            }
            let c = NSPoint(x: rect.midX, y: rect.midY), r = rect.width / 2 - line / 2
            let track = NSBezierPath()
            track.appendArc(withCenter: c, radius: r, startAngle: 0, endAngle: 360)
            track.lineWidth = line
            NSColor.labelColor.withAlphaComponent(0.22).setStroke()
            track.stroke()
            let f = Swift.min(1, Swift.max(0, fraction))
            guard f > 0.005 else { return true }
            let arc = NSBezierPath()
            arc.appendArc(withCenter: c, radius: r, startAngle: 90, endAngle: 90 - 360 * f, clockwise: true)
            arc.lineWidth = line
            arc.lineCapStyle = .round
            color.setStroke()
            arc.stroke()
            return true
        }
    }

    @objc private func clicked() {
        guard NSApp.currentEvent?.type == .rightMouseUp else { toggle(); return }
        let menu = NSMenu()
        for option in Style.allCases {
            let entry = NSMenuItem(title: "Show \(option.rawValue)", action: #selector(pickStyle(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = option.rawValue
            entry.state = option == style ? .on : .off
            menu.addItem(entry)
        }
        menu.addItem(.separator())
        let open = NSMenuItem(title: "Open Resource Monitor", action: #selector(openFromMenu), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        item?.menu = menu
        item?.button?.performClick(nil)   // shows the menu under the item
        item?.menu = nil                  // so left click opens the panel again
    }

    @objc private func pickStyle(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let s = Style(rawValue: raw) { style = s }
    }

    @objc private func openFromMenu() { openResourceMonitor() }

    // MARK: Global shortcut ⌥Space toggles the panel from any app (see HotKeys).

    private func registerHotKey() {
        HotKeys.register(id: 1, key: kVK_Space, mods: optionKey) { StatusItemController.shared.toggle() }
    }

    func toggle() {
        if let panel, panel.isVisible { panel.slideOut(); return }
        let panel = self.panel ?? StatsPanel { StatsPanelView(onClose: { StatusItemController.shared.panel?.slideOut() }) }
        self.panel = panel
        panel.slideIn(on: item?.button?.window?.screen ?? NSScreen.main)
    }

    func openResourceMonitor() {
        panel?.slideOut()
        HotKeys.open(module: "resource-monitor")
    }
}

/// Borderless panel on the right edge, above other apps, on every Space. Doesn't steal focus from the app you're in.
final class StatsPanel: NSPanel {
    static let width: CGFloat = 360
    private var clickMonitor: Any?
    private let host: NSHostingView<AnyView>
    private let makeContent: () -> AnyView

    /// The view is built on every open and dropped on close, so its timers and disk scans stop with the panel.
    init<V: View>(content: @escaping () -> V) {
        makeContent = { AnyView(content().frame(width: StatsPanel.width)) }
        host = NSHostingView(rootView: AnyView(EmptyView()))
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        host.sizingOptions = []      // the panel sets its own size; long process names must not widen it
        let blur = NSVisualEffectView()
        blur.material = .popover
        blur.state = .active
        blur.wantsLayer = true
        blur.layer?.cornerRadius = 14
        blur.layer?.masksToBounds = true
        host.translatesAutoresizingMaskIntoConstraints = false
        blur.addSubview(host)
        NSLayoutConstraint.activate([host.leadingAnchor.constraint(equalTo: blur.leadingAnchor), host.trailingAnchor.constraint(equalTo: blur.trailingAnchor),
                                     host.topAnchor.constraint(equalTo: blur.topAnchor), host.bottomAnchor.constraint(equalTo: blur.bottomAnchor)])
        contentView = blur
    }

    override var canBecomeKey: Bool { true }       // for Esc

    override func cancelOperation(_ sender: Any?) { slideOut() }

    func slideIn(on screen: NSScreen?) {
        guard let area = screen?.visibleFrame else { return }
        let shown = NSRect(x: area.maxX - Self.width - 8, y: area.minY + 8, width: Self.width, height: area.height - 16)
        setFrame(shown.offsetBy(dx: Self.width + 16, dy: 0), display: false)
        alphaValue = 0
        host.rootView = makeContent()
        makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            animator().setFrame(shown, display: true)
            animator().alphaValue = 1
        }
        // A click anywhere outside DevDash closes it.
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.slideOut()
        }
    }

    func slideOut() {
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
        guard isVisible else { return }
        let hidden = frame.offsetBy(dx: Self.width + 16, dy: 0)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.15
            animator().setFrame(hidden, display: true)
            animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            self?.orderOut(nil)
            self?.host.rootView = AnyView(EmptyView())
        })
    }
}
