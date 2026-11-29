//
//  DBBrowserView.swift
//  DevDash
//
//  One connection: the object tree on the left; query tabs (editor, results, footer) on the right.
//

import SwiftUI

struct DBBrowserView: View {
    @ObservedObject var model: DBBrowserModel
    @AppStorage("dbExplorer.treeWidth") private var treeWidth = 280.0

    var body: some View {
        HStack(spacing: 0) {
            DBTreeView(model: model)
                .frame(width: treeWidth)
            DragDivider(axis: .vertical, value: $treeWidth, range: 200...700)
            VStack(spacing: 0) {
                DBTabBar(model: model)
                Divider()
                if let tab = model.selectedTab {
                    DBQueryTabView(model: model, tab: tab).id(tab.id)
                } else {
                    Spacer()
                }
            }
            .frame(minWidth: 400)
        }
        .task { if model.databases.isEmpty { await model.load() } }
        .alert("Run a statement that changes data?", isPresented: Binding(get: { model.pendingRun != nil }, set: { if !$0 { model.pendingRun = nil } })) {
            Button("Cancel", role: .cancel) {}
            Button("Run", role: .destructive) { if let tab = model.pendingRun { model.run(tab, confirmed: true) } }
        } message: {
            Text("This SQL contains INSERT, UPDATE, DELETE, DROP, ALTER, TRUNCATE, CREATE or EXEC, and runs against \(model.pendingRun?.database ?? "") on \(model.connection.address).")
        }
        .alert("Save Query", isPresented: Binding(get: { model.savingTab != nil }, set: { if !$0 { model.savingTab = nil } })) {
            SaveNameField(model: model)
        } message: {
            Text("Saved as a .sql file in DevDash's Queries folder.")
        }
        .alert(model.notice ?? "", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) {
            Button("OK", role: .cancel) {}
        }
        .sheet(isPresented: $model.showingQuickOpen) { DBQuickOpen(model: model) }
    }
}

/// The name field and buttons of the Save alert.
private struct SaveNameField: View {
    @ObservedObject var model: DBBrowserModel
    @State private var name = ""

    var body: some View {
        TextField("Name", text: $name)
        Button("Cancel", role: .cancel) {}
        Button("Save") { if let tab = model.savingTab { model.save(tab, as: name) } }
    }
}

// MARK: - Tab bar

struct DBTabBar: View {
    @ObservedObject var model: DBBrowserModel

    var body: some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(model.tabs) { tab in
                        DBTabButton(tab: tab, selected: tab.id == model.selectedTabID,
                                    select: { model.selectedTabID = tab.id }, close: { model.close(tab) })
                    }
                }
                .padding(.horizontal, 6)
            }
            Button { model.newTab() } label: { ShortcutLabel("New", icon: "plus", keys: "⌘T") }
                .buttonStyle(.borderless)
                .keyboardShortcut("t", modifiers: .command)
                .help("New query tab (⌘T)")
                .padding(.horizontal, 8)
        }
        .frame(height: 38)
    }
}

private struct DBTabButton: View {
    @ObservedObject var tab: DBQueryTab
    let selected: Bool
    let select: () -> Void
    let close: () -> Void
    @State private var hovering = false
    @State private var closeHover = false

    var body: some View {
        HStack(spacing: 6) {
            if tab.running { ProgressView().controlSize(.mini) }
            Text(tab.title).lineLimit(1)
            Button(action: close) {
                Image(systemName: tab.isDirty && !hovering ? "circle.fill" : "xmark")
                    .font(.system(size: tab.isDirty && !hovering ? 7 : 11, weight: .bold))
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(Color.primary.opacity(closeHover ? 0.15 : 0)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { closeHover = $0 }
            .help("Close (⌘W)")
        }
        .font(.body)
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.accentColor.opacity(0.18) : Color.clear))
        .contentShape(Rectangle())
        .onTapGesture(perform: select)
        .onHover { hovering = $0 }
    }
}

// MARK: - Query tab

