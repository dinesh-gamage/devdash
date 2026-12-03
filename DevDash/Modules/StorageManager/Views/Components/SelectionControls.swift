//
//  SelectionControls.swift
//  DevDash
//
//  Tri-state check box and shared helpers for the Storage Manager lists.
//

import SwiftUI

/// Selection state of a group: none, some or all of its items.
enum StorageTriState {
    case off, some, all

    init(selected: Int, total: Int) {
        if total == 0 || selected == 0 { self = .off }
        else if selected >= total { self = .all }
        else { self = .some }
    }
}

/// CheckBox that can also show "some selected" (a minus).
struct TriCheckBox: View {
    let state: StorageTriState
    var size: CGFloat = 20

    var body: some View {
        if state == .some {
            ZStack {
                RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).fill(Color.accentColor)
                Image(systemName: "minus")
                    .font(.system(size: size * 0.55, weight: .bold))
                    .foregroundColor(.white)
            }
            .frame(width: size, height: size)
        } else {
            CheckBox(on: state == .all, size: size)
        }
    }
}

/// Header row over a list: one tri-state box that selects all or nothing, a count line and a "Select None" link.
struct SelectAllRow: View {
    let selected: Int
    let total: Int
    let selectedSize: Int64
    var allLabel = "Select all"
    let selectAll: () -> Void
    let selectNone: () -> Void
    /// Shown as a small red button once something is selected.
    var cleanUp: (() -> Void)? = nil

    private var state: StorageTriState { StorageTriState(selected: selected, total: total) }

    var body: some View {
        HStack(spacing: 10) {
            TriCheckBox(state: state)
            if selected == 0 {
                Text(allLabel).font(.callout.weight(.medium))
                Text("\(total) items").font(.callout).foregroundColor(.secondary)
            } else {
                Text("\(selected) of \(total) selected").font(.callout.weight(.medium))
                Text(verbatim: "· " + formatBytes(selectedSize)).font(.callout).foregroundColor(.secondary)
            }
            Spacer(minLength: 12)
            if selected > 0 {
                Button("Select None", action: selectNone).buttonStyle(.link).pointerStyle(.link)
                if let cleanUp {
                    Button(role: .destructive, action: cleanUp) { Label("Clean Up", systemImage: "trash") }
                        .buttonStyle(.bordered).tint(.red).controlSize(.regular)
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
        .pointerStyle(.link)
        .onTapGesture { state == .all ? selectNone() : selectAll() }
        .disabled(total == 0)
    }
}

/// How the safety rules rate a category, as a chip.
func safetyChip(_ level: SafetyLevel) -> (String, Color) {
    switch level {
    case .safe: return ("Safe to clean", .green)
    case .caution: return ("Review first", .orange)
    case .userData: return ("Your files", .blue)
    case .disabled: return ("Off", .secondary)
    }
}

func formatBytes(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

/// "~/Library/Caches/..." instead of the full home path.
func shortPath(_ path: String) -> String {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
}
