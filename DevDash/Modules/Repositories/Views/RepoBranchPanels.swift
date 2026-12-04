//
//  RepoBranchPanels.swift
//  DevDash
//
//  Branches tab: a clean list of local branches (folded groups), and a side panel on the right for
//  everything else. Clicking a branch, a remote branch, or a toolbar task (new branch, pull, push,
//  fetch, tidy up, protected) opens it in the panel with its details, labelled buttons, progress and result.
//

import SwiftUI
import AppKit

enum BranchPanel: Equatable {
    case local(String)
    case remotes
    case remote(String)        // origin/x
    case newBranch(String)     // start point
    case pull, push, fetch, tidy, protected
}

/// What a task in the panel is doing.
enum TaskState: Equatable {
    case idle
    case running(String)
    case done(String)
    case failed(String)
    var isRunning: Bool { if case .running = self { true } else { false } }
}

struct RepoBranchesView: View {
    let repo: Repository
    @ObservedObject private var state = RepositoriesState.shared
    @State private var all: [GitBranch] = []
    @State private var items: [BranchItem] = []
    @State private var remotes: [GitRemote] = []
    @State private var base: String?
    @State private var filter = ""
    @State private var panel: BranchPanel?
    @State private var openGroups: Set<String> = ["Checked out"]

    private var manager: RepositoryManager { state.manager }
    private var path: String { repo.path ?? "" }

    private enum Group: String, CaseIterable {
        case current = "Checked out", other = "Other branches", merged = "Merged, safe to delete",
             gone = "Deleted on the remote", protected = "Protected"
    }

    private func group(of i: BranchItem) -> Group {
        if i.isCurrent { return .current }
        if manager.isProtected(i.name, in: repo) { return .protected }
        if i.isMerged { return .merged }
        if i.gone { return .gone }
        return .other
    }

    private var local: [BranchItem] {
        let l = items.filter { $0.local != nil }
        return filter.isEmpty ? l : l.filter { $0.name.localizedCaseInsensitiveContains(filter) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                list
                if let panel {
                    Divider()
                    panelView(panel)
                        .frame(width: 460)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
        }
        .task { await reload() }
    }

    // MARK: Header

    /// Counts and chips on the left, task tiles on the right (same layout as Overview).
    private var header: some View {
        let localAll = items.filter { $0.local != nil }
        let gone = localAll.filter { group(of: $0) == .gone }.count
        let merged = localAll.filter { group(of: $0) == .merged }.count
        let prot = localAll.filter { group(of: $0) == .protected }.count
        let current = items.first(where: \.isCurrent)?.name
        let summary = SwiftUI.Group {
            VStack(alignment: .leading, spacing: 8) {
                Text("\(localAll.count) local branch\(localAll.count == 1 ? "" : "es")").font(.title3.weight(.semibold))
                ChipRow(chips: [
                        merged > 0 ? ("\(merged) merged", .green) : nil,
                        gone > 0 ? ("\(gone) gone on remote", .orange) : nil,
                        prot > 0 ? ("\(prot) protected", .secondary) : nil,
                    ].compactMap { $0 })
                HStack(spacing: 6) {
                    Image(systemName: "arrow.triangle.branch").font(.caption)
                    Text([current.map { "On \($0)" }, base.map { "base \($0)" },
                          remotes.isEmpty ? nil : "\(remotes.count) remote\(remotes.count == 1 ? "" : "s")"]
                        .compactMap { $0 }.joined(separator: " · "))
                        .lineLimit(1)
                }
                .font(.callout).foregroundColor(.secondary)
            }
        }
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 24) {
                summary.fixedSize()
                Spacer(minLength: 16)
                HStack(spacing: 10) { headerTiles }
            }
            VStack(alignment: .leading, spacing: 18) {
                summary
                FlowLayout(spacing: 10) { headerTiles }
            }
        }
    }

    @ViewBuilder
    private var headerTiles: some View {
                task("New Branch", "plus", .newBranch(all.first(where: \.isCurrent)?.name ?? base ?? "HEAD"))
                task("Pull", "arrow.down", .pull)
                task("Push", "arrow.up", .push)
                task("Fetch", "arrow.down.circle", .fetch)
                task("Tidy Up", "paintbrush", .tidy)
                task("Remotes", "network", .remotes)
                task("Protected", "lock", .protected)
    }

    private func task(_ title: String, _ icon: String, _ p: BranchPanel) -> some View {
        let on: Bool = {
            switch (panel, p) {
            case (.newBranch, .newBranch): return true
            case (.remote, .remotes), (.remotes, .remotes): return true
            default: return panel == p
            }
        }()
        return ActionTile(title, icon, tint: on ? .accentColor : nil) { open(on ? nil : p) }
            .frame(width: 88)
            .background(on ? Color.accentColor.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 10))
    }

    private func open(_ p: BranchPanel?) {
        withAnimation(.easeInOut(duration: 0.18)) { panel = p }
    }

    // MARK: List

    private var groups: [(Group, [BranchItem])] {
        Group.allCases.map { g in (g, local.filter { group(of: $0) == g }) }.filter { !$0.1.isEmpty }
    }

    private func isOpen(_ g: Group) -> Bool { !filter.isEmpty || openGroups.contains(g.rawValue) }

    /// Rows in open groups, top to bottom: what Up/Down walk through.
    private var visibleRows: [BranchItem] { groups.filter { isOpen($0.0) }.flatMap(\.1) }

    private var selectedName: String? { if case .local(let n) = panel { n } else { nil } }

    private func move(_ by: Int) {
        let rows = visibleRows
        let i = selectedName.flatMap { n in rows.firstIndex { $0.name == n } }
        if let j = stepIndex(i, by: by, count: rows.count) { open(.local(rows[j].name)) }
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    header
                    VStack(alignment: .leading, spacing: 12) {
                        SearchBox(text: $filter, prompt: "Find a branch", shortcut: true,
                                  onMove: move, onSubmit: { if panel == nil { move(1) } }, onEscape: { open(nil) })
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(groups.enumerated()), id: \.offset) { n, pair in
                                if n > 0 { Divider() }
                                FoldSection(title: pair.0.rawValue, count: pair.1.count,
                                            isOpen: Binding(get: { isOpen(pair.0) },
                                                            set: { if $0 { openGroups.insert(pair.0.rawValue) } else { openGroups.remove(pair.0.rawValue) } })) {
                                    ForEach(pair.1) { row($0).id($0.name) }
                                }
                                .padding(.horizontal, 10).padding(.vertical, 12)
                            }
                            if local.isEmpty {
                                Text(items.isEmpty ? "Loading…" : "No local branch matches").foregroundColor(.secondary).padding(14)
                            }
                        }
                        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))
                    }
                }
                .padding(28)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .listKeys(move: move, enter: { if panel == nil { move(1) } }, escape: { open(nil) })
            .onChange(of: selectedName) { _, n in if let n { withAnimation { proxy.scrollTo(n, anchor: .center) } } }
        }
    }

    private func row(_ i: BranchItem) -> some View {
        let selected = panel == .local(i.name)
        let st = i.state
        return HStack(spacing: 8) {
            Text(i.name).font(.system(.callout, design: .monospaced)).lineLimit(1).truncationMode(.middle)
            if manager.isProtected(i.name, in: repo) { Image(systemName: "lock.fill").font(.caption2).foregroundColor(.orange) }
            Spacer(minLength: 8)
            Text(st.text).font(.caption).foregroundColor(st.color)
            Text(i.date.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated)))
                .font(.caption.monospacedDigit()).foregroundColor(.secondary).frame(width: 70, alignment: .trailing)
            Image(systemName: "chevron.right").font(.caption2).foregroundColor(.secondary.opacity(selected ? 1 : 0.4))
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 10)
        .background(selected ? Color.accentColor.opacity(0.18) : .clear,
                    in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .pointerStyle(.link).onTapGesture { open(selected ? nil : .local(i.name)) }
    }

    // MARK: Panel

    @ViewBuilder
    private func panelView(_ p: BranchPanel) -> some View {
        let close = { open(nil) }
        let reload: () -> Void = { Task { await self.reload() } }
        switch p {
        case .local(let name):
            if let item = items.first(where: { $0.name == name && $0.local != nil }) {
                LocalBranchPanel(repo: repo, item: item, base: base, remotes: remotes.map(\.name),
                                 close: close, reload: reload, open: { open($0) }).id(name)
            }
        case .remotes:
            RemoteListPanel(repo: repo, remotes: remotes, branches: all.filter(\.isRemote),
                            localNames: Set(all.filter { !$0.isRemote }.map(\.shortName)),
                            close: close, select: { open(.remote($0.name)) })
        case .remote(let name):
            if let b = all.first(where: { $0.isRemote && $0.name == name }) {
                RemoteBranchPanel(repo: repo, branch: b, hasLocal: all.contains { !$0.isRemote && $0.shortName == b.shortName },
                                  close: close, back: { open(.remotes) }, reload: reload, open: { open($0) }).id(name)
            } else {
                RemoteListPanel(repo: repo, remotes: remotes, branches: all.filter(\.isRemote),
                                localNames: Set(all.filter { !$0.isRemote }.map(\.shortName)),
                                close: close, select: { open(.remote($0.name)) })
            }
        case .newBranch(let start):
            NewBranchPanel(repo: repo, branches: all, start: start, close: close,
                           done: { name in reload(); open(.local(name)) }).id(start)
        case .pull:
            let c = items.first(where: \.isCurrent)
            PullPanel(repo: repo, branch: c?.name, upstream: c?.local?.upstream, stateText: c?.state.text, close: close, reload: reload)
        case .push:
            let c = items.first(where: \.isCurrent)
            PushPanel(repo: repo, branch: c?.name, upstream: c?.local?.upstream, stateText: c?.state.text,
                      remotes: remotes.map(\.name), close: close, reload: reload)
        case .fetch:
            FetchPanel(repo: repo, remotes: remotes, close: close, reload: reload)
        case .tidy:
            TidyUpPanel(repo: repo, items: items.filter { $0.local != nil }, base: base, close: close, reload: reload)
        case .protected:
            ProtectedPanel(repo: repo, close: close, reload: reload)
        }
    }

    private func reload() async {
        guard repo.isCloned else { return }
        let r = await GitService.branches(path)
        all = r.branches
        items = BranchItem.group(r.branches)
        base = r.base
        remotes = await GitService.remotes(path)
        if case .local(let n) = panel, !items.contains(where: { $0.name == n && $0.local != nil }) { panel = nil }
    }
}

