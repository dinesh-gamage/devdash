//
//  RepoGraphView.swift
//  DevDash
//
//  Commit graph across branches, like a git desktop app. Lanes are laid out once per load (GraphLayout),
//  each row draws its own lane segments, so scrolling stays cheap.
//

import SwiftUI

struct GraphSegment: Hashable {
    enum Y: Hashable { case top, center, bottom }
    let x1: Int, y1: Y, x2: Int, y2: Y, lane: Int
}

struct GraphRow: Identifiable, Hashable {
    var id: String { commit.hash }
    let commit: GitCommit
    let col: Int
    let segments: [GraphSegment]
}

enum GraphLayout {
    /// Commits must be in topo order (children before parents). Lanes are never compacted, only freed,
    /// so a lane keeps its column from row to row.
    static func layout(_ commits: [GitCommit]) -> (rows: [GraphRow], lanes: Int) {
        var lanes: [String?] = []
        var rows: [GraphRow] = []
        var maxLanes = 1
        rows.reserveCapacity(commits.count)
        for c in commits {
            let incoming = lanes
            var col = lanes.firstIndex { $0 == c.hash } ?? -1
            if col < 0 {
                if let free = lanes.firstIndex(where: { $0 == nil }) { col = free } else { lanes.append(nil); col = lanes.count - 1 }
            }
            var segs: [GraphSegment] = []
            for (i, h) in incoming.enumerated() {
                guard let h else { continue }
                segs.append(h == c.hash ? GraphSegment(x1: i, y1: .top, x2: col, y2: .center, lane: i)
                                        : GraphSegment(x1: i, y1: .top, x2: i, y2: .bottom, lane: i))
            }
            for i in lanes.indices where lanes[i] == c.hash { lanes[i] = nil }
            for (pi, p) in c.parents.enumerated() {
                let k: Int
                if let existing = lanes.firstIndex(where: { $0 == p }) { k = existing }
                else if pi == 0, lanes[col] == nil { k = col; lanes[col] = p }
                else if let free = lanes.firstIndex(where: { $0 == nil }) { k = free; lanes[k] = p }
                else { lanes.append(p); k = lanes.count - 1 }
                segs.append(GraphSegment(x1: col, y1: .center, x2: k, y2: .bottom, lane: k))
            }
            while let last = lanes.last, last == nil { lanes.removeLast() }
            maxLanes = max(maxLanes, lanes.count, col + 1)
            rows.append(GraphRow(commit: c, col: col, segments: segs))
        }
        return (rows, maxLanes)
    }
}

struct RepoGraphView: View {
    let repo: Repository
    @ObservedObject private var state = RepositoriesState.shared
    @State private var rows: [GraphRow] = []
    @State private var lanes = 1
    @State private var branches: [GitBranch] = []
    @State private var picked: Set<String> = []        // branch names; empty = all
    @State private var localOnly = false
    @State private var limit = 100
    @State private var showPicker = false
    @State private var search = ""
    @State private var loading = false
    @State private var selected: String?
    @State private var fullDiff: CommitDiffRequest?

