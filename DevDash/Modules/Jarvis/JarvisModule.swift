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
                TextField("Type to Jarvis", text: $text).textFieldStyle(.roundedBorder)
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

// MARK: - Settings

struct JarvisSettingsView: View {
    @ObservedObject private var session = JarvisSession.shared
    @ObservedObject private var wake = WakeListener.shared
    @State private var keyText = ""
    @State private var models: [String] = []
    @State private var loadingModels = false
    @State private var modelError: String?
    @State private var micStatus = AVCaptureDevice.authorizationStatus(for: .audio)

    var body: some View {
        SettingsPage(
            "Jarvis settings",
            icon: "gearshape",
            chips: [(session.hasKey ? "Key saved" : "No key", session.hasKey ? .green : .orange),
                    ("Free tier", .secondary), (session.model, .secondary)],
            line: "Jarvis talks through Gemini Live. A free Google AI Studio key is enough. Nothing runs while Jarvis is closed."
        ) {
            settingsTile("Talk", "waveform", disabled: !session.hasKey) { session.toggle() }
            settingsTile("Get Key", "key") { open("https://aistudio.google.com/apikey") }
            settingsTile("Limits", "gauge.with.dots.needle.33percent") { open("https://ai.google.dev/gemini-api/docs/rate-limits") }
            settingsTile("Logs", "doc.text.magnifyingglass") {
                try? FileManager.default.createDirectory(at: JarvisLog.dir, withIntermediateDirectories: true)
                NSWorkspace.shared.open(JarvisLog.dir)
            }
        } content: {
            SettingsSection("Gemini API key",
                            note: "Create one at aistudio.google.com/apikey without billing, so it stays on the free tier. It is kept in the DevDash vault.") {
                if session.hasKey {
                    Button("Remove", role: .destructive) { session.removeKey(); models = [] }
                }
            } content: {
                HStack(spacing: 10) {
                    SecureField(session.hasKey ? "Saved. Paste a new key to replace it." : "Paste your key", text: $keyText)
                        .textFieldStyle(.roundedBorder)
                    Button("Save") {
                        try? session.saveKey(keyText)
                        keyText = ""
                        Task { await loadModels() }
                    }
                    .disabled(keyText.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }

            SettingsSection("Model", note: "Only Live models (voice in, voice out) are listed. They come from your key, so they are the ones you can use.") {
                Button { Task { await loadModels() } } label: {
                    if loadingModels { ProgressView().controlSize(.small) } else { Text("Refresh") }
                }
                .disabled(!session.hasKey || loadingModels)
            } content: {
                if let modelError { Text(modelError).font(.callout).foregroundColor(.red) }
                SearchPicker(items: (models.contains(session.model) ? models : [session.model] + models).map { PickItem(id: $0, title: $0) },
                             selection: Binding(get: { session.model }, set: { session.model = $0; session.objectWillChange.send() }),
                             icon: "cpu", mono: true, minWidth: 320)
            }

            SettingsSection("Voice", note: "Used from the next conversation.") {
                SearchPicker(items: GeminiCatalog.voices.map { PickItem(id: $0, title: $0, detail: $0 == "Charon" ? "Deep, calm" : nil) },
                             selection: Binding(get: { session.voice }, set: { session.voice = $0; session.objectWillChange.send() }),
                             icon: "person.wave.2", minWidth: 320)
            }

            JarvisLookSection()

            SettingsSection("Hey Jarvis",
                            note: "Listens in the background with Apple's on-device speech. It only works while someone is talking, and nothing leaves your Mac. Say \"Hey Jarvis\" or \"Hey Jarvis, what's on today?\"") {
                Toggle("", isOn: Binding(get: { wake.enabled }, set: { wake.setEnabled($0) }))
                    .toggleStyle(.switch).labelsHidden()
            } content: {
                Picker("Speech engine", selection: Binding(get: { wake.engineChoice },
                                                           set: { wake.engineChoice = $0; wake.pause(); wake.resume() })) {
                    Text("Classic (knows the name Jarvis)").tag("classic")
                    Text("New (Apple SpeechAnalyzer)").tag("new")
                }
                .pickerStyle(.segmented).fixedSize()
                .disabled(!wake.enabled)
                HStack(spacing: 10) {
                    ChipRow(chips: [(wakeText, wakeColor)])
                    if wake.status == .needsPermission {
                        Button("Allow Microphone and Speech") { wake.requestPermissionAndStart() }
                    }
                }
            }

            JarvisUsageSection()

            JarvisHealthSection()

            JarvisMemorySection()

            SettingsSection("Microphone", note: "Jarvis uses the mic only while it is open. Echo cancellation lets you talk over it.") {
                if micStatus != .authorized {
                    Button("Allow") {
                        Task {
                            _ = await WakeListener.askMic()
                            micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
                        }
                    }
                }
            } content: {
                ChipRow(chips: [(micText, micStatus == .authorized ? .green : .orange)])
                Toggle("Use the Mac's built-in mic when headphones or earbuds are on", isOn: Binding(
                    get: { wake.preferBuiltIn },
                    set: { wake.preferBuiltIn = $0; wake.objectWillChange.send(); wake.pause(); wake.resume() }))
                Text("Earbud mics often send little or no sound, and using them drops the earbuds into low-quality call mode. With this on, Jarvis hears you through the Mac and talks through your headphones.")
                    .font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .task { if session.hasKey && models.isEmpty { await loadModels() } }
    }

    private var wakeText: String {
        switch wake.status {
        case .off: wake.enabled ? "Paused while Jarvis is open" : "Off"
        case .needsPermission: "Needs microphone and speech access"
        case .preparing: "Starting"
        case .listening: "Listening for \"Hey Jarvis\""
        case .failed(let why): why
        }
    }

    private var wakeColor: Color {
        switch wake.status {
        case .listening: .green
        case .needsPermission, .preparing: .orange
        case .failed: .red
        case .off: .secondary
        }
    }

    private var micText: String {
        switch micStatus {
        case .authorized: "Allowed"
        case .denied, .restricted: "Blocked. Allow DevDash in System Settings › Privacy › Microphone."
        default: "Not asked yet"
        }
    }

    private func loadModels() async {
        guard let key = session.loadKey() else { return }
        loadingModels = true
        defer { loadingModels = false }
        do {
            models = try await GeminiCatalog.liveModels(apiKey: key)
            modelError = models.isEmpty ? "This key has no Live models." : nil
            if !models.isEmpty && !models.contains(session.model) {
                session.model = models.first { $0.contains("3.8-live") } ?? models.first { $0.contains("live") } ?? models[0]
                session.objectWillChange.send()
            }
        } catch {
            JarvisLog.write("models", "list failed: \(error.localizedDescription)")
            modelError = error.localizedDescription
        }
    }

    private func open(_ url: String) { if let u = URL(string: url) { NSWorkspace.shared.open(u) } }
}

/// Facts Jarvis was asked to remember, and the conversation history. Stored on this Mac only.
struct JarvisMemorySection: View {
    @ObservedObject private var memory = JarvisMemory.shared
    @State private var confirmClear = false
    @State private var typed = ""

    var body: some View {
        SettingsSection("Memory",
                        note: "Say \"remember that…\" or \"forget…\". Jarvis searches this only when you ask about the past. Each new conversation starts with just a short summary of the last one. Kept on this Mac; conversations for 30 days.") {
            HStack(spacing: 8) {
                Button("Open Folder") { NSWorkspace.shared.open(JarvisMemory.dir) }
                Button("Clear Conversations") { typed = ""; confirmClear = true }
                    .sheet(isPresented: $confirmClear) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Delete all saved conversations?").font(.headline)
                            Text("This removes \(memory.lineCount) conversation lines and every summary. Saved facts stay. It cannot be undone.")
                                .font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                            Text("Type delete to confirm.").font(.callout)
                            TextField("delete", text: $typed).textFieldStyle(.roundedBorder)
                            HStack {
                                Spacer()
                                Button("Cancel") { confirmClear = false }.keyboardShortcut(.cancelAction)
                                Button("Delete Conversations", role: .destructive) {
                                    memory.clearConversations(); confirmClear = false
                                }
                                .disabled(typed.trimmingCharacters(in: .whitespaces).lowercased() != "delete")
                            }
                        }
                        .padding(20).frame(width: 380)
                    }
            }
        } content: {
            ChipRow(chips: [("\(memory.facts.count) facts", .blue), ("\(memory.lineCount) conversation lines", .gray)])
            if memory.facts.isEmpty {
                Text("Nothing saved yet.").font(.callout).foregroundColor(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(memory.facts.reversed()) { f in
                        HStack(alignment: .top, spacing: 8) {
                            Text(f.text).font(.callout).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                            Text(f.date.formatted(date: .abbreviated, time: .omitted)).font(.caption).foregroundColor(.secondary)
                            Button { memory.delete(f.id) } label: { Image(systemName: "trash") }
                                .buttonStyle(.borderless).foregroundColor(.red).tip("Forget this")
                        }
                    }
                }
            }
        }
    }
}

/// Preview of each piece of the HUD, with no mic and no Gemini.
struct JarvisLookSection: View {
    @ObservedObject private var preview = JarvisPreview.shared
    @ObservedObject private var session = JarvisSession.shared

    var body: some View {
        SettingsSection("Look",
                        note: "The HUD sits in the middle of the screen; windows are arranged around it. Preview one piece at a time, without the mic or Gemini.") {
            if preview.active { Button("Stop Preview") { preview.stop() } }
        } content: {
            HStack(spacing: 6) {
                ForEach(JarvisPreview.Part.allCases) { p in
                    Button(p.title) { preview.show(p) }
                        .buttonStyle(.bordered)
                        .tint(preview.part == p ? .blue : nil)
                }
            }
            .disabled(session.isActive)
        }
    }
}

/// What Jarvis used today and this week, counted by DevDash.
struct JarvisUsageSection: View {
    @ObservedObject private var usage = JarvisUsage.shared

    var body: some View {
        let t = usage.today
        SettingsSection("Usage",
                        note: "Counted by DevDash from Gemini's own reports. Google does not share the remaining free limits through the API; they are on AI Studio's usage page.") {
            Button("AI Studio Usage") { NSWorkspace.shared.open(JarvisUsage.limitsURL) }
        } content: {
            ChipRow(chips: [
                ("\(t.tokens.formatted()) tokens today", .blue),
                ("\(t.conversations) conversations", .gray),
                ("\(t.seconds / 60) min", .gray),
                (t.refusals == 0 ? "no free-limit refusals" : "\(t.refusals) free-limit refusals", t.refusals == 0 ? .green : .orange),
            ])
        }
    }
}

// MARK: - Todos

struct JarvisTodosView: View {
    @ObservedObject private var r = JarvisReminders.shared
    @State private var text = ""
    @State private var withTime = false
    @State private var due = Date().addingTimeInterval(3600)

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "checklist").font(.title2).foregroundColor(.blue)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Todos").font(.title2.weight(.semibold))
                    Text("Say \"Hey Jarvis, remind me at 3 to call Sam\" or add one here. Reminders show in the middle of the screen when due.")
                        .font(.callout).foregroundColor(.secondary)
                }
            }
            HStack(spacing: 8) {
                TextField("New todo", text: $text).textFieldStyle(.roundedBorder).onSubmit(add)
                Toggle("At", isOn: $withTime).toggleStyle(.checkbox)
                if withTime { DatePicker("", selection: $due, in: Date()...).labelsHidden() }
                Button("Add", action: add).disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            List {
                Section("Open") {
                    if r.open.isEmpty { Text("Nothing open.").foregroundColor(.secondary) }
                    ForEach(r.open) { t in row(t) }
                }
                let done = r.items.filter { $0.done != nil }.sorted { ($0.done ?? .distantPast) > ($1.done ?? .distantPast) }
                if !done.isEmpty {
                    Section("Done (kept 7 days)") {
                        ForEach(done) { t in
                            Text(t.text).strikethrough().foregroundColor(.secondary)
                        }
                    }
                }
            }
            .listStyle(.inset)
        }
        .padding(24)
    }

    private func row(_ t: JarvisTodo) -> some View {
        HStack(spacing: 10) {
            Button { r.complete(t.id) } label: { Image(systemName: "circle").foregroundColor(.blue) }
                .buttonStyle(.plain).pointerStyle(.link).tip("Mark done")
            Text(t.text)
            Spacer()
            if let d = t.due {
                Text(d.formatted(date: .abbreviated, time: .shortened)).font(.callout)
                    .foregroundColor(d < Date() ? .orange : .secondary)
            }
            Button { r.delete(t.id) } label: { Image(systemName: "trash").foregroundColor(.red) }
                .buttonStyle(.borderless).pointerStyle(.link).tip("Delete")
        }
    }

    private func add() {
        guard r.add(text, due: withTime ? due : nil) != nil else { return }
        text = ""; withTime = false
    }
}