// MARK: - Building blocks

/// A titled group that can be folded.
struct FoldSection<Content: View>: View {
    let title: String
    let count: Int
    @ViewBuilder let content: () -> Content
    @State private var localOpen: Bool
    private var binding: Binding<Bool>?

    init(title: String, count: Int, startOpen: Bool, @ViewBuilder content: @escaping () -> Content) {
        self.title = title; self.count = count; self.content = content
        _localOpen = State(initialValue: startOpen)
    }

    init(title: String, count: Int, isOpen: Binding<Bool>, @ViewBuilder content: @escaping () -> Content) {
        self.title = title; self.count = count; self.content = content
        _localOpen = State(initialValue: isOpen.wrappedValue)
        binding = isOpen
    }

    private var open: Bool { binding?.wrappedValue ?? localOpen }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    if let binding { binding.wrappedValue.toggle() } else { localOpen.toggle() }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).rotationEffect(.degrees(open ? 90 : 0))
                    Text(title).font(.callout.weight(.semibold))
                    Text("\(count)").font(.caption).foregroundColor(.secondary)
                    Spacer()
                }
                .contentShape(Rectangle())
                .pointerStyle(.link)
            }
            .buttonStyle(.plain)
            if open { VStack(alignment: .leading, spacing: 2) { content() } .padding(.top, 4) }
        }
    }
}

/// Panel frame: icon badge, title, subtitle, back/close, scrolling body.
struct SidePanel<Content: View>: View {
    let icon: String
    var color: Color = .accentColor
    let title: String
    var subtitle: String?
    var back: (() -> Void)?
    let close: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                if let back {
                    Button(action: back) { Image(systemName: "chevron.left") }.buttonStyle(.borderless).tip("Back").padding(.top, 10)
                }
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundColor(color)
                    .frame(width: 38, height: 38)
                    .background(color.opacity(0.15), in: RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline).lineLimit(2).textSelection(.enabled)
                    if let subtitle { Text(subtitle).font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true) }
                }
                Spacer(minLength: 4)
                Button(action: close) { Image(systemName: "xmark") }.buttonStyle(.borderless).tip("Close")
            }
            .padding(.horizontal, 22).padding(.vertical, 18)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 24) { content() }
                    .padding(.horizontal, 22).padding(.vertical, 22)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(Color(NSColor.windowBackgroundColor).opacity(0.4))
    }
}

/// Progress or result of a panel task.
struct TaskStatusView: View {
    let state: TaskState

    var body: some View {
        switch state {
        case .idle: EmptyView()
        case .running(let text):
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text(text).font(.callout) }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
        case .done(let text):
            Label { Text(text).textSelection(.enabled) } icon: { Image(systemName: "checkmark.circle.fill").foregroundColor(.green) }
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(Color.green.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
        case .failed(let text):
            Label { Text(text).font(.system(.caption, design: .monospaced)).textSelection(.enabled) }
                icon: { Image(systemName: "xmark.octagon.fill").foregroundColor(.red) }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
        }
    }
}

/// Runs async work, keeping a TaskState up to date.
@MainActor
func runTask(_ state: Binding<TaskState>, _ label: String, _ work: () async throws -> String) async {
    state.wrappedValue = .running(label)
    do { state.wrappedValue = .done(try await work()) } catch { state.wrappedValue = .failed(error.localizedDescription) }
}

/// Full-width labelled action button.
struct PanelButton: View {
    let title: String
    let icon: String
    var role: ButtonRole?
    var disabled = false
    var note: String?
    let action: () -> Void

    init(_ title: String, _ icon: String, role: ButtonRole? = nil, disabled: Bool = false, note: String? = nil, action: @escaping () -> Void) {
        self.title = title; self.icon = icon; self.role = role; self.disabled = disabled; self.note = note; self.action = action
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Button(role: role, action: action) {
                Label(title, systemImage: icon).frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .tint(role == .destructive ? .red : nil)
            .disabled(disabled)
            if let note { Text(note).font(.caption2).foregroundColor(.secondary).padding(.leading, 4) }
        }
    }
}