    private var path: String { repo.path ?? "" }
    static let rowHeight: CGFloat = 36
    static let laneWidth: CGFloat = 18
    static let maxDrawnLanes = 24

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            HStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(rows) { r in
                                CommitRowView(row: r, lanes: min(lanes, Self.maxDrawnLanes), remotes: remoteNames, selected: r.commit.hash == selected,
                                              dimmed: !matches(r.commit), compact: selected != nil)
                                    .id(r.commit.hash)
                                    .pointerStyle(.link).onTapGesture { select(r.commit.hash) }
                            }
                        }
                    }
                    .listKeys(move: move, enter: { if selected == nil { move(1) } }, escape: closePanel)
                    .onChange(of: selected) { _, h in if let h { withAnimation { proxy.scrollTo(h, anchor: .center) } } }
                }
                .overlay { if loading && rows.isEmpty { ProgressView() } }
                if let selected {
                    Divider()
                    CommitPanel(repo: repo, hash: selected, close: { withAnimation(.easeInOut(duration: 0.18)) { self.selected = nil } },
                                reload: { Task { await load() } },
                                openFull: { req in withAnimation(.easeInOut(duration: 0.18)) { fullDiff = req } })
                        .id(selected)
                        .frame(width: 460)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
        }
        .overlay {
            if let req = fullDiff {
                CommitDiffViewer(repo: repo, request: req) { withAnimation(.easeInOut(duration: 0.18)) { fullDiff = nil } }
                    .transition(.opacity)
            }
        }
        .task {
            await load()
            if let h = state.graphCommit { state.graphCommit = nil; selected = h }
        }
    }

    private var remoteNames: Set<String> { Set(branches.compactMap(\.remote)) }

    /// Up/Down: next commit (only matches while searching).
    private func move(_ by: Int) {
        let list = rows.map(\.commit).filter(matches).map(\.hash)
        let i = selected.flatMap { list.firstIndex(of: $0) }
        if let j = stepIndex(i, by: by, count: list.count) { selected = list[j] }
    }

    private func closePanel() { withAnimation(.easeInOut(duration: 0.18)) { selected = nil } }

    private func matches(_ c: GitCommit) -> Bool {
        search.isEmpty || c.subject.localizedCaseInsensitiveContains(search) || c.author.localizedCaseInsensitiveContains(search)
            || c.hash.hasPrefix(search.lowercased()) || c.refs.contains { $0.localizedCaseInsensitiveContains(search) }
    }

    /// Search on the left (it is what you use most), filters grouped on the right, reload last.
    private var toolbar: some View {
        HStack(spacing: 12) {
            SearchBox(text: $search, prompt: "Find commit, author, hash", shortcut: true,
                      onMove: move, onSubmit: { if selected == nil { move(1) } }, onEscape: closePanel)
                .frame(minWidth: 220, maxWidth: 380)
            if !search.isEmpty {
                Text("\(rows.filter { matches($0.commit) }.count) found").font(.callout).foregroundColor(.secondary).fixedSize()
            }
            Spacer(minLength: 12)
            HStack(spacing: 0) {
                Button { showPicker.toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.triangle.branch")
                        Text(picked.isEmpty ? "All branches" : picked.count == 1 ? picked.first! : "\(picked.count) branches")
                            .lineLimit(1).truncationMode(.middle).frame(maxWidth: 200)
                        Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundColor(.secondary)
                    }
                    .padding(.horizontal, 12).frame(height: 34)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).pointerStyle(.link)
                .tip("Pick which branches to show")
                .popover(isPresented: $showPicker, arrowEdge: .bottom) {
                    BranchPicker(branches: branches, picked: $picked) { reload() }
                }
                groupDivider
                HStack(spacing: 8) {
                    CheckBox(on: localOnly, size: 16)
                    Text("Local only")
                }
                .padding(.horizontal, 12).frame(height: 34)
                .contentShape(Rectangle())
                .pointerStyle(.link).onTapGesture { if picked.isEmpty { localOnly.toggle() } }
                .opacity(picked.isEmpty ? 1 : 0.4)
                .tip(picked.isEmpty ? "Hide remote-only branches" : "Off while branches are picked")
                .onChange(of: localOnly) { _, _ in reload() }
                groupDivider
                Menu {
                    ForEach([100, 500, 2000, 5000], id: \.self) { n in
                        Button { limit = n } label: { if n == limit { Label("\(n) commits", systemImage: "checkmark") } else { Text("\(n) commits") } }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "clock.arrow.circlepath")
                        Text("\(limit) commits")
                        Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundColor(.secondary)
                    }
                    .padding(.horizontal, 12).frame(height: 34)
                    .contentShape(Rectangle())
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .pointerStyle(.link)
                .tip("How many commits to load")
                .onChange(of: limit) { _, _ in reload() }
            }
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 9))
            .fixedSize()
            ZStack {
                if loading { ProgressView().controlSize(.small) }
                else { VariantButton(icon: "arrow.clockwise", variant: .secondary, tooltip: "Reload") { reload() } }
            }
            .frame(width: 34)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var groupDivider: some View {
        Rectangle().fill(Color.primary.opacity(0.12)).frame(width: 1, height: 18)
    }

    private func reload() { Task { await load() } }

    private func load() async {
        guard repo.isCloned else { return }
        loading = true
        if branches.isEmpty { branches = await GitService.branches(path).branches }
        let commits = await GitService.log(path, refs: picked.sorted(), localOnly: localOnly, limit: limit)
        let laid = await Task.detached { GraphLayout.layout(commits) }.value
        rows = laid.rows
        lanes = laid.lanes
        loading = false
    }

    private func select(_ hash: String) {
        withAnimation(.easeInOut(duration: 0.18)) { selected = selected == hash ? nil : hash }
    }
}

