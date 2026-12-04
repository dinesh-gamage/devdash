//
//  ComboField.swift
//  DevDash
//
//  A combo box in the app's field style: type freely, or pick from a list that opens under the field.
//  Typing filters the list. Up and down move, Return picks, Esc closes. The chevron shows every option.
//

import SwiftUI

struct ComboItem: Hashable {
    let title: String
    var icon: String? = nil
}

struct ComboSection: Hashable {
    let title: String
    let items: [ComboItem]
}

struct ComboField: View {
    let placeholder: String
    @Binding var text: String
    let sections: [ComboSection]
    var onPick: (ComboItem) -> Void = { _ in }
    /// Tells the parent the list is open, so it can raise its row above the rows under it.
    var onOpenChange: (Bool) -> Void = { _ in }

    @FocusState private var focused: Bool
    @State private var open = false
    @State private var showAll = false
    @State private var highlight = 0
    @State private var picking = false

    private static let rowHeight: CGFloat = 28
    private static let headerHeight: CGFloat = 24

    private var shown: [ComboSection] {
        let q = text.trimmingCharacters(in: .whitespaces).lowercased()
        let all = sections.filter { !$0.items.isEmpty }
        guard !showAll, !q.isEmpty else { return all }
        return all.map { s in
            ComboSection(title: s.title, items: s.items.filter { $0.title.lowercased().contains(q) && $0.title.lowercased() != q })
        }.filter { !$0.items.isEmpty }
    }

    private var flat: [ComboItem] { shown.flatMap(\.items) }

    var body: some View {
        HStack(spacing: 6) {
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .focused($focused)
                .onChange(of: text) { _, _ in
                    if picking { picking = false; return }
                    if focused { showAll = false; highlight = 0; setOpen(true) }
                }
                .onKeyPress(.downArrow) {
                    if !open { showAll = true; setOpen(true); return .handled }
                    highlight = min(highlight + 1, max(0, flat.count - 1)); return .handled
                }
                .onKeyPress(.upArrow) {
                    guard open else { return .ignored }
                    highlight = max(highlight - 1, 0); return .handled
                }
                .onKeyPress(.return) {
                    guard open, flat.indices.contains(highlight) else { return .ignored }
                    pick(flat[highlight]); return .handled
                }
                .onKeyPress(.escape) {
                    guard open else { return .ignored }
                    setOpen(false); return .handled
                }
            Button {
                showAll = true; highlight = 0; setOpen(!open); focused = true
            } label: {
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)
                    .rotationEffect(.degrees(open ? 180 : 0))
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .tip("Show suggestions")
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .frame(minHeight: 38)
        .background(Color(NSColor.textBackgroundColor).opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8)
            .stroke(focused || open ? Color.accentColor : Color.primary.opacity(0.18), lineWidth: focused || open ? 1.5 : 1))
        .contentShape(Rectangle())
        .onTapGesture { focused = true }
        .overlay(alignment: .bottom) {
            if open && !flat.isEmpty {
                list.alignmentGuide(.bottom) { d in d[.top] - 4 }
            }
        }
        .zIndex(open ? 10 : 0)
        .onChange(of: focused) { _, f in
            // Wait a moment, so a click on the list lands before it closes.
            if !f { Task { try? await Task.sleep(for: .milliseconds(200)); if !focused { setOpen(false) } } }
        }
    }

    private var list: some View {
        let sections = shown
        let height = sections.reduce(CGFloat(8)) { $0 + Self.headerHeight + CGFloat($1.items.count) * Self.rowHeight }
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(sections, id: \.title) { s in
                    Text(s.title.uppercased())
                        .font(.caption2.weight(.semibold)).tracking(0.6)
                        .foregroundColor(.secondary)
                        .frame(height: Self.headerHeight, alignment: .bottomLeading)
                        .padding(.horizontal, 10)
                    ForEach(s.items, id: \.self) { item in row(item) }
                }
            }
            .padding(.vertical, 4)
        }
        .frame(height: min(height, 280))
        .background(Color(NSColor.windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.15)))
        .shadow(color: .black.opacity(0.35), radius: 12, y: 6)
    }

    private func row(_ item: ComboItem) -> some View {
        let on = flat.firstIndex(of: item) == highlight
        return Button { pick(item) } label: {
            HStack(spacing: 8) {
                if let icon = item.icon {
                    Image(systemName: icon).font(.caption).foregroundColor(.secondary).frame(width: 14)
                }
                Text(item.title)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: Self.rowHeight)
            .background(on ? Color.accentColor.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 5))
            .padding(.horizontal, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { if $0, let i = flat.firstIndex(of: item) { highlight = i } }
    }

    private func pick(_ item: ComboItem) {
        picking = text != item.title
        text = item.title
        onPick(item)
        setOpen(false)
    }

    private func setOpen(_ v: Bool) {
        guard open != v else { return }
        open = v
        onOpenChange(v)
    }
}
