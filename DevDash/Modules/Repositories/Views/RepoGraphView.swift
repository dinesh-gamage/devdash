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
    @State private var details = ""

    private var path: String { repo.path ?? "" }
    static let rowHeight: CGFloat = 24
    static let laneWidth: CGFloat = 14
    static let maxDrawnLanes = 24

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(rows) { r in
                        CommitRowView(row: r, lanes: min(lanes, Self.maxDrawnLanes), remotes: remoteNames, selected: r.commit.hash == selected,
                                      dimmed: !matches(r.commit))
                            .onTapGesture { select(r.commit.hash) }
                    }
                }
            }
            .overlay { if loading && rows.isEmpty { ProgressView() } }
            if selected != nil {
                Divider()
                ScrollView {
                    Text(details).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                }
                .frame(height: 200)
            }
        }
        .task { await load() }
    }

    private var remoteNames: Set<String> { Set(branches.compactMap(\.remote)) }

    private func matches(_ c: GitCommit) -> Bool {
        search.isEmpty || c.subject.localizedCaseInsensitiveContains(search) || c.author.localizedCaseInsensitiveContains(search)
            || c.hash.hasPrefix(search.lowercased()) || c.refs.contains { $0.localizedCaseInsensitiveContains(search) }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            Button { showPicker.toggle() } label: {
                HStack(spacing: 4) {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                    Text(picked.isEmpty ? "All branches" : picked.count == 1 ? picked.first! : "\(picked.count) branches").lineLimit(1)
                    Image(systemName: "chevron.down").font(.caption2)
                }
            }
            .popover(isPresented: $showPicker, arrowEdge: .bottom) {
                BranchPicker(branches: branches, picked: $picked) { reload() }
            }
            .fixedSize()
            Toggle("Local only", isOn: $localOnly).toggleStyle(.checkbox).fixedSize().disabled(!picked.isEmpty)
                .onChange(of: localOnly) { _, _ in reload() }
            Picker("", selection: $limit) {
                ForEach([100, 500, 2000, 5000], id: \.self) { Text("\($0) commits").tag($0) }
            }
            .labelsHidden().fixedSize()
            .onChange(of: limit) { _, _ in reload() }
            TextField("Find commit, author, hash", text: $search).textFieldStyle(.roundedBorder).frame(minWidth: 120, maxWidth: 240)
            Spacer(minLength: 8)
            if loading { ProgressView().controlSize(.small) }
            VariantButton(icon: "arrow.clockwise", variant: .secondary, tooltip: "Reload") { reload() }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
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
        if selected == hash { selected = nil; return }
        selected = hash
        details = ""
        Task { details = await GitService.show(path, hash) }
    }
}

private struct CommitRowView: View {
    let row: GraphRow
    let lanes: Int
    let remotes: Set<String>
    let selected: Bool
    let dimmed: Bool

    static let palette: [Color] = [.blue, .orange, .green, .pink, .purple, .teal, .yellow, .red, .mint, .indigo, .cyan, .brown]

    var body: some View {
        HStack(spacing: 8) {
            Canvas { ctx, size in draw(ctx, size) }
                .frame(width: CGFloat(lanes) * RepoGraphView.laneWidth + 6, height: RepoGraphView.rowHeight)
            ForEach(row.commit.refs.prefix(4), id: \.self) { RefBadge(ref: $0, remotes: remotes) }
            Text(row.commit.subject).font(.callout).lineLimit(1)
            Spacer(minLength: 8)
            Text(row.commit.author).font(.caption).foregroundColor(.secondary).lineLimit(1).frame(width: 130, alignment: .trailing)
            Text(row.commit.date, format: .dateTime.day().month().year().hour().minute())
                .font(.caption.monospacedDigit()).foregroundColor(.secondary).frame(width: 130, alignment: .trailing)
            Text(row.commit.hash.prefix(8)).font(.system(.caption, design: .monospaced)).foregroundColor(.secondary)
        }
        .padding(.trailing, 16)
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
            ctx.stroke(path, with: .color(color(s.lane)), lineWidth: 1.6)
        }
        guard row.col < lanes else { return }
        let r: CGFloat = 4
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
            .font(.caption2.weight(.medium))
            .lineLimit(1)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(color.opacity(0.18), in: RoundedRectangle(cornerRadius: 4))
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
            TextField("Search branches", text: $search).textFieldStyle(.roundedBorder)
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
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(shown) { b in
                        Toggle(isOn: Binding(get: { picked.contains(b.name) }, set: {
                            if $0 { picked.insert(b.name) } else { picked.remove(b.name) }
                            onChange()
                        })) {
                            HStack(spacing: 6) {
                                Text(b.name).font(.system(.callout, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                                if b.isCurrent { Badge("current", variant: .primary) }
                                if b.isRemote { Text(b.remote ?? "").font(.caption2).foregroundColor(.secondary) }
                            }
                        }
                        .toggleStyle(.checkbox)
                    }
                    if shown.isEmpty { Text("No branch matches").font(.caption).foregroundColor(.secondary) }
                }
            }
            .frame(height: 320)
        }
        .padding(12)
        .frame(width: 380)
    }
}