private struct CommitRowView: View {
    let row: GraphRow
    let lanes: Int
    let remotes: Set<String>
    let selected: Bool
    let dimmed: Bool
    var compact = false

    static let palette: [Color] = [.blue, .orange, .green, .pink, .purple, .teal, .yellow, .red, .mint, .indigo, .cyan, .brown]

    var body: some View {
        HStack(spacing: 10) {
            Canvas { ctx, size in draw(ctx, size) }
                .frame(width: CGFloat(lanes) * RepoGraphView.laneWidth + 8, height: RepoGraphView.rowHeight)
            ForEach(row.commit.refs.prefix(compact ? 2 : 4), id: \.self) { RefBadge(ref: $0, remotes: remotes) }
            Text(row.commit.subject).font(.callout).lineLimit(1)
            Spacer(minLength: 12)
            if !compact {
                Text(row.commit.author).font(.caption).foregroundColor(.secondary).lineLimit(1).frame(width: 140, alignment: .trailing)
                Text(row.commit.date.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated)))
                    .font(.caption.monospacedDigit()).foregroundColor(.secondary).frame(width: 90, alignment: .trailing)
                    .tip(row.commit.date.formatted(date: .abbreviated, time: .shortened))
                Text(row.commit.hash.prefix(8)).font(.system(.caption, design: .monospaced)).foregroundColor(.secondary.opacity(0.7))
                    .frame(width: 70, alignment: .trailing)
            }
        }
        .padding(.leading, 8).padding(.trailing, 20)
        .frame(height: RepoGraphView.rowHeight)
        .background(selected ? Color.accentColor.opacity(0.18) : .clear)
        .opacity(dimmed ? 0.3 : 1)
        .contentShape(Rectangle())
        .contextMenu {
            Button("Copy Hash") { copyToPasteboard(row.commit.hash) }
            Button("Copy Subject") { copyToPasteboard(row.commit.subject) }
        }
    }

    private func x(_ lane: Int) -> CGFloat { CGFloat(lane) * RepoGraphView.laneWidth + RepoGraphView.laneWidth / 2 + 3 }
    private func y(_ p: GraphSegment.Y, _ h: CGFloat) -> CGFloat { switch p { case .top: 0; case .center: h / 2; case .bottom: h } }
    private func color(_ lane: Int) -> Color { Self.palette[lane % Self.palette.count] }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize) {
        let h = size.height
        for s in row.segments where s.x1 < lanes && s.x2 < lanes {
            let p1 = CGPoint(x: x(s.x1), y: y(s.y1, h)), p2 = CGPoint(x: x(s.x2), y: y(s.y2, h))
            var path = Path()
            path.move(to: p1)
            if p1.x == p2.x { path.addLine(to: p2) } else {
                let mid = (p1.y + p2.y) / 2
                path.addCurve(to: p2, control1: CGPoint(x: p1.x, y: mid), control2: CGPoint(x: p2.x, y: mid))
            }
            ctx.stroke(path, with: .color(color(s.lane)), lineWidth: 2)
        }
        guard row.col < lanes else { return }
        let r: CGFloat = 5
        let dot = Path(ellipseIn: CGRect(x: x(row.col) - r, y: h / 2 - r, width: r * 2, height: r * 2))
        if row.commit.parents.count > 1 {
            ctx.fill(dot, with: .color(Color(NSColor.windowBackgroundColor)))
            ctx.stroke(dot, with: .color(color(row.col)), lineWidth: 1.8)
        } else {
            ctx.fill(dot, with: .color(color(row.col)))
        }
    }
}

/// HEAD -> main, origin/main, tag: v1.2
private struct RefBadge: View {
    let ref: String
    let remotes: Set<String>
    var body: some View {
        let isTag = ref.hasPrefix("tag: ")
        let isHead = ref.hasPrefix("HEAD")
        let text = ref.replacingOccurrences(of: "tag: ", with: "").replacingOccurrences(of: "HEAD -> ", with: "▸ ")
        let isRemote = !isTag && !isHead && text.split(separator: "/").first.map { remotes.contains(String($0)) } == true
        let color: Color = isTag ? .yellow : isHead ? .accentColor : isRemote ? .secondary : .green
        return Text(text)
            .font(.caption.weight(.medium))
            .lineLimit(1)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(color.opacity(0.18), in: RoundedRectangle(cornerRadius: 5))
            .foregroundColor(color == .secondary ? .secondary : color)
    }
}

