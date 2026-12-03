//
//  RepoRemotesView.swift
//  DevDash
//
//  Remotes of a repository: URLs, open in browser, add, remove.
//

import SwiftUI
import AppKit

struct RepoRemotesView: View {
    let repo: Repository
    @ObservedObject private var state = RepositoriesState.shared
    @State private var remotes: [GitRemote] = []
    @State private var newName = ""
    @State private var newURL = ""
    @State private var toRemove: GitRemote?

    private var path: String { repo.path ?? "" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if remotes.isEmpty { Text("No remotes. This repository is local only.").foregroundColor(.secondary) }
                ForEach(remotes) { r in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(r.name).font(AppTheme.h3)
                            Spacer()
                            if let web = r.webURL {
                                VariantButton(icon: "safari", variant: .secondary, tooltip: "Open \(web.absoluteString)") { NSWorkspace.shared.open(web) }
                            }
                            VariantButton(icon: "trash", variant: .danger, tooltip: "Remove remote") { toRemove = r }
                        }
                        url("Fetch", r.fetchURL)
                        if r.pushURL != r.fetchURL { url("Push", r.pushURL) }
                    }
                    .padding(12)
                    .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Add remote").font(AppTheme.h3)
                    HStack {
                        TextField("upstream", text: $newName).textFieldStyle(.roundedBorder).frame(width: 140)
                        TextField("git@github.com:org/repo.git", text: $newURL).textFieldStyle(.roundedBorder)
                        VariantButton("Add", icon: "plus", variant: .primary) { Task { await add() } }
                            .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty || newURL.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                .padding(.top, 8)
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task { remotes = await GitService.remotes(path) }
        .alert("Remove remote '\(toRemove?.name ?? "")'?", isPresented: Binding(get: { toRemove != nil }, set: { if !$0 { toRemove = nil } })) {
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) { Task { await remove() } }
        } message: {
            Text("Only the link in this clone is removed, with its remote-tracking branches. Nothing changes on the server.")
        }
    }

    private func url(_ label: String, _ value: String) -> some View {
        HStack(spacing: 8) {
            Text(label).font(.caption).foregroundColor(.secondary).frame(width: 40, alignment: .leading)
            Text(value).font(.system(.callout, design: .monospaced)).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
            Button { copyToPasteboard(value) } label: { Image(systemName: "doc.on.doc") }.buttonStyle(.plain).foregroundColor(.secondary)
        }
    }

    private func add() async {
        do {
            _ = try await GitService.check(path, ["remote", "add", "--", newName.trimmingCharacters(in: .whitespaces), newURL.trimmingCharacters(in: .whitespaces)])
            newName = ""; newURL = ""
        } catch { state.alertQueue.enqueue(title: "Couldn't Add Remote", message: error.localizedDescription) }
        remotes = await GitService.remotes(path)
    }

    private func remove() async {
        guard let r = toRemove else { return }
        do { _ = try await GitService.check(path, ["remote", "remove", r.name]) } catch {
            state.alertQueue.enqueue(title: "Couldn't Remove Remote", message: error.localizedDescription)
        }
        remotes = await GitService.remotes(path)
    }
}