struct DBQueryTabView: View {
    @ObservedObject var model: DBBrowserModel
    @ObservedObject var tab: DBQueryTab
    @AppStorage("dbExplorer.editorHeight") private var editorHeight = 170.0

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            SQLEditor(
                text: $tab.sql,
                dialect: model.connection.kind.dialect,
                onSelectionChange: { tab.selection = $0 },
                suggest: { text, cursor in
                    DBCompletions.complete(text: text, cursor: cursor, schema: model.completionSchema(for: tab.database))
                },
                actions: SQLTextView.Actions(
                    run: { model.run(tab) },
                    cancel: { model.cancel(tab) },
                    save: { model.save(tab) },
                    newTab: { model.newTab() },
                    closeTab: { model.close(tab) },
                    quickOpen: { model.showingQuickOpen = true }
                )
            )
            .frame(height: editorHeight)
            DragDivider(axis: .horizontal, value: $editorHeight, range: 60...1200)
            DBResultsView(tab: tab)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            DBFooterView(tab: tab, connection: model.connection)
        }
        .task(id: tab.database) {
            await model.loadObjects(tab.database)
            await model.loadColumns(tab.database)
        }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            Picker("Database", selection: $tab.database) {
                ForEach(model.databases, id: \.self) { Text($0).tag($0) }
            }
            .labelsHidden()
            .frame(maxWidth: 220)
            Spacer()
            Button { model.save(tab) } label: { ShortcutLabel("Save", icon: "square.and.arrow.down", keys: "⌘S") }
                .keyboardShortcut("s", modifiers: .command)
                .help("Save query (⌘S)")
            Button { model.showingQuickOpen = true } label: { ShortcutLabel("Open", icon: "folder", keys: "⌘O") }
                .keyboardShortcut("o", modifiers: .command)
                .help("Open a saved query (⌘O)")
            if tab.running {
                Button { model.cancel(tab) } label: { ShortcutLabel("Cancel", icon: "stop.fill", keys: "⌘.") }
                    .buttonStyle(.bordered)
                    .help("Cancel (⌘.)")
            } else {
                Button { model.run(tab) } label: { ShortcutLabel("Run", icon: "play.fill", keys: "⌘↩") }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(tab.sql.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .help("Run the selection, or everything (⌘↩ or F5)")
            }
        }
        .labelStyle(.titleAndIcon)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }
}

/// A thin line you drag to resize the pane before it. The size is stored by the caller (usually @AppStorage).
struct DragDivider: View {
    enum Axis { case horizontal, vertical }   // the line's direction
    let axis: Axis
    @Binding var value: Double
    let range: ClosedRange<Double>
    @State private var start: Double?

    var body: some View {
        let horizontal = axis == .horizontal
        Rectangle()
            .fill(Color(nsColor: .separatorColor))
            .frame(width: horizontal ? nil : 1, height: horizontal ? 1 : nil)
            .padding(horizontal ? .vertical : .horizontal, 3)
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { (horizontal ? NSCursor.resizeUpDown : NSCursor.resizeLeftRight).push() } else { NSCursor.pop() }
            }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { drag in
                    let begin = start ?? value
                    start = begin
                    let delta = horizontal ? drag.translation.height : drag.translation.width
                    value = min(max(range.lowerBound, begin + delta), range.upperBound)
                }
                .onEnded { _ in start = nil })
    }
}

// MARK: - Quick open

struct DBQuickOpen: View {
    @ObservedObject var model: DBBrowserModel
    @ObservedObject var saved = SavedQueries.shared
    @Environment(\.dismiss) private var dismiss
    @State private var filter = ""

    private var matches: [SavedQuery] {
        filter.isEmpty ? saved.all : saved.all.filter { $0.name.localizedCaseInsensitiveContains(filter) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                TextField("Open saved query", text: $filter)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { if let first = matches.first { open(first) } }
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .bold)).foregroundColor(.secondary)
                        .frame(width: 26, height: 26).contentShape(Rectangle())
                }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                    .help("Close (Esc)")
            }
            .padding(12)
            Divider()
            List(matches) { query in
                Label(query.name, systemImage: "doc.text")
                    .contentShape(Rectangle())
                    .onTapGesture { open(query) }
            }
            .overlay { if matches.isEmpty { Text("No saved queries").foregroundColor(.secondary) } }
        }
        .frame(width: 460, height: 360)
        .onExitCommand { dismiss() }
    }

    private func open(_ query: SavedQuery) {
        model.open(query)
        dismiss()
    }
}

/// A button label that shows its keyboard shortcut, e.g. "Run ⌘↩".
struct ShortcutLabel: View {
    let title: String
    let icon: String
    let keys: String

    init(_ title: String, icon: String, keys: String) {
        self.title = title
        self.icon = icon
        self.keys = keys
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
            Text(title)
            Text(keys).font(.caption).opacity(0.6)
        }
    }
}
