//
//  JarvisModule.swift
//  DevDash
//
//  Jarvis, the voice assistant. Sidebar = two pages: Conversation and Settings.
//  ⌥J opens Jarvis from any app (registered in HotKeys).
//

import SwiftUI
import AVFoundation
import Combine

struct JarvisModule: DevDashModule {
    let id = "jarvis"
    let name = "Jarvis"
    let icon = "waveform.circle"
    let description = "Voice assistant: talk to DevDash"
    let accentColor = Color.blue

    func makeSidebarView() -> AnyView { AnyView(JarvisSidebarView()) }
    func makeDetailView() -> AnyView { AnyView(JarvisDetailView()) }

    var backupFileName: String { "jarvis.json" }
    func exportForBackup() async throws -> Data { Data("{}".utf8) }   // nothing to back up yet; the key stays in the vault
}

enum JarvisPage: String, CaseIterable, Identifiable {
    case conversation, todos, settings
    var id: String { rawValue }
    var title: String {
        switch self { case .conversation: "Conversation"; case .todos: "Todos"; case .settings: "Settings" }
    }
    var icon: String {
        switch self { case .conversation: "bubble.left.and.bubble.right"; case .todos: "checklist"; case .settings: "gearshape" }
    }
}

struct JarvisSidebarView: View {
    @AppStorage("jarvis.page") private var page: JarvisPage = .conversation
    @ObservedObject private var session = JarvisSession.shared

    var body: some View {
        ModuleSidebarList(
            toolbarButtons: [ToolbarButtonConfig(icon: "waveform", help: "Talk to Jarvis (⌥J)") { session.toggle() }],
            items: JarvisPage.allCases,
            emptyState: EmptyStateConfig(icon: "waveform.circle", title: "Jarvis", subtitle: ""),
            selectedItem: Binding(get: { page }, set: { if let p = $0 { page = p } })
        ) { p, selected in
            ModuleSidebarListItem(icon: .image(systemName: p.icon, color: .blue), title: p.title, subtitle: subtitle(p),
                                  isSelected: selected) { page = p }
        }
        .onAppear { AppTheme.AccentColor.shared.set(.blue) }
    }

    private func subtitle(_ p: JarvisPage) -> String {
        switch p {
        case .conversation: session.history.isEmpty ? "⌥J from any app" : "\(session.history.count) lines"
        case .todos: JarvisReminders.shared.open.isEmpty ? "Todos and reminders" : "\(JarvisReminders.shared.open.count) open"
        case .settings: session.hasKey ? (WakeListener.shared.status == .listening ? "Hey Jarvis on · \(session.voice)" : "Gemini · \(session.voice)") : "Add your Gemini key"
        }
    }
}

struct JarvisDetailView: View {
    @AppStorage("jarvis.page") private var page: JarvisPage = .conversation

    var body: some View {
        switch page {
        case .conversation: JarvisConversationView()
        case .todos: JarvisTodosView()
        case .settings: JarvisSettingsView()
        }
    }
}

// MARK: - Conversation

struct JarvisConversationView: View {
    @ObservedObject private var session = JarvisSession.shared
    @State private var text = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 16) {
                JarvisReactor(phase: session.phase == .off ? .listening : session.phase, mic: session.micLevel, voice: session.voiceLevel)
                    .frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Jarvis").font(.title2.weight(.semibold))
                    ChipRow(chips: [(phaseText, phaseColor), ("⌥J", .secondary), (session.voice, .secondary)])
                }
                Spacer()
                HStack(spacing: 10) {
                    settingsTile(session.isActive ? "Stop" : "Talk", session.isActive ? "stop.circle" : "waveform",
                                 tint: session.isActive ? .red : nil) { session.toggle() }
                    settingsTile("Clear", "trash", disabled: session.history.isEmpty) { session.clearHistory() }
                }
            }
            .padding(.horizontal, 24).padding(.vertical, 20)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if session.history.isEmpty {
                            Text("Press ⌥J and talk. What you say and what Jarvis says shows here.")
                                .foregroundColor(.secondary).padding(.top, 20)
                        }
                        ForEach(session.history) { line in bubble(line).id(line.id) }
                    }
                    .padding(.horizontal, 24).padding(.bottom, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: session.history.last?.text) { _, _ in
                    if let id = session.history.last?.id { proxy.scrollTo(id, anchor: .bottom) }
                }
            }

            Divider()
            HStack(spacing: 10) {
                TextField("Type to Jarvis", text: $text).textFieldStyle(.app)
                    .onSubmit { session.send(text: text); text = "" }
                Button("Send") { session.send(text: text); text = "" }
                    .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(.horizontal, 24).padding(.vertical, 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(NSColor.windowBackgroundColor))
    }

    @ViewBuilder
    private func bubble(_ line: JarvisSession.Line) -> some View {
        switch line.who {
        case .you:
            HStack { Spacer(minLength: 80)
                Text(line.text.isEmpty ? "…" : line.text).padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Color.accentColor.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
                    .textSelection(.enabled)
            }
        case .jarvis:
            HStack { Text(line.text.isEmpty ? "…" : line.text).padding(.horizontal, 12).padding(.vertical, 8)
                    .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
                    .textSelection(.enabled)
                Spacer(minLength: 80)
            }
        case .note:
            Text(line.text).font(.callout).foregroundColor(.red)
        case .action:
            Label(line.text, systemImage: "checkmark.circle").font(.callout).foregroundColor(.green)
        }
    }

    private var phaseText: String {
        switch session.phase {
        case .off: "Closed"
        case .connecting: "Connecting"
        case .listening: "Listening"
        case .speaking: "Speaking"
        case .working: "Working"
        case .failed: "Error"
        }
    }

    private var phaseColor: Color {
        switch session.phase {
        case .off: .secondary
        case .failed: .red
        case .working: .orange
        default: .blue
        }
    }
}
