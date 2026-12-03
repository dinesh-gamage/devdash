//
//  StorageManagerDetailView.swift
//  DevDash
//
//  Scan & Cleanup page: summary and tiles on top, then the categories found.
//  Clicking a category opens its items in a right side panel.
//

import SwiftUI
import Combine

struct StorageManagerDetailView: View {
    @ObservedObject var state = StorageManagerState.shared
    @ObservedObject private var fda = FullDiskAccessManager.shared
    @ObservedObject private var settings = StorageScanSettingsManager.shared

    @State private var openCategory: CleanupCategory?
    @State private var focus: Int?
    @State private var confirmClean = false
    @State private var disk: (free: Int64, total: Int64)?

    private var manager: CleanupManager { state.manager }

    private var isScanning: Bool {
        if case .scanning = manager.scanState { return true }
        return false
    }

    /// True once a scan has run (or is running) in this session.
    private var hasScanned: Bool {
        isScanning || state.viewState != .initial || !manager.itemsByCategory.isEmpty
    }

    /// Categories with something to clean, biggest first.
    private var foundCategories: [CleanupCategory] {
        CleanupCategory.allCases
            .filter { !manager.items(for: $0).isEmpty }
            .sorted { size(of: $0) > size(of: $1) }
    }

    private var emptyCategories: [CleanupCategory] {
        CleanupCategory.allCases.filter { manager.items(for: $0).isEmpty }
    }

    private var totalItems: Int { manager.itemsByCategory.values.reduce(0) { $0 + $1.count } }