/// One row of an InfoBox: label on the left, value on the right.
func infoLine(_ label: String, _ value: String, mono: Bool = false, color: Color = .primary) -> some View {
    infoRow(label) {
        Text(value).font(mono ? .system(.callout, design: .monospaced) : .callout).foregroundColor(color)
            .textSelection(.enabled).lineLimit(1).truncationMode(.middle)
    }
}

func infoRow<V: View>(_ label: String, @ViewBuilder _ value: () -> V) -> some View {
    HStack(spacing: 12) {
        Text(label).font(.callout).foregroundColor(.secondary)
        Spacer(minLength: 12)
        value()
    }
    .padding(.horizontal, 14)
    .frame(minHeight: 40)
}

/// Rounded box for info rows. Put a Divider between rows.
struct InfoBox<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content() }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
    }
}

/// A small caption title over a block.
struct PanelSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content
    init(_ title: String, @ViewBuilder content: @escaping () -> Content) { self.title = title; self.content = content }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.caption.weight(.semibold)).foregroundColor(.secondary)
            content()
        }
    }
}

/// An InfoBox with a header row that folds its content. Put a Divider before each content row.
struct FoldBox<Content: View>: View {
    let title: String
    var count: Int?
    var summary: String?
    var icon: String?
    @ViewBuilder let content: () -> Content
    @State private var open: Bool

    init(_ title: String, count: Int? = nil, summary: String? = nil, icon: String? = nil, startOpen: Bool = false,
         @ViewBuilder content: @escaping () -> Content) {
        self.title = title; self.count = count; self.summary = summary; self.icon = icon; self.content = content
        _open = State(initialValue: startOpen)
    }

