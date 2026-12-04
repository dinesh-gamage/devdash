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
    @State private var showingDetails = false

    var body: some View {
        VStack(spacing: 0) {
            DBConnectionHeader(model: model, showingDetails: $showingDetails)
                .padding(.horizontal, 24).padding(.vertical, 16)
            Divider()
            if model.databases.isEmpty {
                DBConnectState(connection: model.connection, connecting: model.loading.contains(""),
                               starting: model.startingDependency, error: model.loadError,
                               needsDependency: model.needsDependency,
                               connect: { Task { await model.load() } },
                               startDependency: { Task { await model.startDependencyAndConnect() } },
                               recheck: { await model.recheckDependency() })
            } else {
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
                if model.showingQuickOpen {
                    Divider()
                    DBSavedQueriesPanel(model: model)
                        .frame(width: 460)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                } else if showingDetails {
                    Divider()
                    DBConnectionDetailsPanel(model: model) { showingDetails = false }
                        .frame(width: 460)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(.easeOut(duration: 0.15), value: model.showingQuickOpen)
            .animation(.easeOut(duration: 0.15), value: showingDetails)
            .onChange(of: model.showingQuickOpen) { _, on in if on { showingDetails = false } }
            }
        }
        .task { if model.databases.isEmpty && !model.disconnected { await model.load() } }
        // While connected, the local SQL Server counts as in use: idle auto-stop leaves it running.
        .task {
            while !Task.isCancelled {
                if !model.databases.isEmpty { model.manager.markLocalSQLActive(model.connection) }
                try? await Task.sleep(for: .seconds(120))
            }
        }
        .alert("Run a statement that changes data?", isPresented: Binding(get: { model.pendingRun != nil }, set: { if !$0 { model.pendingRun = nil } })) {
            Button("Cancel", role: .cancel) {}
            Button("Run", role: .destructive) { if let tab = model.pendingRun { model.run(tab, confirmed: true) } }
        } message: {
            Text("This SQL contains INSERT, UPDATE, DELETE, DROP, ALTER, TRUNCATE, CREATE or EXEC, and runs against \(model.pendingRun?.database ?? "") on \(model.connection.address).")
        }
        .sheet(item: $model.savingTab) { tab in DBSaveQuerySheet(model: model, tab: tab) }
        .alert(model.notice ?? "", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) {
            Button("OK", role: .cancel) {}
        }
    }
}

// MARK: - Connection header

/// Summary of the connection on the left, labelled tiles on the right. Details open in a side panel.
struct DBConnectionHeader: View {
    @ObservedObject var model: DBBrowserModel
    @Binding var showingDetails: Bool

    private var connection: DBConnection { model.connection }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 24) {
                    summary.fixedSize()
                    Spacer(minLength: 16)
                    HStack(spacing: 10) { tiles }
                }
                VStack(alignment: .leading, spacing: 14) {
                    summary
                    FlowLayout(spacing: 10) { tiles }
                }
            }
            if let error = model.loadError, !model.databases.isEmpty {
                Notice(error, color: .red, icon: "xmark.octagon.fill")
            }
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(connection.name).font(.title2.weight(.semibold)).lineLimit(1)
            ChipRow(chips: chips)
            Text("\(connection.user)@\(connection.address)" + (connection.database.isEmpty ? "" : " · opens in \(connection.database)"))
                .font(.system(.caption, design: .monospaced)).foregroundColor(.secondary)
                .lineLimit(1).truncationMode(.middle)
        }
    }

    private var chips: [(String, Color)] {
        var c: [(String, Color)] = []
        if model.loading.contains("") {
            c.append(("Connecting", .orange))
        } else if model.loadError != nil {
            c.append(("Cannot connect", .red))
        } else if !model.databases.isEmpty {
            c.append(("Connected", .green))
        } else {
            c.append(("Not connected", .secondary))
        }
        c.append((connection.kind.label, .secondary))
        if let dep = connection.dependsOn {
            // Connected proves it runs, whatever a status list says.
            let up = !model.databases.isEmpty || DBDependencies.isRunning(dep)
            c.append(("Needs \(DBDependencies.name(dep)) · \(up ? "running" : "stopped")", up ? .green : .orange))
        }
        if !model.databases.isEmpty {
            c.append(("\(model.databases.count) database\(model.databases.count == 1 ? "" : "s")", .secondary))
        }
        let saved = SavedQueries.shared.all.count
        if saved > 0 { c.append(("\(saved) saved quer\(saved == 1 ? "y" : "ies")", .secondary)) }
        return c
    }

    @ViewBuilder
    private var tiles: some View {
        let connected = !model.databases.isEmpty
        if connected {
            tile("Disconnect", "bolt.horizontal.circle", disabled: model.loading.contains("")) { model.disconnect() }
        } else {
            tile("Connect", "bolt.horizontal", disabled: model.loading.contains("")) { Task { await model.refresh() } }
        }
        tile("New Query", "plus", disabled: !connected) { model.newTab() }
        tile("Saved", "bookmark", on: model.showingQuickOpen) { model.showingQuickOpen.toggle() }
        tile("Details", "info.circle", on: showingDetails) {
            showingDetails.toggle()
            if showingDetails { model.showingQuickOpen = false }
        }
        tile("Edit", "pencil") { DBExplorerState.shared.editing = connection }
        tile("Delete", "trash", tint: .red) { DBExplorerState.shared.deleting = connection }
    }

    private func tile(_ title: String, _ icon: String, tint: Color? = nil, on: Bool = false, disabled: Bool = false,
                      _ action: @escaping () -> Void) -> some View {
        ActionTile(title, icon, tint: on ? .accentColor : tint, disabled: disabled, action: action)
            .frame(width: 88)
            .background(on ? Color.accentColor.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 10))
    }

}