    var body: some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 24) {
                            summary.fixedSize()
                            Spacer(minLength: 16)
                            HStack(spacing: 10) { tiles }
                        }
                        VStack(alignment: .leading, spacing: 18) {
                            summary
                            FlowLayout(spacing: 10) { tiles }
                        }
                    }
                    if fda.hasChecked && !fda.hasFullDiskAccess { fdaNotice }
                    if case .error(let message) = manager.scanState {
                        Notice("Scan failed: \(message)", color: .red)
                    }
                    if case .scanning(let message, _) = manager.scanState {
                        ScanProgressView(message: message,
                                         currentCategory: manager.currentScanningCategory?.name,
                                         locationInfos: manager.locationScanInfos)
                    }
                    if manager.showingDeletionProgress {
                        DeletionProgressView(
                            items: manager.deletionItems,
                            isRunning: manager.isProcessing,
                            onClose: { manager.showingDeletionProgress = false },
                            onCancel: { manager.cancelDeletion() }
                        )
                    }
                    if hasScanned {
                        results
                    } else {
                        notScanned
                    }
                }
                .padding(.horizontal, 24).padding(.vertical, 20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let category = openCategory {
                Divider()
                CategoryDetailView(category: category, manager: manager,
                                   close: { openCategory = nil },
                                   onCleanUp: { confirmClean = true })
                    .frame(width: 460)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.15), value: openCategory)
        .confirmAlert("Clean Up Selected Items?", isPresented: $confirmClean,
                      message: cleanMessage, word: "delete", action: "Move to Trash") {
            state.performCleanup()
        }
        .toastQueue(state.toastQueue)
        .onAppear(perform: readDisk)
        .onChange(of: manager.isProcessing) { readDisk() }
        .onChange(of: state.lastScanDate) { readDisk() }
        .onChange(of: isScanning) { if isScanning { openCategory = nil; focus = nil } }
    }

    // MARK: Summary and tiles

    private var summary: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "internaldrive").foregroundColor(.blue)
                Text("Scan & Cleanup").font(.title2.weight(.semibold)).lineLimit(1)
            }
            ChipRow(chips: chips)
            Text("Finds caches, logs, build leftovers and old downloads. Cleaned items go to the Trash.")
                .font(.callout).foregroundColor(.secondary).lineLimit(1)
        }
    }

    private var chips: [(String, Color)] {
        var list: [(String, Color)] = []
        if let disk { list.append(("\(formatBytes(disk.free)) free of \(formatBytes(disk.total))", .secondary)) }
        if isScanning {
            list.append(("Scanning", .blue))
        } else if let date = state.lastScanDate {
            list.append(("Scanned " + Self.relative.localizedString(for: date, relativeTo: Date()), .secondary))
        } else {
            list.append(("Not scanned yet", .secondary))
        }
        if manager.totalScannedSize > 0 { list.append((formatBytes(manager.totalScannedSize) + " found", .orange)) }
        if manager.selectedItemsCount > 0 { list.append((formatBytes(manager.selectedItemsSize) + " selected", .blue)) }
        return list
    }

    private static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        return f
    }()

    @ViewBuilder
    private var tiles: some View {
        if isScanning {
            tile("Stop", "stop.circle", tint: .red) { state.stopScan() }
        } else {
            tile(hasScanned ? "Scan Again" : "Scan", hasScanned ? "arrow.clockwise" : "magnifyingglass",
                 disabled: manager.isProcessing) { startScan() }
        }
        tile("Clean Up", "trash", tint: .red,
             disabled: manager.selectedItemsCount == 0 || isScanning || manager.isProcessing) { confirmClean = true }
        tile("Settings", "gearshape") { openSettings() }
    }

    private func tile(_ title: String, _ icon: String, tint: Color? = nil, disabled: Bool = false,
                      _ action: @escaping () -> Void) -> some View {
        ActionTile(title, icon, tint: tint, disabled: disabled, action: action).frame(width: 88)
    }

    private var fdaNotice: some View {
        HStack(spacing: 10) {
            Label("Full Disk Access is off. Some caches and logs can't be scanned.",
                  systemImage: "exclamationmark.triangle.fill")
                .font(.callout.weight(.medium)).foregroundColor(.orange)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 12)
            Button("Open Settings") { fda.openSystemSettings() }
            Button { fda.recheckAccess() } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.borderless).pointerStyle(.link).tip("Check again")
        }
        .controlSize(.regular)
        .padding(10)
        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: States

    private var notScanned: some View {
        VStack(alignment: .leading, spacing: 18) {
            InfoBox {
                HStack(spacing: 12) {
                    Image(systemName: "magnifyingglass").foregroundColor(.secondary).frame(width: 22)
                    Text("No scan yet. Scan to see how much space caches, logs and leftovers take.")
                        .font(.callout).foregroundColor(.secondary)
                    Spacer(minLength: 12)
                    Button { startScan() } label: { Label("Scan", systemImage: "magnifyingglass") }
                        .buttonStyle(.borderedProminent)
                }
                .controlSize(.regular)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .frame(minHeight: 52)
            }
            SafetyInfoBox()
        }
    }

    @ViewBuilder
    private var results: some View {
        let found = foundCategories
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("Found").font(.callout.weight(.semibold))
                Text("\(found.count)").font(.callout).foregroundColor(.secondary)
            }
            InfoBox {
                if found.isEmpty {
                    Text(isScanning ? "Nothing found yet." : "Nothing to clean. Your Mac is tidy.")
                        .font(.callout).foregroundColor(.secondary)
                        .padding(.horizontal, 14).frame(minHeight: 48)
                } else {
                    SelectAllRow(
                        selected: manager.selectedItemsCount,
                        total: totalItems,
                        selectedSize: manager.selectedItemsSize,
                        selectAll: { manager.selectAll() },
                        selectNone: { manager.deselectAll() }
                    )
                    ForEach(Array(found.enumerated()), id: \.element) { i, category in
                        Divider()
                        CategoryRow(
                            category: category,
                            itemCount: manager.items(for: category).count,
                            size: size(of: category),
                            selectedCount: manager.getSelectedItems(in: category).count,
                            isOpen: openCategory == category,
                            isFocused: focus == i,
                            toggle: { toggle(category) },
                            open: { focus = i; openCategory = openCategory == category ? nil : category }
                        )
                    }
                }
            }
            .listKeys(
                move: { focus = stepIndex(focus, by: $0, count: found.count) },
                enter: { if let f = focus, f < found.count { openCategory = found[f] } },
                escape: { openCategory = nil },
                space: { if let f = focus, f < found.count { toggle(found[f]) } }
            )
        }
        if !isScanning && !emptyCategories.isEmpty {
            FoldBox("Nothing found", count: emptyCategories.count, icon: "checkmark.circle") {
                ForEach(emptyCategories) { category in
                    Divider()
                    EmptyCategoryRow(category: category, note: emptyNote(category))
                }
            }
        }
    }

    // MARK: Helpers

    private func size(of category: CleanupCategory) -> Int64 {
        manager.items(for: category).reduce(0) { $0 + $1.size }
    }

    private func toggle(_ category: CleanupCategory) {
        let all = manager.getSelectedItems(in: category).count == manager.items(for: category).count
        manager.toggleCategory(category, selected: !all)
    }

    private func emptyNote(_ category: CleanupCategory) -> (String, Color) {
        if !settings.isCategoryEnabled(category) { return ("Off in settings", .secondary) }
        if category == .trash && settings.settings.deletionMode == .moveToTrash { return ("Skipped", .secondary) }
        return ("Clean", .green)
    }

    private func startScan() {
        openCategory = nil
        focus = nil
        state.startScan()
    }

    private var cleanMessage: String {
        let count = manager.selectedItemsCount
        let groups = CleanupCategory.allCases.filter { !manager.getSelectedItems(in: $0).isEmpty }.count
        var text = "Move \(count) item\(count == 1 ? "" : "s") (\(formatBytes(manager.selectedItemsSize)))"
        text += groups > 1 ? " from \(groups) categories to the Trash?" : " to the Trash?"
        text += " You can put them back from the Trash."
        if settings.settings.deletionMode == .permanentDelete {
            text += " Permanent delete is turned off for now, so they still go to the Trash."
        }
        return text
    }

    private func openSettings() {
        SettingsState.shared.selectedCategory = "StorageScan"
        UserDefaults.standard.set(false, forKey: "layout.showingModuleList")
        UserDefaults.standard.set("settings", forKey: "layout.selectedModuleId")
    }

    private func readDisk() {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        guard let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]),
              let free = values.volumeAvailableCapacityForImportantUsage,
              let total = values.volumeTotalCapacity else { return }
        disk = (free, Int64(total))
    }
}