    var body: some View {
        InfoBox {
            HStack(spacing: 8) {
                Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundColor(.secondary)
                    .rotationEffect(.degrees(open ? 90 : 0))
                if let icon { Image(systemName: icon).foregroundColor(.secondary).frame(width: 18) }
                Text(title).font(.callout.weight(.medium))
                if let count { Text("\(count)").font(.caption).foregroundColor(.secondary) }
                Spacer(minLength: 12)
                if let summary, !open {
                    Text(summary).font(.callout).foregroundColor(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            .padding(.horizontal, 14).frame(minHeight: 46)
            .contentShape(Rectangle())
            .pointerStyle(.link).onTapGesture { withAnimation(.easeInOut(duration: 0.15)) { open.toggle() } }
            if open { content() }
        }
    }
}

/// A short coloured message: warning by default.
struct Notice: View {
    let text: String
    var color: Color = .orange
    var icon = "exclamationmark.triangle.fill"
    init(_ text: String, color: Color = .orange, icon: String = "exclamationmark.triangle.fill") {
        self.text = text; self.color = color; self.icon = icon
    }
    var body: some View {
        // Wraps up to four lines but never forces its full height: with fixedSize, macOS measuring the window at
        // narrow widths saw a long error wrap into dozens of lines, the window's minimum height passed the screen
        // height (2,070 pt), and the whole window came up blank (DB Explorer's "Could not connect" notice).
        Label(text, systemImage: icon)
            .font(.callout.weight(.medium)).foregroundColor(color)
            .lineLimit(4)
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// Search field in a soft rounded box. Esc clears it (then calls onEscape).
/// Up/Down and Return go to onMove/onSubmit, so a list can be driven while typing.
/// shortcut: Cmd-F focuses it. Give it to one box per screen.
struct SearchBox: View {
    @Binding var text: String
    let prompt: String
    var shortcut = false
    var autoFocus = false
    var onMove: ((Int) -> Void)?
    var onSubmit: (() -> Void)?
    var onEscape: (() -> Void)?
    @FocusState private var focused: Bool

    init(text: Binding<String>, prompt: String, shortcut: Bool = false, autoFocus: Bool = false,
         onMove: ((Int) -> Void)? = nil, onSubmit: (() -> Void)? = nil, onEscape: (() -> Void)? = nil) {
        _text = text; self.prompt = prompt; self.shortcut = shortcut; self.autoFocus = autoFocus
        self.onMove = onMove; self.onSubmit = onSubmit; self.onEscape = onEscape
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundColor(.secondary)
            TextField(prompt, text: $text).textFieldStyle(.plain).font(.body)
                .focused($focused)
                .onSubmit { onSubmit?() }
                .onKeyPress(.downArrow) { guard let onMove else { return .ignored }; onMove(1); return .handled }
                .onKeyPress(.upArrow) { guard let onMove else { return .ignored }; onMove(-1); return .handled }
                .onKeyPress(.escape) {
                    if !text.isEmpty { text = ""; return .handled }
                    if let onEscape { onEscape(); return .handled }
                    focused = false
                    return .handled
                }
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundColor(.secondary) }
                    .buttonStyle(.plain).tip("Clear search")
            } else if shortcut && !focused {
                KeyHint("⌘F")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(focused ? Color.accentColor.opacity(0.6) : .clear, lineWidth: 1.5))
        .background {
            if shortcut {
                Button("") { focused = true }.keyboardShortcut("f", modifiers: .command)
                    .opacity(0).allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .onAppear { if autoFocus { DispatchQueue.main.async { focused = true } } }
    }
}

/// A text input that looks like one: field background, border, accent border when focused.
struct InputField: View {
    let prompt: String
    @Binding var text: String
    var mono = false

    init(_ prompt: String, text: Binding<String>, mono: Bool = false) {
        self.prompt = prompt; _text = text; self.mono = mono
    }

    var body: some View {
        TextField(prompt, text: $text)
            .textFieldStyle(.app)
            .font(mono ? .system(.body, design: .monospaced) : .body)
    }
}

/// A small key-cap label, e.g. "⌘F".
struct KeyHint: View {
    let keys: String
    init(_ keys: String) { self.keys = keys }
    var body: some View {
        Text(keys).font(.caption.monospaced()).foregroundColor(.secondary)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 4))
    }
}

extension View {
    /// Keyboard on a list: Up/Down move, Return opens, Esc closes. The list takes focus when clicked.
    func listKeys(move: @escaping (Int) -> Void, enter: (() -> Void)? = nil, escape: (() -> Void)? = nil,
                  space: (() -> Void)? = nil) -> some View {
        self.focusable().focusEffectDisabled()
            .onKeyPress(.upArrow) { move(-1); return .handled }
            .onKeyPress(.downArrow) { move(1); return .handled }
            .onKeyPress(.return) { guard let enter else { return .ignored }; enter(); return .handled }
            .onKeyPress(.escape) { guard let escape else { return .ignored }; escape(); return .handled }
            .onKeyPress(.space) { guard let space else { return .ignored }; space(); return .handled }
    }
}

/// Next index after moving `by` in a list of `count`, starting from `from` (nil = before the start).
func stepIndex(_ from: Int?, by: Int, count: Int) -> Int? {
    guard count > 0 else { return nil }
    guard let from else { return by > 0 ? 0 : count - 1 }
    return min(max(from + by, 0), count - 1)
}

/// A clickable row with a CheckBox.
struct CheckRow<Label: View>: View {
    let on: Bool
    let toggle: () -> Void
    @ViewBuilder let label: () -> Label
    var body: some View {
        HStack(spacing: 10) {
            CheckBox(on: on)
            label()
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
        .contentShape(Rectangle())
        .pointerStyle(.link).onTapGesture(perform: toggle)
    }
}

/// The latest commits of a branch.
/// Recent commits of a branch, folded until clicked.
struct RecentCommits: View {
    let path: String
    let ref: String
    @State private var commits: [GitCommit]?
    @State private var open = false

    var body: some View {
        InfoBox {
            HStack(spacing: 8) {
                Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundColor(.secondary)
                    .rotationEffect(.degrees(open ? 90 : 0))
                Text("Recent commits").font(.callout.weight(.medium))
                Spacer()
                if open && commits == nil { ProgressView().controlSize(.small) }
            }
            .padding(.horizontal, 14).frame(minHeight: 40)
            .contentShape(Rectangle())
            .pointerStyle(.link).onTapGesture {
                withAnimation(.easeInOut(duration: 0.15)) { open.toggle() }
                if open && commits == nil {
                    Task { commits = await GitService.log(path, refs: [ref], localOnly: false, limit: 8) }
                }
            }
            if open, let commits {
                ForEach(commits) { c in
                    Divider()
                    VStack(alignment: .leading, spacing: 2) {
                        Text(c.subject).font(.callout).lineLimit(1)
                        Text("\(c.author) · \(c.date.formatted(.relative(presentation: .named))) · \(c.hash.prefix(8))")
                            .font(.caption).foregroundColor(.secondary).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .contentShape(Rectangle())
                    .pointerStyle(.link).onTapGesture {
                        RepositoriesState.shared.graphCommit = c.hash
                        RepositoriesState.shared.openTab = "Graph"
                    }
                    .contextMenu { Button("Copy Hash") { copyToPasteboard(c.hash) } }
                }
                if commits.isEmpty { Divider(); Text("No commits").foregroundColor(.secondary).padding(14) }
            }
        }
    }
}

// MARK: - Local branch

private struct LocalBranchPanel: View {
    let repo: Repository
    let item: BranchItem
    let base: String?
    let remotes: [String]
    let close: () -> Void
    let reload: () -> Void
    let open: (BranchPanel) -> Void
    @State private var task = TaskState.idle
    @State private var deleting = false
    @State private var unpushed: Int?

    private var path: String { repo.path ?? "" }
    private var manager: RepositoryManager { RepositoriesState.shared.manager }
    private var prot: Bool { manager.isProtected(item.name, in: repo) }

    private func push(_ r: String) {
        Task { await runTask($task, "Pushing to \(r)…") { let out = try await GitService.pushBranch(path, item.name, to: r); reload(); return out.isEmpty ? "Pushed to \(r)" : out } }
    }

    var body: some View {
        let upstream = item.local?.upstream
        let onRemotes = item.remotes.compactMap(\.remote)
        return SidePanel(icon: "arrow.triangle.branch", title: item.name,
                         subtitle: item.isCurrent ? "Checked out" : "Local branch", close: close) {
            ChipRow(chips: [
                (item.state.text, item.state.color),
                item.isMerged ? ("Merged", .green) : nil,
                prot ? ("Protected", .orange) : nil,
            ].compactMap { $0 })
            InfoBox {
                infoLine("Upstream", upstream ?? "None yet", mono: upstream != nil, color: upstream == nil ? .secondary : .primary)
                Divider()
                infoLine("On remotes", onRemotes.isEmpty ? "None" : onRemotes.joined(separator: ", "),
                         color: onRemotes.isEmpty ? .secondary : .primary)
                Divider()
                infoLine("Only on this Mac", unpushed.map { $0 == 0 ? "Nothing" : "\($0) commit\($0 == 1 ? "" : "s")" } ?? "…",
                         color: (unpushed ?? 0) > 0 ? .orange : .secondary)
                Divider()
                infoLine("Last commit", item.date.formatted(.relative(presentation: .named)))
            }
            if deleting {
                DeleteBox(repo: repo, item: item,
                          cancel: { deleting = false },
                          done: { msg in deleting = false; task = .done(msg); reload() })
            } else {
                ActionTiles {
                    if !item.isCurrent {
                        ActionTile("Check Out", "arrow.right.circle", disabled: task.isRunning) {
                            Task { await runTask($task, "Checking out \(item.name)…") { try await GitService.checkout(path, item.local!); reload(); return "Checked out \(item.name)" } }
                        }
                    }
                    ActionTile("Branch", "arrow.triangle.branch") { open(.newBranch(item.name)) }
                    if remotes.count == 1 {
                        ActionTile("Push", "arrow.up", disabled: task.isRunning) { push(remotes[0]) }
                    } else if remotes.count > 1 {
                        ActionMenuTile("Push", "arrow.up", options: remotes.map { "To \($0)" }) { i in push(remotes[i]) }
                    }
                    ActionTile("Copy", "doc.on.doc") { copyToPasteboard(item.name); task = .done("Copied \(item.name)") }
                    ActionTile(prot ? "Unprotect" : "Protect", prot ? "lock.open" : "lock") { manager.setProtected(item.name, !prot, in: repo); reload() }
                    if !prot && !item.isCurrent {
                        ActionTile("Delete", "trash", tint: .red) { deleting = true }
                    }
                }
            }
            TaskStatusView(state: task)
            RecentCommits(path: path, ref: "refs/heads/" + item.name)
        }
        .task { unpushed = await GitService.unpushedCount(path, branch: item.name) }
    }
}

/// Inline delete of a local branch with the lost-work check. Typing the name is needed when commits would be lost.
/// DevDash never deletes anything on a remote.
struct DeleteBox: View {
    let repo: Repository
    let item: BranchItem
    let cancel: () -> Void
    let done: (String) -> Void
    @State private var lost: Int?
    @State private var confirm = false
    @State private var task = TaskState.idle

    private var path: String { repo.path ?? "" }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Delete on this Mac?").font(.callout.weight(.semibold))
            Text("Only the local branch. Nothing on a remote changes.").font(.caption).foregroundColor(.secondary)
            if let lost {
                if lost == 0 {
                    Notice("All its commits are on a remote. Nothing is lost.", color: .green, icon: "checkmark.circle.fill")
                } else {
                    Notice("\(lost) commit\(lost == 1 ? " is" : "s are") on no remote. They will be lost.")
                }
            } else {
                HStack { ProgressView().controlSize(.small); Text("Checking where its commits are…").font(.caption) }
            }
            TaskStatusView(state: task)
            HStack(spacing: 12) {
                Button("Cancel", action: cancel).disabled(task.isRunning)
                Button("Delete", role: .destructive) {
                    if (lost ?? 0) > 0 { confirm = true } else { Task { await run() } }
                }
                .buttonStyle(.borderedProminent).tint(.red)
                .disabled(lost == nil || task.isRunning)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.top, 4)
        }
        .padding(16)
        .background(Color.red.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
        .confirmAlert("Delete \(item.name)?", isPresented: $confirm,
                      message: "\(lost ?? 0) commit\((lost ?? 0) == 1 ? "" : "s") will be lost.",
                      word: item.name, action: "Delete") { Task { await run() } }
        .task { lost = await GitService.unpushedCount(path, branch: item.name) }
    }

    private func run() async {
        guard !RepositoriesState.shared.manager.isProtected(item.name, in: repo) else { return }
        task = .running("Deleting…")
        let errs = await GitService.deleteLocal(path, [item.name])
        if errs.isEmpty { done("Deleted \(item.name)") } else { task = .failed(errs.joined(separator: "\n")) }
    }
}

// MARK: - Remote branches

private struct RemoteListPanel: View {
    let repo: Repository
    let remotes: [GitRemote]
    let branches: [GitBranch]
    let localNames: Set<String>
    let close: () -> Void
    let select: (GitBranch) -> Void
    @AppStorage("repositories.remotePanel.remote") private var remote = ""
    @State private var search = ""
    @State private var cursor: Int?

    private var current: String { remotes.contains { $0.name == remote } ? remote : remotes.first?.name ?? "" }
    private var shown: [GitBranch] {
        branches.filter { $0.remote == current && (search.isEmpty || $0.shortName.localizedCaseInsensitiveContains(search)) }
            .sorted { $0.date > $1.date }
    }

    var body: some View {
        SidePanel(icon: "network", title: "Remote branches",
                  subtitle: "As of the last fetch. Click one for its actions.", close: close) {
            HStack(spacing: 10) {
                if remotes.count > 1 {
                    Picker("", selection: Binding(get: { current }, set: { remote = $0; cursor = nil })) {
                        ForEach(remotes) { r in Text("\(r.name)  \(branches.filter { $0.remote == r.name }.count)").tag(r.name) }
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                SearchBox(text: $search, prompt: "Search \(current)", autoFocus: true,
                          onMove: { cursor = stepIndex(cursor, by: $0, count: shown.count) },
                          onSubmit: { if let c = cursor, shown.indices.contains(c) { select(shown[c]) } else if let f = shown.first { select(f) } },
                          onEscape: close)
                    .onChange(of: search) { _, _ in cursor = nil }
            }
            PanelSection(search.isEmpty ? "Newest first" : "\(shown.count) match\(shown.count == 1 ? "" : "es")") {
                InfoBox {
                    ForEach(Array(shown.enumerated()), id: \.element.name) { i, b in
                        if i > 0 { Divider() }
                        HStack(spacing: 8) {
                            Text(b.shortName).font(.system(.callout, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                            if localNames.contains(b.shortName) { ChipRow(chips: [("local", .accentColor)]) }
                            Spacer(minLength: 8)
                            Text(b.date.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated)))
                                .font(.caption.monospacedDigit()).foregroundColor(.secondary)
                            Image(systemName: "chevron.right").font(.caption2).foregroundColor(.secondary.opacity(0.5))
                        }
                        .padding(.horizontal, 14).frame(minHeight: 42)
                        .background(cursor == i ? Color.accentColor.opacity(0.18) : .clear)
                        .contentShape(Rectangle())
                        .pointerStyle(.link).onTapGesture { select(b) }
                    }
                    if shown.isEmpty { Text("No branches").foregroundColor(.secondary).padding(14) }
                }
            }
        }
    }
}

private struct RemoteBranchPanel: View {
    let repo: Repository
    let branch: GitBranch
    let hasLocal: Bool
    let close: () -> Void
    let back: () -> Void
    let reload: () -> Void
    let open: (BranchPanel) -> Void
    @State private var task = TaskState.idle

    private var path: String { repo.path ?? "" }
    private var prot: Bool { RepositoriesState.shared.manager.isProtected(branch.shortName, in: repo) }

    var body: some View {
        SidePanel(icon: "network", title: branch.shortName, subtitle: "On \(branch.remote ?? "a remote")",
                  back: back, close: close) {
            ChipRow(chips: [
                branch.isMerged ? ("Merged", .green) : nil,
                prot ? ("Protected", .orange) : nil,
            ].compactMap { $0 })
            InfoBox {
                infoLine("Full name", branch.name, mono: true)
                Divider()
                infoLine("Local copy", hasLocal ? "Yes" : "None", color: hasLocal ? .primary : .secondary)
                Divider()
                infoLine("Last commit", branch.date.formatted(.relative(presentation: .named)))
            }
            ActionTiles {
                    ActionTile("Check Out", "arrow.right.circle", disabled: task.isRunning) {
                        Task { await runTask($task, "Checking out…") { try await GitService.checkout(path, branch); reload(); return "Checked out \(branch.shortName)" } }
                    }
                    if !hasLocal {
                        ActionTile("Make Local", "plus.square", disabled: task.isRunning) {
                            Task { await runTask($task, "Creating…") { try await GitService.createLocal(path, from: branch); reload(); return "Created local \(branch.shortName)" } }
                        }
                    }
                    ActionTile("Look Around", "eye", disabled: task.isRunning) {
                        Task { await runTask($task, "Checking out…") { try await GitService.checkoutDetached(path, branch); reload(); return "Now on \(branch.name) without a branch" } }
                    }
                    ActionTile("Branch", "arrow.triangle.branch") { open(.newBranch(branch.name)) }
                    ActionTile("Copy", "doc.on.doc") { copyToPasteboard(branch.name); task = .done("Copied \(branch.name)") }
                }
            TaskStatusView(state: task)
            RecentCommits(path: path, ref: branch.ref)
        }
    }
}

// MARK: - Tasks

private struct NewBranchPanel: View {
    let repo: Repository
    let branches: [GitBranch]
    let close: () -> Void
    let done: (String) -> Void
    @State private var start: String
    @State private var name = ""
    @State private var checkout = true
    @State private var task = TaskState.idle

    init(repo: Repository, branches: [GitBranch], start: String, close: @escaping () -> Void, done: @escaping (String) -> Void) {
        self.repo = repo; self.branches = branches; self.close = close; self.done = done
        _start = State(initialValue: start)
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespaces) }
    private var exists: Bool { branches.contains { !$0.isRemote && $0.shortName == trimmed } }
    /// Checked-out branch and the usual base branches, when they exist.
    private var quick: [String] {
        var out: [String] = []
        if let c = branches.first(where: \.isCurrent) { out.append(c.name) }
        for n in ["main", "master", "develop", "origin/main", "origin/master", "origin/develop"]
            where branches.contains(where: { $0.name == n }) && !out.contains(n) && out.count < 4 { out.append(n) }
        return out
    }

    var body: some View {
        SidePanel(icon: "plus", color: .green, title: "New branch", subtitle: "From any local or remote branch.", close: close) {
            InfoBox {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Name").font(.callout).foregroundColor(.secondary)
                    InputField("feature/LPVR-1234-short-name", text: $name, mono: true)
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    Text("Start from").font(.callout).foregroundColor(.secondary)
                    BranchSelector(branches: branches, selection: $start)
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                Divider()
                CheckRow(on: checkout, toggle: { checkout.toggle() }) {
                    Text("Check it out after creating").font(.callout)
                    Spacer()
                }
            }
            if exists { Notice("A local branch with this name exists.") }
            Button {
                Task {
                    await runTask($task, "Creating \(trimmed)…") {
                        try await GitService.createBranch(repo.path ?? "", name: trimmed, from: start, checkout: checkout)
                        return "Created \(trimmed) from \(start)"
                    }
                    if case .done = task { done(trimmed) }
                }
            } label: { Label("Create Branch", systemImage: "plus") }
            .buttonStyle(.borderedProminent).frame(maxWidth: .infinity, alignment: .trailing)
            .disabled(trimmed.isEmpty || exists || task.isRunning)
            TaskStatusView(state: task)
        }
    }
}

/// What git printed, shown under a task.
struct OutputLog: View {
    let text: String
    var body: some View {
        if !text.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Log").font(.caption.weight(.semibold)).foregroundColor(.secondary)
                ScrollView {
                    Text(text).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                }
                .frame(maxHeight: 240)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }
}

/// Pull the checked-out branch. Used by Branches and Overview.
struct PullPanel: View {
    let repo: Repository
    let branch: String?
    let upstream: String?
    let stateText: String?
    let close: () -> Void
    let reload: () -> Void
    @State private var task = TaskState.idle
    @State private var log = ""

    var body: some View {
        SidePanel(icon: "arrow.down", title: "Pull", subtitle: branch.map { "Into \($0)" } ?? "No branch checked out", close: close) {
            if branch != nil {
                InfoBox {
                    infoLine("Branch", branch!, mono: true)
                    Divider()
                    infoLine("From", upstream ?? "None", mono: upstream != nil, color: upstream == nil ? .secondary : .primary)
                    if let stateText { Divider(); infoLine("State", stateText) }
                }
            }
            if branch != nil && upstream == nil {
                Notice("Can't pull: this branch isn't published yet. Push it first.")
            } else {
                Text("Gets new commits from the upstream branch. Fast-forward only: if both sides have new commits, it stops and changes nothing, so no merge commit is made.")
                    .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Button {
                log = "Checking VPN…\n$ git pull --ff-only\n"
                Task {
                    await runTask($task, "Pulling…") {
                        do {
                            let out = try await GitService.pull(repo.path ?? "")
                            log += (out.isEmpty ? "Already up to date." : out) + "\n"
                            reload()
                            return out.isEmpty || out.contains("Already up to date") ? "Up to date" : "Pulled new commits"
                        } catch { log += error.localizedDescription + "\n"; throw error }
                    }
                }
            } label: { Label("Pull", systemImage: "arrow.down") }
            .buttonStyle(.borderedProminent).frame(maxWidth: .infinity, alignment: .trailing)
            .disabled(upstream == nil || task.isRunning)
            TaskStatusView(state: task)
            OutputLog(text: log)
        }
    }
}

/// Push the checked-out branch to a remote. Used by Branches and Overview.
struct PushPanel: View {
    let repo: Repository
    let branch: String?
    let upstream: String?
    let stateText: String?
    let remotes: [String]
    let close: () -> Void
    let reload: () -> Void
    @State private var remote = ""
    @State private var task = TaskState.idle
    @State private var log = ""

    var body: some View {
        SidePanel(icon: "arrow.up", title: "Push", subtitle: branch.map { "Send \($0) to a remote" } ?? "No branch checked out", close: close) {
            if branch != nil {
                InfoBox {
                    infoLine("Branch", branch!, mono: true)
                    Divider()
                    infoLine("Upstream", upstream ?? "None yet", mono: upstream != nil, color: upstream == nil ? .secondary : .primary)
                    if let stateText { Divider(); infoLine("State", stateText) }
                    Divider()
                    infoRow("Push to") {
                        Picker("Push to", selection: $remote) { ForEach(remotes, id: \.self) { Text($0).tag($0) } }
                            .labelsHidden().fixedSize()
                    }
                }
                Text(upstream == nil ? "The first push also makes this remote the branch's upstream."
                                     : "Pushes new commits. Rejected if the remote has commits you don't have: pull first.")
                    .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Button {
                let b = branch!, r = remote
                log = "Checking VPN…\n$ git push -u \(r) \(b)\n"
                Task {
                    await runTask($task, "Pushing to \(r)…") {
                        do {
                            let out = try await GitService.pushBranch(repo.path ?? "", b, to: r)
                            log += (out.isEmpty ? "Done." : out) + "\n"
                            reload()
                            return out.contains("Everything up-to-date") ? "Nothing new to push" : "Pushed to \(r)"
                        } catch { log += error.localizedDescription + "\n"; throw error }
                    }
                }
            } label: { Label("Push", systemImage: "arrow.up") }
            .buttonStyle(.borderedProminent).frame(maxWidth: .infinity, alignment: .trailing)
            .disabled(branch == nil || remote.isEmpty || task.isRunning)
            TaskStatusView(state: task)
            OutputLog(text: log)
        }
        .onAppear {
            let up = upstream?.components(separatedBy: "/").first
            remote = up.flatMap { u in remotes.first { $0 == u } } ?? remotes.first(where: { $0 == "origin" }) ?? remotes.first ?? ""
        }
    }
}

/// Fetch picked remotes. Used by Branches and Overview.
struct FetchPanel: View {
    let repo: Repository
    let remoteList: [GitRemote]
    private var remotes: [String] { remoteList.map(\.name) }

    init(repo: Repository, remotes: [GitRemote], close: @escaping () -> Void, reload: @escaping () -> Void) {
        self.repo = repo; self.remoteList = remotes; self.close = close; self.reload = reload
    }
    let close: () -> Void
    let reload: () -> Void
    @State private var picked: Set<String> = []
    @State private var task = TaskState.idle
    @State private var log = ""

    var body: some View {
        SidePanel(icon: "arrow.down.circle", title: "Fetch", subtitle: "Get the latest branches and tags. Nothing is pushed and your files don't change.", close: close) {
            InfoBox {
                ForEach(Array(remoteList.enumerated()), id: \.offset) { n, rm in
                    if n > 0 { Divider() }
                    let on = picked.contains(rm.name)
                    HStack(spacing: 10) {
                        CheckBox(on: on)
                        Text(rm.name).font(.callout.weight(.medium))
                        Spacer(minLength: 12)
                        Text(URL(string: rm.fetchURL)?.path ?? rm.fetchURL)
                            .font(.system(.caption, design: .monospaced)).foregroundColor(.secondary)
                            .lineLimit(1).truncationMode(.head)
                        if VPN.needsVPN(rm.fetchURL) { ChipRow(chips: [("VPN", .secondary)]) }
                    }
                    .padding(.horizontal, 14)
                    .frame(minHeight: 40)
                    .contentShape(Rectangle())
                    .pointerStyle(.link).onTapGesture { if on { picked.remove(rm.name) } else { picked.insert(rm.name) } }
                }
            }
            Text("Branches deleted on a remote are removed here too.").font(.caption).foregroundColor(.secondary)
            Button {
                let list = remotes.filter(picked.contains)
                log = ""
                Task {
                    await runTask($task, "Fetching \(list.joined(separator: ", "))…") {
                        let r = await GitService.fetchWithLog(repo.path ?? "", remotes: list) { log = $0 }
                        reload()
                        if !r.errors.isEmpty { throw GitService.err(r.errors.joined(separator: "\n")) }
                        return "Fetched \(list.joined(separator: ", "))"
                    }
                }
            } label: { Label("Fetch \(picked.count == remotes.count ? "All" : "\(picked.count)")", systemImage: "arrow.down.circle") }
            .buttonStyle(.borderedProminent).frame(maxWidth: .infinity, alignment: .trailing)
            .disabled(picked.isEmpty || task.isRunning)
            TaskStatusView(state: task)
            OutputLog(text: log)
        }
        .task(id: remotes) { if picked.isEmpty { picked = Set(remotes) } }
    }
}

private struct TidyUpPanel: View {
    let repo: Repository
    let items: [BranchItem]
    let base: String?
    let close: () -> Void
    let reload: () -> Void
    @State private var picked: Set<String> = []
    @State private var unpushed: [String: Int] = [:]
    @State private var loaded = false
    @State private var confirm = false
    @State private var task = TaskState.idle

    private var manager: RepositoryManager { RepositoriesState.shared.manager }
    private var candidates: [BranchItem] {
        items.filter { !$0.isCurrent && !manager.isProtected($0.name, in: repo) && ($0.isMerged || $0.gone) }
    }
    private var risky: [String] { picked.filter { (unpushed[$0] ?? 0) > 0 }.sorted() }

    var body: some View {
        SidePanel(icon: "paintbrush", color: .orange, title: "Tidy up branches",
                  subtitle: "Merged into \(base ?? "the default branch") or deleted on the remote. Protected and checked-out branches are skipped.",
                  close: close) {
            if !loaded { ProgressView().frame(maxWidth: .infinity) }
            else if candidates.isEmpty { Notice("Nothing to tidy up.", color: .green, icon: "checkmark.circle.fill") }
            else {
                let all = picked.count == candidates.count
                InfoBox {
                    CheckRow(on: all, toggle: { picked = all ? [] : Set(candidates.map(\.name)) }) {
                        Text("\(picked.count) of \(candidates.count) picked").font(.callout.weight(.medium))
                        Spacer()
                    }
                    ForEach(candidates) { i in
                        Divider()
                        let on = picked.contains(i.name)
                        CheckRow(on: on, toggle: { if on { picked.remove(i.name) } else { picked.insert(i.name) } }) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(i.name).font(.system(.callout, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                                Text(i.isMerged ? "Merged" : "Deleted on the remote").font(.caption).foregroundColor(.secondary)
                            }
                            Spacer(minLength: 8)
                            if let u = unpushed[i.name], u > 0 { ChipRow(chips: [("\(u) not pushed", .orange)]) }
                        }
                    }
                }
                if !risky.isEmpty {
                    Notice("\(risky.count) picked branch\(risky.count == 1 ? " has" : "es have") commits on no remote. They will be lost.")
                }
                Button(role: .destructive) { confirm = true } label: { Label("Delete \(picked.count) Branch\(picked.count == 1 ? "" : "es")", systemImage: "trash") }
                    .buttonStyle(.borderedProminent).tint(.red).frame(maxWidth: .infinity, alignment: .trailing)
                    .disabled(picked.isEmpty || task.isRunning)
                TaskStatusView(state: task)
                if case .done = task {
                    Button("Compact in Storage to Get the Space Back") { RepositoriesState.shared.openTab = "Storage" }
                        .buttonStyle(.link).frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
        .confirmAlert("Delete \(picked.count) branch\(picked.count == 1 ? "" : "es")?", isPresented: $confirm,
                      message: risky.isEmpty ? "Every commit is on a remote. Copies on the remote stay."
                                             : "\(risky.joined(separator: ", ")) \(risky.count == 1 ? "has" : "have") commits on no remote. Those commits will be lost.",
                      word: risky.isEmpty ? nil : "delete", action: "Delete") {
            let list = picked.sorted()
            Task {
                await runTask($task, "Deleting \(list.count) branches…") {
                    let errs = await GitService.deleteLocal(repo.path ?? "", list)
                    reload()
                    if !errs.isEmpty { throw GitService.err(errs.joined(separator: "\n")) }
                    return "Deleted \(list.count) branches."
                }
                picked = []
            }
        }
        .task {
            for i in candidates { unpushed[i.name] = await GitService.unpushedCount(repo.path ?? "", branch: i.name) }
            picked = Set(candidates.filter { (unpushed[$0.name] ?? 0) == 0 }.map(\.name))
            loaded = true
        }
    }
}

private struct ProtectedPanel: View {
    let repo: Repository
    let close: () -> Void
    let reload: () -> Void
    @State private var global = RepositoriesState.shared.manager.protectedPatterns.joined(separator: "\n")
    @State private var task = TaskState.idle

    private var manager: RepositoryManager { RepositoriesState.shared.manager }

    var body: some View {
        let own = manager.repo(repo.id)?.protectedBranches ?? []
        return SidePanel(icon: "lock", color: .orange, title: "Protected branches",
                         subtitle: "Never deleted from DevDash: not one by one, not by Tidy Up or Free Up Space.", close: close) {
            PanelSection("Every repository") {
                CodeEditor(text: $global, highlighter: { _ in })
                    .frame(height: 140)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.12)))
                Text("One per line. release/* covers every branch under release/.").font(.caption).foregroundColor(.secondary)
            }
            Button("Save") {
                manager.protectedPatterns = global.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                task = .done("Saved")
                reload()
            }
            .buttonStyle(.borderedProminent)
            .frame(maxWidth: .infinity, alignment: .trailing)
            TaskStatusView(state: task)
            PanelSection("Only in \(repo.name)") {
                InfoBox {
                    if own.isEmpty { Text("None. Use Protect on a branch to add one.").foregroundColor(.secondary).padding(14) }
                    ForEach(own, id: \.self) { b in
                        if b != own.first { Divider() }
                        HStack(spacing: 10) {
                            Image(systemName: "lock.fill").font(.caption).foregroundColor(.orange)
                            Text(b).font(.system(.callout, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button("Unprotect") { manager.setProtected(b, false, in: repo); reload() }.buttonStyle(.link)
                        }
                        .padding(.horizontal, 14).frame(minHeight: 40)
                    }
                }
            }
        }
    }
}

/// One button showing the picked branch. Click: a searchable list grouped by Local and each remote, newest first.
/// Keys: type to search, Up/Down to move, Return to pick, Esc to close.
struct BranchSelector: View {
    let branches: [GitBranch]
    @Binding var selection: String
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 8) {
                Image(systemName: "arrow.triangle.branch").foregroundColor(.secondary)
                Text(selection).font(.system(.callout, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                Spacer()
                Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundColor(.secondary)
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(Color(NSColor.textBackgroundColor).opacity(0.6), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(open ? Color.accentColor : Color.primary.opacity(0.18), lineWidth: open ? 1.5 : 1))
            .contentShape(Rectangle())
            .pointerStyle(.link)
        }
        .buttonStyle(.plain)
        .popover(isPresented: $open, arrowEdge: .bottom) {
            BranchPickerList(branches: branches, selection: $selection) { open = false }
        }
    }
}

/// The branch list used in every branch popover: scope tabs (All, Local, each remote) with counts, search,
/// newest first, keys (Up/Down, Return picks, Esc closes). Pick one, or several with check boxes.
struct BranchPickerList: View {
    let branches: [GitBranch]
    @Binding var picked: Set<String>
    let multi: Bool
    let close: () -> Void
    var onChange: () -> Void = {}
    @State private var search = ""
    /// "All", "Local" or a remote name.
    @State private var scope = "All"
    @State private var cursor = 0

    /// Pick one branch; closes on pick.
    init(branches: [GitBranch], selection: Binding<String>, close: @escaping () -> Void) {
        self.branches = branches
        _picked = Binding(get: { [selection.wrappedValue] }, set: { if let n = $0.first { selection.wrappedValue = n } })
        self.multi = false
        self.close = close
    }

    /// Pick any number of branches; stays open.
    init(branches: [GitBranch], picked: Binding<Set<String>>, close: @escaping () -> Void, onChange: @escaping () -> Void) {
        self.branches = branches
        _picked = picked
        self.multi = true
        self.close = close
        self.onChange = onChange
    }

    private var remoteNames: [String] { Set(branches.compactMap(\.remote)).sorted() }
    private var scopes: [String] { ["All", "Local"] + remoteNames }

    private func inScope(_ b: GitBranch, _ sc: String) -> Bool {
        sc == "All" || (sc == "Local" ? !b.isRemote : b.remote == sc)
    }
    private var matching: [GitBranch] { branches.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) } }
    private func count(_ sc: String) -> Int { matching.filter { inScope($0, sc) }.count }

    private var groups: [(String, [GitBranch])] {
        let match = matching.filter { inScope($0, scope) }
        var out: [(String, [GitBranch])] = []
        let local = match.filter { !$0.isRemote }.sorted { $0.date > $1.date }
        if !local.isEmpty { out.append(("Local", local)) }
        for r in remoteNames {
            let list = match.filter { $0.remote == r }.sorted { $0.date > $1.date }
            if !list.isEmpty { out.append((r, list)) }
        }
        return out
    }
    private var flat: [GitBranch] { groups.flatMap(\.1) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Picker("", selection: $scope) {
                    ForEach(scopes, id: \.self) { sc in Text("\(sc)  \(count(sc))").tag(sc) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                SearchBox(text: $search, prompt: "Search", autoFocus: true,
                          onMove: { cursor = stepIndex(cursor, by: $0, count: flat.count) ?? 0 },
                          onSubmit: pickCursor,
                          onEscape: close)
            }
            if multi {
                HStack(spacing: 10) {
                    Text(picked.isEmpty ? "Showing all branches" : "\(picked.count) picked").font(.callout).foregroundColor(.secondary)
                    Spacer()
                    if !search.isEmpty || scope != "All" {
                        Button("Pick \(flat.count) shown") { picked.formUnion(flat.map(\.name)); onChange() }.disabled(flat.isEmpty)
                    }
                    Button("Show All") { picked = []; onChange() }.disabled(picked.isEmpty)
                }
                .controlSize(.regular)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2, pinnedViews: [.sectionHeaders]) {
                        ForEach(groups, id: \.0) { title, list in
                            Section {
                                ForEach(list) { b in itemRow(b).id(b.name) }
                            } header: {
                                if scope == "All" && groups.count > 1 {
                                    Text(title).font(.caption.weight(.semibold)).foregroundColor(.secondary)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.top, 10).padding(.bottom, 4).padding(.horizontal, 8)
                                        .background(Color(NSColor.windowBackgroundColor))
                                }
                            }
                        }
                        if groups.isEmpty { Text("No branch matches").foregroundColor(.secondary).padding(10) }
                    }
                }
                .onChange(of: cursor) { _, c in if flat.indices.contains(c) { proxy.scrollTo(flat[c].name) } }
            }
            .frame(height: 380)
        }
        .padding(14)
        .frame(width: 560)
        .onAppear {
            // Single pick: start in the scope of the current pick, on it.
            if !multi, let n = picked.first, let b = branches.first(where: { $0.name == n }) {
                scope = b.remote ?? "Local"
                cursor = flat.firstIndex { $0.name == n } ?? 0
            }
        }
        .onChange(of: search) { _, _ in cursor = 0 }
        .onChange(of: scope) { _, _ in cursor = 0 }
    }

    private func itemRow(_ b: GitBranch) -> some View {
        let isCursor = flat.indices.contains(cursor) && flat[cursor].name == b.name
        let on = picked.contains(b.name)
        return HStack(spacing: 8) {
            if multi {
                CheckBox(on: on, size: 16)
            } else {
                Image(systemName: "checkmark").font(.caption.weight(.semibold)).foregroundColor(.accentColor)
                    .opacity(on ? 1 : 0).frame(width: 14)
            }
            Text(b.remote == nil ? b.name : b.shortName).font(.system(.callout, design: .monospaced))
                .lineLimit(1).truncationMode(.middle)
            if b.isCurrent { ChipRow(chips: [("checked out", .accentColor)]) }
            Spacer(minLength: 8)
            Text(b.date.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated)))
                .font(.caption).foregroundColor(.secondary)
        }
        .padding(.vertical, 8).padding(.horizontal, 8)
        .background(isCursor ? Color.accentColor.opacity(0.22) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onHover { if $0, let i = flat.firstIndex(where: { $0.name == b.name }) { cursor = i } }
        .pointerStyle(.link).onTapGesture { pick(b) }
    }

    private func pick(_ b: GitBranch) {
        if multi {
            if picked.contains(b.name) { picked.remove(b.name) } else { picked.insert(b.name) }
            onChange()
        } else {
            picked = [b.name]
            close()
        }
    }

    private func pickCursor() {
        guard flat.indices.contains(cursor) else { return }
        pick(flat[cursor])
    }
}

/// Small coloured status chips.
struct ChipRow: View {
    let chips: [(String, Color)]
    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(chips.enumerated()), id: \.offset) { _, c in
                Text(c.0).font(.caption.weight(.medium)).foregroundColor(c.1)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(c.1.opacity(0.13), in: Capsule())
            }
        }
    }
}