// MARK: - Details panel

/// Host, port, user and other settings of the connection, in the right side panel.
struct DBConnectionDetailsPanel: View {
    @ObservedObject var model: DBBrowserModel
    let close: () -> Void
    private var connection: DBConnection { model.connection }

    var body: some View {
        SidePanel(icon: "info.circle", title: "Connection details", subtitle: connection.address, close: close) {
            InfoBox {
                copyLine("Host", connection.host)
                Divider()
                infoLine("Port", String(connection.port), mono: true)
                Divider()
                copyLine("User", connection.user)
                Divider()
                infoLine("Default database", connection.database.isEmpty ? "Server default" : connection.database)
                Divider()
                infoLine("Server certificate", connection.trustServerCertificate ? "Trusted without checking" : "Checked")
                if let version = model.tabs.lazy.compactMap({ $0.output?.serverVersion }).first {
                    Divider()
                    copyLine("Server version", version.components(separatedBy: "\n").first ?? version)
                }
            }
        }
    }

    private func copyLine(_ label: String, _ value: String) -> some View {
        infoRow(label) {
            Text(value).font(.system(.callout, design: .monospaced)).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
            Button { DBExport.copyText(value) } label: { Image(systemName: "doc.on.doc") }
                .buttonStyle(.plain).foregroundColor(.secondary).pointerStyle(.link).tip("Copy")
        }
    }
}

// MARK: - Save sheet

/// Asks for a name the first time a tab is saved.
struct DBSaveQuerySheet: View {
    @ObservedObject var model: DBBrowserModel
    let tab: DBQueryTab
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    private var valid: Bool { !name.trimmingCharacters(in: .whitespaces).isEmpty }
    private var exists: Bool {
        SavedQueries.shared.all.contains { $0.name.caseInsensitiveCompare(name.trimmingCharacters(in: .whitespaces)) == .orderedSame }
    }

    var body: some View {
        SheetForm("Save Query", subtitle: "Saved as a .sql file in DevDash's Queries folder. Every connection can open it.") {
            FormField(label: "Name") {
                InputField("e.g. Active users", text: $name).onSubmit(save)
            }
            if exists {
                Notice("A saved query with this name exists. Saving replaces it.")
            }
        } footer: {
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Save", action: save).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!valid)
        }
    }

