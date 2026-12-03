//
//  StorageScanSettingsView.swift
//  DevDash
//
//  Created by Dinesh Gamage on 2026-02-24.
//

import SwiftUI
import AppKit

struct StorageScanSettingsView: View {
    @ObservedObject var settingsManager = StorageScanSettingsManager.shared
    @State private var newIgnorePattern = ""
    @State private var errorMessage: String?
    @State private var confirmReset = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 24) {
                        header.fixedSize()
                        Spacer(minLength: 16)
                        resetTile
                    }
                    VStack(alignment: .leading, spacing: 18) {
                        header
                        resetTile
                    }
                }
                scanLocationsSection
                scanCategoriesSection
                ignorePatternsSection
                cleanupBehaviorSection
            }
            .padding(.horizontal, 24).padding(.vertical, 20)
            .frame(maxWidth: 820, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(NSColor.windowBackgroundColor))
        .alert("Can't Add Folder", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
        .confirmAlert("Reset Scan Settings?", isPresented: $confirmReset,
                      message: "Folders, categories, ignore patterns and cleanup behaviour go back to the defaults. Your custom folders are removed from the list.",
                      word: "reset", action: "Reset") {
            settingsManager.reset()
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "internaldrive").foregroundColor(.blue)
                Text("Storage Scan").font(.title2.weight(.semibold))
            }
            ChipRow(chips: [
                ("\(enabledFolderCount) folders", .secondary),
                ("\(enabledCategoryCount) of \(CleanupCategory.allCases.count) categories", .secondary),
                ("\(settingsManager.settings.ignorePatterns.count) ignored", .secondary),
            ])
            Text("Choose where to scan, what to look for and what to skip.")
                .font(.callout).foregroundColor(.secondary)
        }
    }

    private var resetTile: some View {
        ActionTile("Reset", "arrow.counterclockwise") { confirmReset = true }.frame(width: 88)
    }

    private var enabledFolderCount: Int {
        settingsManager.settings.scanLocations.filter(\.isEnabled).count + settingsManager.settings.customPaths.count
    }

    private var enabledCategoryCount: Int {
        CleanupCategory.allCases.filter { settingsManager.isCategoryEnabled($0) }.count
    }

    // MARK: - Section 1: Scan Locations

    private var scanLocationsSection: some View {
        section("Folders", note: "Large & Old Files and the cache search look in these folders.") {
            InfoBox {
                ForEach(Array(settingsManager.settings.scanLocations.enumerated()), id: \.element.id) { i, location in
                    if i > 0 { Divider().padding(.leading, 44) }
                    CheckRow(on: location.isEnabled, toggle: { settingsManager.toggleLocation(id: location.id) }) {
                        Text(location.name).font(.callout)
                        Spacer(minLength: 12)
                        Text(shortPath(location.path)).font(.callout).foregroundColor(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                }
            }
            if !settingsManager.settings.customPaths.isEmpty {
                InfoBox {
                    ForEach(Array(settingsManager.settings.customPaths.enumerated()), id: \.element) { i, path in
                        if i > 0 { Divider().padding(.leading, 44) }
                        HStack(spacing: 10) {
                            Image(systemName: "folder").foregroundColor(.secondary).frame(width: 20)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(URL(fileURLWithPath: path).lastPathComponent).font(.callout)
                                Text(shortPath(path)).font(.caption).foregroundColor(.secondary)
                                    .lineLimit(1).truncationMode(.middle)
                            }
                            Spacer(minLength: 12)
                            RemoveRowButton(help: "Remove folder") { settingsManager.removeCustomLocation(path: path) }
                        }
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .frame(minHeight: 48)
                    }
                }
            }
            Button { selectCustomPath() } label: { Label("Add Folder", systemImage: "plus") }
                .buttonStyle(.bordered)
        }
    }

    // MARK: - Section 2: Scan Categories

    private var scanCategoriesSection: some View {
        section("What to Scan", note: "Turn off the kinds of files you never want to see in the results.") {
            InfoBox {
                ForEach(Array(CleanupCategory.allCases.enumerated()), id: \.element) { i, category in
                    if i > 0 { Divider().padding(.leading, 44) }
                    CheckRow(on: settingsManager.isCategoryEnabled(category),
                             toggle: { settingsManager.toggleCategory(category) }) {
                        Image(systemName: category.icon).foregroundColor(.secondary).frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(category.name).font(.callout)
                            Text(category.description).font(.caption).foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Section 3: Ignore Patterns

    private var ignorePatternsSection: some View {
        section("Ignore Patterns", note: "Files and folders that match are skipped. Examples: node_modules, .git, *.log") {
            if !settingsManager.settings.ignorePatterns.isEmpty {
                InfoBox {
                    ForEach(Array(settingsManager.settings.ignorePatterns.enumerated()), id: \.element) { i, pattern in
                        if i > 0 { Divider().padding(.leading, 14) }
                        HStack(spacing: 10) {
                            Text(pattern).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                            Spacer(minLength: 12)
                            RemoveRowButton(help: "Remove pattern") { settingsManager.removeIgnorePattern(pattern) }
                        }
                        .padding(.horizontal, 14).padding(.vertical, 4)
                        .frame(minHeight: 44)
                    }
                }
            }
            HStack(spacing: 10) {
                InputField("Pattern, for example build or *.tmp", text: $newIgnorePattern, mono: true)
                    .onSubmit(addPattern)
                    .frame(maxWidth: 360)
                Button(action: addPattern) { Label("Add Pattern", systemImage: "plus") }
                    .buttonStyle(.bordered)
                    .disabled(newIgnorePattern.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private func addPattern() {
        let pattern = newIgnorePattern.trimmingCharacters(in: .whitespaces)
        guard !pattern.isEmpty else { return }
        settingsManager.addIgnorePattern(pattern)
        newIgnorePattern = ""
    }

    // MARK: - Section 4: Cleanup Behavior

    private var cleanupBehaviorSection: some View {
        section("Cleanup", note: "What happens to the items you clean up.") {
            InfoBox {
                ForEach(Array(DeletionMode.allCases.enumerated()), id: \.element) { i, mode in
                    if i > 0 { Divider().padding(.leading, 44) }
                    let on = settingsManager.settings.deletionMode == mode
                    HStack(spacing: 10) {
                        Image(systemName: on ? "largecircle.fill.circle" : "circle")
                            .foregroundColor(on ? .accentColor : .secondary).frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(mode.displayName).font(.callout.weight(on ? .medium : .regular))
                            Text(mode == .permanentDelete ? "Files can't be recovered" : "Files can be recovered from the Trash")
                                .font(.caption).foregroundColor(.secondary)
                        }
                        Spacer(minLength: 12)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 6)
                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                    .contentShape(Rectangle())
                    .pointerStyle(.link)
                    .onTapGesture { settingsManager.setDeletionMode(mode) }
                }
            }
            if settingsManager.settings.deletionMode == .permanentDelete {
                Notice("Permanent delete is turned off for now. Cleaned items still go to the Trash.",
                       color: .orange, icon: "info.circle.fill")
            }
        }
    }

    // MARK: - Helpers

    private func section<Content: View>(_ title: String, note: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.semibold))
                Text(note).font(.caption).foregroundColor(.secondary)
            }
            content()
        }
    }

    private func selectCustomPath() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Select a folder to scan (system folders are not allowed)"
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser

        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try settingsManager.addCustomLocation(path: url.path)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