/// A wrapping row of action tiles.
struct ActionTiles<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 80, maximum: 96), spacing: 10)], alignment: .center, spacing: 10) { content() }
            .frame(maxWidth: .infinity)
    }
}

/// Icon with a short label under it.
struct ActionTile: View {
    let title: String
    let icon: String
    var tint: Color?
    var disabled = false
    let action: () -> Void

    init(_ title: String, _ icon: String, tint: Color? = nil, disabled: Bool = false, action: @escaping () -> Void) {
        self.title = title; self.icon = icon; self.tint = tint; self.disabled = disabled; self.action = action
    }

    var body: some View {
        Button(action: action) { ActionTileLabel(title: title, icon: icon, tint: tint) }
            .buttonStyle(.plain)
            .disabled(disabled)
            .opacity(disabled ? 0.4 : 1)
    }
}

/// A tile that opens a small list of choices. Looks the same as ActionTile.
struct ActionMenuTile: View {
    let title: String
    let icon: String
    let options: [String]
    let pick: (Int) -> Void
    @State private var open = false

    init(_ title: String, _ icon: String, options: [String], pick: @escaping (Int) -> Void) {
        self.title = title; self.icon = icon; self.options = options; self.pick = pick
    }

    var body: some View {
        Button { open = true } label: { ActionTileLabel(title: title, icon: icon, tint: nil) }
            .buttonStyle(.plain)
            .popover(isPresented: $open, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(options.enumerated()), id: \.offset) { i, o in
                        MenuRow(title: o) { open = false; pick(i) }
                    }
                }
                .padding(6)
                .frame(minWidth: 160)
            }
    }
}

private struct MenuRow: View {
    let title: String
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Text(title).font(.callout)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(hover ? Color.accentColor.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
            .onHover { hover = $0 }
            .pointerStyle(.link).onTapGesture(perform: action)
    }
}

private struct ActionTileLabel: View {
    let title: String
    let icon: String
    let tint: Color?
    @State private var hover = false

    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 16)).frame(height: 20)
            Text(title).font(.caption2).lineLimit(1).fixedSize()
        }
        .padding(.horizontal, 8)
        .foregroundColor(tint ?? .primary)
        .frame(maxWidth: .infinity, minHeight: 52)
        .background((tint ?? .primary).opacity(hover ? 0.14 : 0.07), in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .pointerStyle(.link)
        .onHover { hover = $0 }
    }
}