/// Break, eye-rest and water reminders.
struct JarvisHealthSection: View {
    @ObservedObject private var r = JarvisReminders.shared

    var body: some View {
        SettingsSection("Health reminders",
                        note: "A break after this many minutes of use; five minutes away from the keyboard and mouse counts as a break. Only between the hours below (0 to 24 = all day; 22 to 6 = overnight), and not during a conversation.") {
            EmptyView()
        } content: {
            VStack(alignment: .leading, spacing: 8) {
                stepper("Break every", $r.breakEvery, step: 5)
                stepper("Eye rest every", $r.eyesEvery, step: 5)
                stepper("Water every", $r.waterEvery, step: 15)
                HStack(spacing: 8) {
                    Text("Between")
                    Stepper("\(r.fromHour):00", value: $r.fromHour, in: 0...23).fixedSize()
                    Text("and")
                    Stepper("\(r.toHour):00", value: $r.toHour, in: 1...24).fixedSize()
                }
                Toggle("Say reminders out loud (Mac's own voice) when Jarvis is closed", isOn: $r.speak)
            }
        }
    }

    private func stepper(_ label: String, _ value: Binding<Int>, step: Int) -> some View {
        Stepper(value: value, in: 0...240, step: step) {
            Text("\(label): \(value.wrappedValue == 0 ? "off" : "\(value.wrappedValue) min")")
        }
        .fixedSize()
    }
}
