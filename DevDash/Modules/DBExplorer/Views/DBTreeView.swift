//
//  DBTreeView.swift
//  DevDash
//
//  Databases → Tables / Views → columns. Search covers every database and the saved queries.
//

import SwiftUI

struct DBTreeView: View {
    @ObservedObject var model: DBBrowserModel
    @ObservedObject var saved = SavedQueries.shared
    @State private var renaming: SavedQuery?
    @State private var newName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                SearchBox(text: $model.search, prompt: "Search tables and queries", shortcut: true)
                Button { Task { await model.refresh() } } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless)
                    .tip("Reload databases and tables")
            }
            .onChange(of: model.search) { _, text in
                if !text.isEmpty { Task { await model.loadAllObjects() } }
            }

            if let starting = model.startingDependency {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text(starting).foregroundColor(.secondary) }
                    .padding(.leading, 4)
                Spacer()
            } else if let error = model.loadError {
                VStack(alignment: .leading, spacing: 10) {
                    Notice(error, color: model.needsDependency ? .orange : .red,
                           icon: model.needsDependency ? "pause.circle.fill" : "xmark.octagon.fill")
                    if model.needsDependency, let dep = model.connection.dependsOn {
                        Button { Task { await model.startDependencyAndConnect() } } label: {
                            Label("Start \(DBDependencies.name(dep)) and Connect", systemImage: "play.fill")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    Button { Task { await model.load() } } label: { Label("Try Again", systemImage: "arrow.clockwise") }
                        .buttonStyle(.bordered)
                }
                Spacer()
            } else if model.databases.isEmpty && model.loading.contains("") {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Connecting").foregroundColor(.secondary) }
                    .padding(.leading, 4)
                Spacer()
            } else {
                List {
                    if model.search.isEmpty { tree } else { searchResults }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .padding(10)
        .alert("Rename Query", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                if let query = renaming, let url = try? saved.rename(query, to: newName) { model.renamed(from: query.url, to: url) }
            }
        }
    }

    // MARK: Tree

    @ViewBuilder
    private var tree: some View {
        ForEach(model.databases, id: \.self) { db in
            disclosure(db, onOpen: { Task { await model.loadObjects(db) } },
                       add: { model.newTab(database: db) }, addHelp: "New query in \(db)") {
                if let objects = model.objects[db] {
                    let tables = objects.filter { !$0.isView }
                    let views = objects.filter(\.isView)
                    disclosure(db + "/tables") {
                        ForEach(tables) { objectRow($0, showDatabase: false) }
                    } label: { Label("Tables (\(tables.count))", systemImage: "folder") }
                    disclosure(db + "/views") {
                        ForEach(views) { objectRow($0, showDatabase: false) }
                    } label: { Label("Views (\(views.count))", systemImage: "folder") }
                } else {
                    ProgressView().controlSize(.small)
                }
            } label: {
                Label(db, systemImage: "cylinder")
                    .lineLimit(1)
                    .contextMenu {
                        Button("New Query") { model.newTab(database: db) }
                    }
            }
        }
    }

    // MARK: Search

    @ViewBuilder
    private var searchResults: some View {
        let text = model.search
        let queries = saved.all.filter { $0.name.localizedCaseInsensitiveContains(text) }
        let dbs = model.databases.filter { $0.localizedCaseInsensitiveContains(text) }
        let objects = (model.allObjects ?? []).filter { $0.displayName.localizedCaseInsensitiveContains(text) }

        if !queries.isEmpty {
            Section("Saved Queries") { ForEach(queries) { savedRow($0) } }
        }
        if !dbs.isEmpty {
            Section("Databases") {
                ForEach(dbs, id: \.self) { db in
                    TreeNodeLabel(onTap: nil, add: { model.newTab(database: db) }, addHelp: "New query in \(db)") {
                        Label(db, systemImage: "cylinder")
                    }
                }
            }
        }
        Section(model.allObjects == nil ? "Tables and views (searching)" : "Tables and views (\(objects.count))") {
            ForEach(objects.prefix(500)) { objectRow($0, showDatabase: true) }
            if objects.count > 500 {
                Text("Showing 500. Type more to narrow it down.").font(.caption).foregroundColor(.secondary)
            }
        }
    }

    // MARK: Rows

    private func objectRow(_ object: DBObject, showDatabase: Bool) -> some View {
        disclosure("obj:" + object.id, onOpen: { Task { await model.loadColumns(object.database) } },
                   add: { model.selectTop(object) }, addHelp: "New query: first 100 rows") {
            if let columns = model.columns(of: object) {
                ForEach(columns) { column in
                    HStack(spacing: 6) {
                        Text(column.name).font(.system(.callout, design: .monospaced))
                        Text(column.type + (column.nullable ? ", null" : "")).font(.caption).foregroundColor(.secondary)
                    }
                    .contextMenu { Button("Copy Name") { DBExport.copyText(column.name) } }
                }
            } else {
                ProgressView().controlSize(.small)
            }
        } label: {
            HStack(spacing: 4) {
                Label(object.displayName, systemImage: object.isView ? "eye" : "tablecells")
                    .lineLimit(1)
                if showDatabase {
                    Text(object.database).font(.caption).foregroundColor(.secondary).lineLimit(1)
                }
            }
            .contextMenu {
                Button("Select Top 100") { model.selectTop(object) }
                Button("New Query in \(object.database)") { model.newTab(database: object.database) }
                Button("Copy Name") { DBExport.copyText(object.quoted) }
            }
        }
    }

    private func savedRow(_ query: SavedQuery) -> some View {
        Label(query.name, systemImage: "doc.text")
            .lineLimit(1)
            .contentShape(Rectangle())
            .onTapGesture { model.open(query) }
            .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
            .pointerStyle(.link)
            .contextMenu {
                Button("Open") { model.open(query) }
                Button("Rename") { newName = query.name; renaming = query }
                Button("Reveal in Finder") { saved.reveal(query) }
                Button("More in Saved Queries") { model.showingQuickOpen = true }
            }
    }

    /// A DisclosureGroup whose open state lives in the model, so it survives refreshes.
    /// Clicking anywhere on the row opens or closes it; `add` shows a + on hover.
    private func disclosure<Content: View, LabelView: View>(
        _ key: String, onOpen: (() -> Void)? = nil, add: (() -> Void)? = nil, addHelp: String = "",
        @ViewBuilder content: @escaping () -> Content, @ViewBuilder label: @escaping () -> LabelView
    ) -> some View {
        let set: (Bool) -> Void = { open in
            if open { model.expanded.insert(key); onOpen?() } else { model.expanded.remove(key) }
        }
        return DisclosureGroup(isExpanded: Binding(get: { model.expanded.contains(key) }, set: set), content: content) {
            TreeNodeLabel(onTap: { set(!model.expanded.contains(key)) }, add: add, addHelp: addHelp, label: label)
        }
    }
}

/// A tree row label: the whole row is clickable, and an optional + appears on hover.
struct TreeNodeLabel<LabelView: View>: View {
    let onTap: (() -> Void)?
    let add: (() -> Void)?
    var addHelp = ""
    @ViewBuilder let label: () -> LabelView
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 4) {
            label()
            Spacer(minLength: 4)
            if let add {
                Button(action: add) { Image(systemName: "plus") }
                    .buttonStyle(.borderless)
                    .tip(addHelp)
                    .opacity(hovering ? 1 : 0)
            }
        }
        .frame(minHeight: 30)
        .contentShape(Rectangle())
        .pointerStyle(.link)
        .onTapGesture { onTap?() }
        .onHover { hovering = $0 }
    }
}
