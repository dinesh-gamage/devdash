//
//  InstantTip.swift
//  DevDash
//
//  Tooltips that show at once on hover (the system .help waits about a second). The label is drawn in a
//  small borderless child window under the view, so scroll views and clipping never hide it.
//  Use `.tip("Label")` on icon buttons.
//

import SwiftUI
import AppKit

extension View {
    func tip(_ text: String?) -> some View { modifier(InstantTip(text: text ?? "")) }
}

private final class TipAnchorRef { weak var view: NSView? }

private struct TipAnchor: NSViewRepresentable {
    let ref: TipAnchorRef
    func makeNSView(context: Context) -> NSView { let v = NSView(); ref.view = v; return v }
    func updateNSView(_ v: NSView, context: Context) { ref.view = v }
}

private struct InstantTip: ViewModifier {
    let text: String
    @State private var ref = TipAnchorRef()

    func body(content: Content) -> some View {
        content
            .background(TipAnchor(ref: ref))
            .onHover { inside in
                if inside, !text.isEmpty, let v = ref.view { TipWindow.shared.show(text, under: v, owner: ObjectIdentifier(ref)) }
                else { TipWindow.shared.hide(owner: ObjectIdentifier(ref)) }
            }
            .onDisappear { TipWindow.shared.hide(owner: ObjectIdentifier(ref)) }
            .simultaneousGesture(TapGesture().onEnded { TipWindow.shared.hide(owner: ObjectIdentifier(ref)) })
    }
}

@MainActor
final class TipWindow {
    static let shared = TipWindow()
    private let panel: NSPanel
    private let host = NSHostingView(rootView: TipLabel(text: ""))
    private var owner: ObjectIdentifier?

    private init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.contentView = host
    }

    func show(_ text: String, under view: NSView, owner: ObjectIdentifier) {
        guard let win = view.window else { return }
        self.owner = owner
        host.rootView = TipLabel(text: text)
        let size = host.fittingSize
        let r = win.convertToScreen(view.convert(view.bounds, to: nil))
        var origin = NSPoint(x: r.midX - size.width / 2, y: r.minY - size.height - 6)
        if let screen = win.screen?.visibleFrame {
            if origin.y < screen.minY { origin.y = r.maxY + 6 }
            origin.x = min(max(origin.x, screen.minX + 4), screen.maxX - size.width - 4)
        }
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        if panel.parent !== win { panel.parent?.removeChildWindow(panel); win.addChildWindow(panel, ordered: .above) }
        panel.orderFront(nil)
    }

    func hide(owner: ObjectIdentifier) {
        guard self.owner == owner else { return }
        self.owner = nil
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }
}

private struct TipLabel: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.callout.weight(.medium))
            .foregroundColor(.primary)
            .fixedSize()
            .padding(.horizontal, 9).padding(.vertical, 5)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.12)))
            .padding(2)
    }
}
