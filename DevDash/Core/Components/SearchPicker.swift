//
//  SearchPicker.swift
//  DevDash
//
//  The searchable picker used for every list that can grow (databases, profiles, credentials,
//  instances, scripts, services). Same look and keys as the branch picker in Repositories:
//  a field that opens a popover with group tabs and counts, search, Up/Down, Return picks, Esc closes.
//

import SwiftUI

struct PickItem<ID: Hashable>: Identifiable {
    let id: ID
    let title: String
    var detail: String? = nil
    /// Items with a group get a tab per group; items without one (e.g. "None") stay on top.
    var group: String? = nil
}

struct SearchPicker<ID: Hashable>: View {
    let items: [PickItem<ID>]
    @Binding var selection: ID
    var placeholder = "Choose"
    var icon: String? = nil
    var mono = false
    var minWidth: CGFloat = 240
    @State private var open = false

    private var current: PickItem<ID>? { items.first { $0.id == selection } }

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 8) {
                if let icon { Image(systemName: icon).foregroundColor(.secondary) }
                Text(current?.title ?? placeholder)
                    .font(mono ? .system(.callout, design: .monospaced) : .callout)
                    .foregroundColor(current == nil ? .secondary : .primary)
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundColor(.secondary)
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .frame(minWidth: minWidth, alignment: .leading)
            .background(Color(NSColor.textBackgroundColor).opacity(0.6), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(open ? Color.accentColor : Color.primary.opacity(0.18), lineWidth: open ? 1.5 : 1))
            .contentShape(Rectangle())
            .pointerStyle(.link)
        }
        .buttonStyle(.plain)
        .fixedSize()
        .popover(isPresented: $open, arrowEdge: .bottom) {
            SearchPickerList(items: items, selection: $selection, mono: mono) { open = false }
        }
    }
}

struct SearchPickerList<ID: Hashable>: View {
    let items: [PickItem<ID>]
    @Binding var selection: ID
    var mono = false
    let close: () -> Void
    @State private var search = ""
    @State private var scope = "All"
    @State private var cursor = 0

    private var groupNames: [String] {
        var seen: [String] = []
        for i in items { if let g = i.group, !seen.contains(g) { seen.append(g) } }
        return seen
    }
    private var showTabs: Bool { groupNames.count > 1 }
    private func matches(_ i: PickItem<ID>) -> Bool {
        search.isEmpty || i.title.localizedCaseInsensitiveContains(search)
            || (i.detail ?? "").localizedCaseInsensitiveContains(search)
            || (i.group ?? "").localizedCaseInsensitiveContains(search)
    }
    private func inScope(_ i: PickItem<ID>, _ sc: String) -> Bool { sc == "All" || i.group == sc }
    private func count(_ sc: String) -> Int { items.filter { $0.group != nil && matches($0) && inScope($0, sc) }.count }

    /// Ungrouped items first (only in All), then each group in order.
    private var sections: [(String?, [PickItem<ID>])] {
        var out: [(String?, [PickItem<ID>])] = []
        let loose = items.filter { $0.group == nil && matches($0) }
        if scope == "All" && !loose.isEmpty { out.append((nil, loose)) }
        for g in groupNames where scope == "All" || scope == g {
            let list = items.filter { $0.group == g && matches($0) }
            if !list.isEmpty { out.append((g, list)) }
        }
        return out
    }
    private var flat: [PickItem<ID>] { sections.flatMap(\.1) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                if showTabs {
                    Picker("", selection: $scope) {
                        ForEach(["All"] + groupNames, id: \.self) { sc in Text("\(sc)  \(count(sc))").tag(sc) }
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                SearchBox(text: $search, prompt: "Search", autoFocus: true,
                          onMove: { cursor = stepIndex(cursor, by: $0, count: flat.count) ?? 0 },
                          onSubmit: pickCursor,
                          onEscape: close)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2, pinnedViews: [.sectionHeaders]) {
                        ForEach(Array(sections.enumerated()), id: \.offset) { _, sec in
                            Section {
                                ForEach(Array(sec.1.enumerated()), id: \.offset) { _, item in itemRow(item).id(item.id) }
                            } header: {
                                if let title = sec.0, scope == "All", showTabs {
                                    Text(title).font(.caption.weight(.semibold)).foregroundColor(.secondary)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.top, 10).padding(.bottom, 4).padding(.horizontal, 8)
                                        .background(Color(NSColor.windowBackgroundColor))
                                }
                            }
                        }
                        if flat.isEmpty { Text("Nothing matches").foregroundColor(.secondary).padding(10) }
                    }
                }
                .onChange(of: cursor) { _, c in if flat.indices.contains(c) { proxy.scrollTo(flat[c].id) } }
            }
            .frame(height: min(380, max(120, CGFloat(items.count) * 38 + 20)))
        }
        .padding(14)
        .frame(width: showTabs ? 560 : 440)
        .onAppear {
            if let cur = items.first(where: { $0.id == selection }) {
                if showTabs, let g = cur.group { scope = g }
                cursor = flat.firstIndex { $0.id == cur.id } ?? 0
            }
        }
        .onChange(of: search) { _, _ in cursor = 0 }
        .onChange(of: scope) { _, _ in cursor = 0 }
    }

    private func itemRow(_ item: PickItem<ID>) -> some View {
        let isCursor = flat.indices.contains(cursor) && flat[cursor].id == item.id
        return HStack(spacing: 8) {
            Image(systemName: "checkmark").font(.caption.weight(.semibold)).foregroundColor(.accentColor)
                .opacity(item.id == selection ? 1 : 0).frame(width: 14)
            Text(item.title).font(mono ? .system(.callout, design: .monospaced) : .callout)
                .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            if let d = item.detail { Text(d).font(.caption).foregroundColor(.secondary).lineLimit(1) }
        }
        .padding(.vertical, 8).padding(.horizontal, 8)
        .background(isCursor ? Color.accentColor.opacity(0.22) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onHover { if $0, let i = flat.firstIndex(where: { $0.id == item.id }) { cursor = i } }
        .pointerStyle(.link).onTapGesture { pick(item) }
    }

    private func pick(_ item: PickItem<ID>) {
        selection = item.id
        close()
    }

    private func pickCursor() {
        guard flat.indices.contains(cursor) else { return }
        pick(flat[cursor])
    }
}