/// Searchable branch list with checkboxes. Empty selection means all branches.
private struct BranchPicker: View {
    let branches: [GitBranch]
    @Binding var picked: Set<String>
    let onChange: () -> Void
    @State private var search = ""

    private var shown: [GitBranch] {
        let list = branches.sorted { ($0.isRemote ? 1 : 0, $0.name) < ($1.isRemote ? 1 : 0, $1.name) }
        return search.isEmpty ? list : list.filter { $0.name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SearchBox(text: $search, prompt: "Search branches", autoFocus: true)
            HStack {
                Button("All branches") { picked = []; onChange() }.disabled(picked.isEmpty)
                Spacer()
                if !search.isEmpty {
                    Button("Select \(shown.count) shown") { picked.formUnion(shown.map(\.name)); onChange() }.disabled(shown.isEmpty)
                }
            }
            .buttonStyle(.link)
            .font(.caption)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(shown) { b in
                        let on = picked.contains(b.name)
                        CheckRow(on: on, toggle: {
                            if on { picked.remove(b.name) } else { picked.insert(b.name) }
                            onChange()
                        }) {
                            Text(b.name).font(.system(.callout, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                            if b.isCurrent { ChipRow(chips: [("checked out", .accentColor)]) }
                            Spacer(minLength: 0)
                        }
                    }
                    if shown.isEmpty { Text("No branch matches").font(.caption).foregroundColor(.secondary) }
                }
            }
            .frame(height: 320)
        }
        .padding(14)
        .frame(width: 440)
    }
}

// MARK: - Full diff

struct CommitDiffRequest {
    let hash: String
    let parent: String?
    let title: String
    let files: [GitChange]
    let file: String
}

/// A commit's changed files as a tree with the diff beside it, laid over the whole Graph tab. Esc closes.
private struct CommitDiffViewer: View {
    let repo: Repository
    let request: CommitDiffRequest
    let close: () -> Void
    @State private var selected = ""
    @State private var diff = ""
    @State private var collapsed: Set<String> = []

    private var path: String { repo.path ?? "" }
    private var nodes: [ChangeNode] { ChangeNode.flatten(request.files, collapsed: collapsed) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "doc.text.magnifyingglass").font(.title3).foregroundColor(.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(request.title).font(.headline).lineLimit(1)
                    Text("\(request.hash.prefix(8)) · \(request.files.count) file\(request.files.count == 1 ? "" : "s") changed")
                        .font(.caption).foregroundColor(.secondary)
                }
                Spacer()
                Button { close() } label: { Label("Close", systemImage: "xmark") }
                    .keyboardShortcut(.escape, modifiers: [])
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            Divider()
            HSplitView {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(nodes) { node($0).id($0.id) }
                        }
                        .padding(.vertical, 4)
                    }
                    .listKeys(move: move, escape: close)
                    .onChange(of: selected) { _, id in withAnimation { proxy.scrollTo(id) } }
                }
                .frame(minWidth: 240, idealWidth: 320, maxWidth: 460)
                VStack(spacing: 0) {
                    HStack {
                        Text(selected).font(.system(.callout, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                        Spacer()
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    Divider()
                    DiffText(text: diff).id(selected)
                }
                .frame(minWidth: 300, maxWidth: .infinity)
            }
        }
        .background(Color(NSColor.windowBackgroundColor))
        .onAppear { selected = request.file }
        .task(id: selected) {
            guard !selected.isEmpty else { return }
            diff = ""
            diff = await GitService.commitFileDiff(path, request.hash, parent: request.parent, file: selected)
        }
    }

    private func move(_ by: Int) {
        let files = nodes.compactMap(\.change?.path)
        guard !files.isEmpty else { return }
        let i = files.firstIndex(of: selected) ?? -1
        selected = files[max(0, min(files.count - 1, i + by))]
    }

    private func node(_ n: ChangeNode) -> some View {
        let isSel = n.change?.path == selected
        return HStack(spacing: 8) {
            if let c = n.change {
                Image(systemName: "doc").font(.caption).foregroundColor(.secondary).frame(width: 10)
                Text(n.name).font(.callout).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 6)
                StatusLetter(change: c)
            } else {
                Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundColor(.secondary)
                    .rotationEffect(.degrees(collapsed.contains(n.id) ? 0 : 90)).frame(width: 10)
                Image(systemName: "folder").foregroundColor(.secondary).font(.caption)
                Text(n.name).font(.callout).foregroundColor(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 6)
                Text("\(n.files.count)").font(.caption).foregroundColor(.secondary.opacity(0.7))
            }
        }
        .padding(.leading, CGFloat(n.depth) * 16 + 10)
        .padding(.trailing, 10)
        .frame(minHeight: 30)
        .background(isSel ? Color.accentColor.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
        .pointerStyle(.link).onTapGesture {
            if let c = n.change { selected = c.path }
            else if collapsed.contains(n.id) { collapsed.remove(n.id) } else { collapsed.insert(n.id) }
        }
        .contextMenu {
            if n.change != nil { Button("Copy Path") { copyToPasteboard(n.id) } }
        }
    }
}