    private func save() {
        guard valid else { return }
        model.save(tab, as: name)
        dismiss()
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
                .tip("New query tab (⌘T)")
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
            .tip("Close (⌘W)")
        }
        .font(.body)
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.accentColor.opacity(0.18) : Color.clear))
        .frame(minHeight: 30)
        .contentShape(Rectangle())
        .pointerStyle(.link)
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

    /// Database on the left with Run beside it; saving and opening on the right.
    private var toolbar: some View {
        HStack(spacing: 10) {
            SearchPicker(items: model.databases.map { PickItem(id: $0, title: $0) },
                         selection: $tab.database, placeholder: "Database", icon: "cylinder", minWidth: 200)
            .tip("Database this tab runs in")
            if tab.running {
                Button { model.cancel(tab) } label: { ShortcutLabel("Cancel", icon: "stop.fill", keys: "⌘.") }
                    .buttonStyle(.bordered)
                    .tint(.red)
                    .keyboardShortcut(".", modifiers: .command)
            } else {
                Button { model.run(tab) } label: { ShortcutLabel("Run", icon: "play.fill", keys: "⌘↩") }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(tab.sql.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .tip("Runs the selection, or everything (⌘↩ or F5)")
            }
            Spacer(minLength: 12)
            Text("Up to \(DBManager.maxRows.formatted()) rows")
                .font(.caption).foregroundColor(.secondary)
                .lineLimit(1).fixedSize()
                .tip("Rows kept per result set. The total is still counted.")
            Button { model.save(tab) } label: { ShortcutLabel("Save", icon: "square.and.arrow.down", keys: "⌘S") }
                .buttonStyle(.bordered)
                .keyboardShortcut("s", modifiers: .command)
            Button { model.showingQuickOpen.toggle() } label: { ShortcutLabel("Open", icon: "bookmark", keys: "⌘O") }
                .buttonStyle(.bordered)
                .keyboardShortcut("o", modifiers: .command)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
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

// MARK: - Saved queries panel

/// Saved queries in a right side panel: search and pick on top; a picked query shows its SQL and actions.
/// ⌘O opens it with the search focused. Up/Down move, Return opens in the editor, Esc clears then closes.
struct DBSavedQueriesPanel: View {
    @ObservedObject var model: DBBrowserModel
    @ObservedObject var saved = SavedQueries.shared
    @State private var filter = ""
    @State private var cursor: Int?
    @State private var picked: SavedQuery?
    @State private var newName = ""
    @State private var confirmDelete = false
    @State private var error: String?

    private var matches: [SavedQuery] {
        filter.isEmpty ? saved.all : saved.all.filter { $0.name.localizedCaseInsensitiveContains(filter) }
    }

    var body: some View {
        Group {
            if let picked, saved.all.contains(picked) { detail(picked) } else { list }
        }
        .confirmAlert("Delete Saved Query", isPresented: $confirmDelete,
                      message: "Move '\(picked?.name ?? "")' to the Trash? Open tabs keep their text.",
                      word: "delete", action: "Move to Trash") {
            guard let query = picked else { return }
            do {
                try saved.delete(query)
                self.picked = nil
            } catch {
                self.error = "Could not move it to the Trash: \(error.localizedDescription)"
            }
        }
    }

    // MARK: List

    private var list: some View {
        SidePanel(icon: "bookmark", title: "Saved Queries",
                  subtitle: "Plain .sql files shared by every connection.", close: close) {
            SearchBox(text: $filter, prompt: "Search saved queries", autoFocus: true,
                      onMove: { cursor = stepIndex(cursor, by: $0, count: matches.count) },
                      onSubmit: { if let q = matches[safe: cursor ?? 0] { open(q) } },
                      onEscape: close)
                .onChange(of: filter) { cursor = matches.isEmpty ? nil : 0 }
            if matches.isEmpty {
                Text(saved.all.isEmpty ? "No saved queries yet. Save a tab with ⌘S." : "No saved query matches '\(filter)'.")
                    .font(.callout).foregroundColor(.secondary)
            } else {
                InfoBox {
                    ForEach(Array(matches.enumerated()), id: \.element.id) { i, query in
                        if i > 0 { Divider() }
                        row(query, isCursor: i == cursor)
                    }
                }
                .controlSize(.regular)
            }
            Button { NSWorkspace.shared.open(saved.folder) } label: { Label("Show Queries Folder", systemImage: "folder") }
                .buttonStyle(.bordered)
        }
    }

    private func row(_ query: SavedQuery, isCursor: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "doc.text").foregroundColor(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(query.name).lineLimit(1)
                if let first = firstLine(of: query) {
                    Text(first).font(.system(.caption, design: .monospaced)).foregroundColor(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Button("Open") { open(query) }
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
        .background(isCursor ? Color.accentColor.opacity(0.15) : .clear)
        .contentShape(Rectangle())
        .pointerStyle(.link)
        .onTapGesture { show(query) }
    }

    // MARK: Detail

    private func detail(_ query: SavedQuery) -> some View {
        SidePanel(icon: "doc.text", title: query.name, subtitle: "Saved query", back: { picked = nil; error = nil }, close: close) {
            ActionTiles {
                ActionTile("Open", "arrow.up.forward.square") { open(query) }
                ActionTile("Reveal", "folder") { saved.reveal(query) }
                ActionTile("Delete", "trash", tint: .red) { confirmDelete = true }
            }
            if let error { Notice(error, color: .red, icon: "xmark.octagon.fill") }
            PanelSection("Name") {
                HStack(spacing: 10) {
                    InputField("Name", text: $newName).onSubmit { rename(query) }
                    Button("Rename") { rename(query) }
                        .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty || newName == query.name)
                }
            }
            PanelSection("SQL") {
                Text(preview(of: query))
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
            }
            InfoBox {
                infoLine("File", query.url.path, mono: true)
            }
        }
    }

    // MARK: Actions

    private func show(_ query: SavedQuery) {
        newName = query.name
        error = nil
        picked = query
    }

    private func open(_ query: SavedQuery) {
        model.open(query)
        close()
    }

    private func close() { model.showingQuickOpen = false }

    private func rename(_ query: SavedQuery) {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, name != query.name else { return }
        do {
            let url = try saved.rename(query, to: name)
            model.renamed(from: query.url, to: url)
            show(SavedQuery(url: url))
        } catch {
            self.error = "Could not rename: \(error.localizedDescription)"
        }
    }

    private func firstLine(of query: SavedQuery) -> String? {
        saved.text(of: query)?.split(separator: "\n").lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty && !$0.hasPrefix("--") }
    }

    private func preview(of query: SavedQuery) -> String {
        let lines = (saved.text(of: query) ?? "").components(separatedBy: "\n")
        return lines.prefix(60).joined(separator: "\n") + (lines.count > 60 ? "\n…" : "")
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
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
