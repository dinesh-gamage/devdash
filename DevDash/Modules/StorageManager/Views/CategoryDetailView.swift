//
//  CategoryDetailView.swift
//  DevDash
//
//  Right side panel with the items of one category: search, sort, select and clean up.
//

import SwiftUI
import AppKit

struct CategoryDetailView: View {
    let category: CleanupCategory
    @ObservedObject var manager: CleanupManager
    let close: () -> Void
    let onCleanUp: () -> Void

    enum Sort: String, CaseIterable { case size = "Size", name = "Name" }

    @State private var search = ""
    @State private var sort: Sort = .size
    @State private var focus: Int?

    private var allItems: [CleanupItem] { manager.items(for: category) }

    private func visibleItems() -> [CleanupItem] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        let matched = q.isEmpty ? allItems : allItems.filter {
            $0.name.lowercased().contains(q) || $0.path.path.lowercased().contains(q)
        }
        switch sort {
        case .size: return matched.sorted { $0.size > $1.size }
        case .name: return matched.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    var body: some View {
        let items = visibleItems()
        let all = allItems
        let selectedHere = all.filter { manager.selectedItemIds.contains($0.id) }
        let selectedVisible = items.filter { manager.selectedItemIds.contains($0.id) }
        let selectedSize = selectedVisible.reduce(0) { $0 + $1.size }

        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            VStack(alignment: .leading, spacing: 14) {
                ChipRow(chips: [
                    ("\(all.count) items", .secondary),
                    (formatBytes(all.reduce(0) { $0 + $1.size }), .secondary),
                    selectedHere.isEmpty ? nil : ("\(selectedHere.count) selected", .blue),
                    safetyChip(category.safetyLevel),
                ].compactMap { $0 })
                HStack(spacing: 10) {
                    SearchBox(text: $search, prompt: "Search names and paths", shortcut: true,
                              onMove: { move($0, count: items.count) },
                              onSubmit: { toggleFocused(items) },
                              onEscape: close)
                    Picker(selection: $sort) {
                        ForEach(Sort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    } label: { EmptyView() }
                    .labelsHidden().pickerStyle(.segmented).fixedSize()
                    .tip("Sort by")
                }
                InfoBox {
                    SelectAllRow(
                        selected: selectedVisible.count,
                        total: items.count,
                        selectedSize: selectedSize,
                        allLabel: search.isEmpty ? "Select all" : "Select all matches",
                        selectAll: { manager.selectedItemIds.formUnion(items.map(\.id)) },
                        selectNone: { manager.selectedItemIds.subtract(items.map(\.id)) }
                    )
                }
            }
            .padding(.horizontal, 22).padding(.vertical, 16)
            Divider()
            list(items)
            Divider()
            footer(selectedCount: manager.selectedItemsCount, selectedSize: manager.selectedItemsSize)
        }
        .background(Color(NSColor.windowBackgroundColor).opacity(0.4))
        .onChange(of: search) { focus = nil }
        .onChange(of: sort) { focus = nil }
        .onChange(of: category) { search = ""; focus = nil }
    }

    // MARK: Parts

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: category.icon)
                .font(.title3).foregroundColor(.blue)
                .frame(width: 38, height: 38)
                .background(Color.blue.opacity(0.15), in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 2) {
                Text(category.name).font(.headline)
                Text(category.description).font(.caption).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Button(action: close) { Image(systemName: "xmark") }.buttonStyle(.borderless).tip("Close")
        }
        .padding(.horizontal, 22).padding(.vertical, 18)
    }

    @ViewBuilder
    private func list(_ items: [CleanupItem]) -> some View {
        if items.isEmpty {
            Text(allItems.isEmpty ? "Nothing left in this category." : "No items match the search.")
                .font(.callout).foregroundColor(.secondary)
                .padding(.horizontal, 22).padding(.vertical, 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                            if i > 0 { Divider().padding(.leading, 54) }
                            itemRow(item, focused: focus == i).id(item.id)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .listKeys(move: { move($0, count: items.count) },
                          escape: close,
                          space: { toggleFocused(items) })
                .onChange(of: focus) {
                    if let f = focus, f < items.count { proxy.scrollTo(items[f].id) }
                }
            }
        }
    }

    private func itemRow(_ item: CleanupItem, focused: Bool) -> some View {
        let on = manager.isItemSelected(id: item.id)
        return HStack(spacing: 12) {
            CheckBox(on: on)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(.callout).lineLimit(1).truncationMode(.middle)
                Text(shortPath(item.path.deletingLastPathComponent().path))
                    .font(.caption).foregroundColor(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(verbatim: item.formattedSize).font(.callout).monospacedDigit()
                if let date = item.modifiedDate {
                    RelativeTimeText(date: date).font(.caption).foregroundColor(.secondary)
                }
            }
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([item.path])
            } label: { Image(systemName: "folder") }
                .buttonStyle(.plain).foregroundColor(.secondary).pointerStyle(.link).tip("Show in Finder")
        }
        .padding(.horizontal, 22).padding(.vertical, 6)
        .frame(minHeight: 46)
        .background(focused ? Color.primary.opacity(0.06) : .clear)
        .contentShape(Rectangle())
        .pointerStyle(.link)
        .onTapGesture { manager.selectedItemIds.formSymmetricDifference([item.id]) }
    }

    private func footer(selectedCount: Int, selectedSize: Int64) -> some View {
        HStack(spacing: 12) {
            if selectedCount == 0 {
                Text("Nothing selected").font(.callout).foregroundColor(.secondary)
            } else {
                Text("\(selectedCount) selected in all categories").font(.callout)
                Text(verbatim: formatBytes(selectedSize)).font(.callout.weight(.semibold))
            }
            Spacer(minLength: 12)
            Button(role: .destructive, action: onCleanUp) { Label("Clean Up", systemImage: "trash") }
                .buttonStyle(.borderedProminent).tint(.red)
                .disabled(selectedCount == 0 || manager.isProcessing)
        }
        .padding(.horizontal, 22).padding(.vertical, 14)
    }

    // MARK: Keys

    private func move(_ by: Int, count: Int) {
        focus = stepIndex(focus, by: by, count: count)
    }

    private func toggleFocused(_ items: [CleanupItem]) {
        guard let f = focus, f < items.count else { return }
        manager.selectedItemIds.formSymmetricDifference([items[f].id])
    }
}