// MARK: - Commit panel

/// Details of one commit: message, who and when, pushed or not, branches that contain it, changed files with diffs.
private struct CommitPanel: View {
    let repo: Repository
    let hash: String
    let close: () -> Void
    let reload: () -> Void
    let openFull: (CommitDiffRequest) -> Void
    @State private var info: GitService.CommitInfo?
    @State private var task = TaskState.idle
    @State private var openFile: String?
    @State private var diff = ""
    @State private var showBranch = false
    @State private var webBase: URL?

    private var path: String { repo.path ?? "" }

    var body: some View {
        SidePanel(icon: "smallcircle.filled.circle", title: info.map { firstLine($0.message) } ?? String(hash.prefix(8)),
                  subtitle: info.map { "\($0.author) · \($0.date.formatted(date: .abbreviated, time: .shortened))" }, close: close) {
            if let info {
                ChipRow(chips: [
                    info.isPushed ? ("On a remote", .green) : ("Not pushed", .orange),
                    info.parents.count > 1 ? ("Merge", .purple) : nil,
                ].compactMap { $0 })
                ActionTiles {
                    ActionTile("Copy Hash", "number") { copyToPasteboard(info.hash); task = .done("Copied \(info.hash.prefix(8))") }
                    ActionTile("Copy Message", "text.quote") { copyToPasteboard(info.message); task = .done("Copied the message") }
                    if !info.files.isEmpty {
                        ActionTile("View Changes", "doc.text.magnifyingglass") { openFull(request(info, file: info.files[0].path)) }
                    }
                    ActionTile("Branch", "arrow.triangle.branch") { showBranch = true }
                    ActionTile("Look Around", "eye", disabled: task.isRunning) {
                        Task { await runTask($task, "Checking out…") { _ = try await GitService.check(path, ["switch", "--detach", info.hash]); reload(); return "Now on \(info.hash.prefix(8)) without a branch" } }
                    }
                    if let web = webBase, info.isPushed {
                        ActionTile("Open Online", "safari") { NSWorkspace.shared.open(web.appendingPathComponent("commit").appendingPathComponent(info.hash)) }
                    }
                }
                TaskStatusView(state: task)
                InfoBox {
                    infoLine("Hash", String(info.hash.prefix(12)), mono: true)
                    Divider()
                    infoLine("Author", info.author)
                    Divider()
                    infoLine("Date", info.date.formatted(date: .abbreviated, time: .shortened))
                    if info.parents.count > 1 { Divider(); infoLine("Parents", "\(info.parents.count) (merge)") }
                }
                if info.message.contains("\n") {
                    FoldBox("Full message") {
                        Divider()
                        Text(info.message).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                    }
                }
                let branchCount = info.localBranches.count + info.remoteBranches.count + info.tags.count
                FoldBox("Branches with this commit", count: branchCount, startOpen: true) {
                    if branchCount == 0 { Divider(); Text("None").foregroundColor(.secondary).padding(14) }
                    if !info.localBranches.isEmpty { Divider(); names("This Mac", info.localBranches) }
                    if !info.remoteBranches.isEmpty { Divider(); names("Remotes", info.remoteBranches) }
                    if !info.tags.isEmpty { Divider(); names("Tags", info.tags) }
                }
                FoldBox(info.parents.count > 1 ? "Files changed (vs first parent)" : "Files changed", count: info.files.count, startOpen: true) {
                    ForEach(info.files, id: \.path) { f in
                        Divider()
                        VStack(alignment: .leading, spacing: 0) {
                            HStack(spacing: 10) {
                                Text(f.code).font(.caption.monospaced().weight(.bold)).foregroundColor(color(f.code))
                                    .frame(width: 18, height: 18)
                                    .background(color(f.code).opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text((f.path as NSString).lastPathComponent).font(.callout).lineLimit(1).truncationMode(.middle)
                                    let dir = (f.path as NSString).deletingLastPathComponent
                                    if !dir.isEmpty {
                                        Text(dir).font(.caption).foregroundColor(.secondary).lineLimit(1).truncationMode(.head)
                                    }
                                }
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.right").font(.caption2).foregroundColor(.secondary)
                                    .rotationEffect(.degrees(openFile == f.path ? 90 : 0))
                            }
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .contentShape(Rectangle())
                            .pointerStyle(.link).onTapGesture { toggle(f.path) }
                            if openFile == f.path {
                                HStack {
                                    Spacer()
                                    Button { openFull(request(info, file: f.path)) } label: {
                                        Label("Full View", systemImage: "arrow.up.left.and.arrow.down.right")
                                    }
                                    .controlSize(.small)
                                }
                                .padding(.horizontal, 14).padding(.bottom, 6)
                                DiffText(text: diff).frame(height: 280)
                                    .background(.quaternary.opacity(0.3))
                            }
                        }
                    }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .sheet(isPresented: $showBranch) {
            CommitBranchSheet(repo: repo, hash: hash) { name in task = .done("Created \(name)"); reload() }
        }
        .task {
            info = await GitService.commitInfo(path, hash)
            webBase = await GitService.remotes(path).first(where: { $0.name == "origin" })?.webURL
        }
    }

    private func firstLine(_ s: String) -> String { s.components(separatedBy: "\n").first ?? s }

    private func request(_ info: GitService.CommitInfo, file: String) -> CommitDiffRequest {
        CommitDiffRequest(hash: info.hash, parent: info.parents.first, title: firstLine(info.message),
                          files: info.files.map { GitChange(path: $0.path, oldPath: nil, code: $0.code) }, file: file)
    }

    private func names(_ label: String, _ list: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.caption.weight(.semibold)).foregroundColor(.secondary)
            FlowLayout(spacing: 6) {
                ForEach(list.prefix(20), id: \.self) { n in
                    Text(n).font(.system(.caption, design: .monospaced))
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 5))
                }
                if list.count > 20 { Text("+\(list.count - 20) more").font(.caption).foregroundColor(.secondary) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
    }

    private func color(_ code: String) -> Color {
        switch code { case "A": .green; case "D": .red; case "R": .purple; default: .accentColor }
    }

    private func toggle(_ file: String) {
        if openFile == file { openFile = nil; return }
        openFile = file
        diff = ""
        Task { diff = await GitService.commitFileDiff(path, hash, parent: info?.parents.first, file: file) }
    }
}

/// Name a new branch that starts at a commit.
private struct CommitBranchSheet: View {
    @Environment(\.dismiss) private var dismiss
    let repo: Repository
    let hash: String
    let done: (String) -> Void
    @State private var name = ""
    @State private var checkout = true
    @State private var error: String?

    var body: some View {
        SheetForm("New Branch", subtitle: "Starts at commit \(hash.prefix(8)).", width: 600) {
            FormField(label: "Name") { InputField("feature/LPVR-1234-short-name", text: $name, mono: true) }
            InfoBox {
                CheckRow(on: checkout, toggle: { checkout.toggle() }) { Text("Check it out after creating"); Spacer(minLength: 0) }
            }
            if let error { Notice(error, color: .red) }
        } footer: {
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Create") {
                let n = name.trimmingCharacters(in: .whitespaces)
                Task {
                    do { try await GitService.createBranch(repo.path ?? "", name: n, from: hash, checkout: checkout); done(n); dismiss() }
                    catch { self.error = error.localizedDescription }
                }
            }
            .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }
}
