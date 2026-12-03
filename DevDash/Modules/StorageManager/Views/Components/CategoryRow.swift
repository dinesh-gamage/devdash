//
//  CategoryRow.swift
//  DevDash
//
//  One roomy row per cleanup category in the results list.
//

import SwiftUI

struct CategoryRow: View {
    let category: CleanupCategory
    let itemCount: Int
    let size: Int64
    let selectedCount: Int
    let isOpen: Bool
    let isFocused: Bool
    let toggle: () -> Void
    let open: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: toggle) { TriCheckBox(state: StorageTriState(selected: selectedCount, total: itemCount)) }
                .buttonStyle(.plain).pointerStyle(.link)
                .tip(selectedCount == itemCount ? "Unselect this category" : "Select the whole category")
            Image(systemName: category.icon).foregroundColor(.secondary).frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(category.name).font(.callout.weight(.medium))
                    ChipRow(chips: [safetyChip(category.safetyLevel)])
                }
                Text(category.description).font(.caption).foregroundColor(.secondary).lineLimit(1)
            }
            Spacer(minLength: 12)
            if selectedCount > 0 && selectedCount < itemCount {
                Text("\(selectedCount) selected").font(.caption).foregroundColor(.blue)
            }
            Text("\(itemCount) items").font(.callout).foregroundColor(.secondary)
            Text(verbatim: formatBytes(size)).font(.callout.weight(.semibold)).monospacedDigit()
                .frame(minWidth: 76, alignment: .trailing)
            Image(systemName: "chevron.right").font(.caption).foregroundColor(.secondary)
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .frame(minHeight: 56)
        .background(isOpen ? Color.accentColor.opacity(0.1) : isFocused ? Color.primary.opacity(0.05) : .clear)
        .contentShape(Rectangle())
        .pointerStyle(.link)
        .onTapGesture(perform: open)
    }
}

/// A quiet row for a category with nothing to clean.
struct EmptyCategoryRow: View {
    let category: CleanupCategory
    let note: (String, Color)

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: category.icon).foregroundColor(.secondary).frame(width: 22)
            Text(category.name).font(.callout)
            Spacer(minLength: 12)
            ChipRow(chips: [note])
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 40)
    }
}
