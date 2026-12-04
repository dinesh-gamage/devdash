//
//  JarvisPages.swift
//  DevDash
//
//  The Jarvis Settings and Todos pages, in the DevDash layout: summary and tiles on top, roomy lists below,
//  details in a side panel on the right (see "UI Design Checklist" in CLAUDE.md).
//

import SwiftUI
import AVFoundation
import Combine

/// A round play icon.
private struct PlayButton: View {
    var playing = false
    var stop: () -> Void = {}
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button { playing ? stop() : action() } label: {
            Image(systemName: playing ? "stop.fill" : "play.fill")
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(.white)
                .frame(width: 28, height: 28)
                .background(Circle().fill((playing ? Color.red : Color.accentColor).opacity(hover ? 1 : 0.8)))
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .onHover { hover = $0 }
        .tip(playing ? "Stop" : "Play")
    }
}

/// A health reminder: which drawing to use, and a button to show each.
private struct HealthPreviewRow: View {
    let art: JarvisHealthArt
    @State private var version = 1
    @ObservedObject private var bubble = JarvisHealthBubble.shared

    var body: some View {
        HStack(spacing: 12) {
            Text(art.name).frame(width: 60, alignment: .leading)
            Spacer()
            if art.versions > 1 {
                Picker(selection: $version) {
                    ForEach(1...art.versions, id: \.self) { Text(art.style($0)).tag($0) }
                } label: { EmptyView() }
                .pickerStyle(.menu).labelsHidden().fixedSize()
                .onChange(of: version) { _, v in art.version = v }
            }
            PlayButton(playing: bubble.art == art, stop: { JarvisHealthBubble.shared.hide() }) {
                JarvisPreview.shared.show(part, version: version)
            }
        }
        .padding(.horizontal, 14).frame(minHeight: 48)
        .onAppear { version = art.version }
    }

    private var part: JarvisPreview.Part { art == .eyes ? .eyes : art == .water ? .water : .walk }
}

// MARK: - Settings

enum JarvisSettingsItem: String, Identifiable, CaseIterable {
    case key, model, voice, usage, hey, mic, defaults, look, health, memory
    var id: String { rawValue }

    var title: String {
        switch self {
        case .key: "Gemini key"; case .model: "Model"; case .voice: "Voice"; case .usage: "Usage"
        case .hey: "Hey Jarvis"; case .mic: "Microphone"; case .look: "Look and preview"
        case .health: "Health reminders"; case .memory: "Memory"; case .defaults: "Defaults"
        }
    }
    var icon: String {
        switch self {
        case .key: "key"; case .model: "cpu"; case .voice: "person.wave.2"; case .usage: "gauge.with.dots.needle.33percent"
        case .hey: "waveform"; case .mic: "mic"; case .look: "circle.hexagongrid"; case .health: "figure.walk"
        case .memory: "brain"; case .defaults: "house"
        }
    }
    var color: Color {
        switch self {
        case .key, .usage: .orange; case .hey, .mic: .green; case .health: .green
        default: .blue
        }
    }

    static let groups: [(String, [JarvisSettingsItem])] = [
        ("Gemini", [.key, .model, .voice, .usage]),
        ("Listening", [.hey, .mic]),
        ("Jarvis", [.defaults, .look, .health, .memory]),
    ]
}

struct JarvisSettingsView: View {
    @ObservedObject private var session = JarvisSession.shared
    @ObservedObject private var wake = WakeListener.shared
    @ObservedObject private var usage = JarvisUsage.shared
    @ObservedObject private var memory = JarvisMemory.shared
    @ObservedObject private var reminders = JarvisReminders.shared
    @ObservedObject private var preview = JarvisPreview.shared
    @ObservedObject private var defaults = JarvisDefaults.shared
    @AppStorage("jarvis.hud.shape") private var hudShape = "hex"
    @AppStorage("jarvis.hud.place") private var hudPlace = "center"
    @State private var currencyText = ""
    @State private var cityText = ""
    @State private var panel: JarvisSettingsItem?
    @State private var keyText = ""
    @State private var models: [String] = []
    @State private var loadingModels = false
    @State private var modelError: String?
    @State private var micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
    @State private var confirmClear = false
    @State private var confirmRemoveKey = false

    var body: some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 24) {
                            summary.fixedSize()
                            Spacer(minLength: 16)
                            HStack(spacing: 10) { tiles }
                        }
                        VStack(alignment: .leading, spacing: 18) {
                            summary
                            FlowLayout(spacing: 10) { tiles }
                        }
                    }
                    if !session.hasKey {
                        Notice("Add a free Gemini key to start: Get Key, then paste it under Gemini key.", color: .orange)
                    }
                    ForEach(JarvisSettingsItem.groups, id: \.0) { title, items in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(title).font(.callout.weight(.semibold))
                            InfoBox {
                                ForEach(Array(items.enumerated()), id: \.element) { i, item in
                                    if i > 0 { Divider().padding(.leading, 54) }
                                    row(item)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 24).padding(.vertical, 20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let panel {
                Divider()
                SidePanel(icon: panel.icon, color: panel.color, title: panel.title, subtitle: subtitle(panel),
                          close: { self.panel = nil }) {
                    panelContent(panel)
                }
                .frame(width: 460)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.15), value: panel)
        .task { if session.hasKey && models.isEmpty { await loadModels() } }
        .confirmAlert("Delete all saved conversations?", isPresented: $confirmClear,
                      message: "Removes \(memory.lineCount) conversation lines and every summary. Saved facts stay.",
                      word: "delete", action: "Delete") { memory.clearConversations() }
        .confirmAlert("Remove the Gemini key?", isPresented: $confirmRemoveKey,
                      message: "Jarvis stops working until you add a key again.", action: "Remove") {
            session.removeKey(); models = []
        }
    }

    // MARK: Summary and tiles

    private var summary: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "waveform.circle").foregroundColor(.blue)
                Text("Jarvis").font(.title2.weight(.semibold))
            }
            ChipRow(chips: [
                (session.hasKey ? "Key saved" : "No key", session.hasKey ? .green : .orange),
                (session.voice, .secondary),
                (wake.enabled ? "Hey Jarvis on" : "Hey Jarvis off", wake.enabled ? .green : .secondary),
                ("⌥J", .secondary),
            ])
            Text("Voice assistant for DevDash. Talks through Gemini Live; nothing runs while it is closed.")
                .font(.callout).foregroundColor(.secondary)
        }
    }

    @ViewBuilder private var tiles: some View {
        settingsTile(session.isActive ? "Stop" : "Talk", session.isActive ? "stop.circle" : "waveform",
                     tint: session.isActive ? .red : nil, disabled: !session.hasKey) { session.toggle() }
        settingsTile("Preview", "eye") { panel = .look }
        settingsTile("Get Key", "key") { open("https://aistudio.google.com/apikey") }
        settingsTile("AI Studio", "chart.bar") { NSWorkspace.shared.open(JarvisUsage.limitsURL) }
        settingsTile("Logs", "doc.text.magnifyingglass") {
            try? FileManager.default.createDirectory(at: JarvisLog.dir, withIntermediateDirectories: true)
            NSWorkspace.shared.open(JarvisLog.dir)
        }
    }

    // MARK: Rows

    private func row(_ item: JarvisSettingsItem) -> some View {
        let selected = panel == item
        return HStack(spacing: 12) {
            Image(systemName: item.icon).foregroundColor(item.color)
                .frame(width: 28, height: 28)
                .background(item.color.opacity(0.15), in: RoundedRectangle(cornerRadius: 7))
            Text(item.title).font(.callout.weight(.medium))
            Spacer(minLength: 12)
            Text(value(item)).font(.callout).foregroundColor(.secondary).lineLimit(1).truncationMode(.middle)
            if let chip = chip(item) { ChipRow(chips: [chip]) }
            Image(systemName: "chevron.right").font(.caption).foregroundColor(.secondary)
        }
        .padding(.horizontal, 14).frame(minHeight: 48)
        .background(selected ? Color.accentColor.opacity(0.12) : .clear)
        .contentShape(Rectangle())
        .pointerStyle(.link)
        .onTapGesture { panel = selected ? nil : item }
    }

    private func value(_ item: JarvisSettingsItem) -> String {
        switch item {
        case .key: session.hasKey ? "Saved in the DevDash vault" : "Not set"
        case .model: session.model
        case .voice: session.voice
        case .usage: "\(usage.today.tokens.formatted()) tokens today"
        case .hey: wake.enabled ? (wake.engineChoice == "classic" ? "Classic engine" : "New engine") : "Off"
        case .mic: wake.preferBuiltIn ? "Built-in mic with headphones" : "System mic"
        case .look: "HUD in the middle, windows around it"
        case .health:
            [reminders.breakEvery > 0 ? "Break \(reminders.breakEvery) min" : nil,
             reminders.eyesEvery > 0 ? "Eyes \(reminders.eyesEvery)" : nil,
             reminders.waterEvery > 0 ? "Water \(reminders.waterEvery)" : nil].compactMap { $0 }.joined(separator: " · ")
                .ifEmpty("Off") + " · \(reminders.fromHour):00–\(reminders.toHour):00"
        case .memory: "\(memory.facts.count) facts · \(memory.lineCount) lines"
        case .defaults: defaults.list.map(\.value).joined(separator: " · ").ifEmpty("Not set")
        }
    }

    private func chip(_ item: JarvisSettingsItem) -> (String, Color)? {
        switch item {
        case .key: session.hasKey ? nil : ("Needed", .orange)
        case .usage: usage.today.refusals > 0 ? ("\(usage.today.refusals) refused", .orange) : nil
        case .hey: wake.enabled ? (wakeText, wakeColor) : nil
        case .mic: micStatus == .authorized ? nil : ("Not allowed", .orange)
        default: nil
        }
    }

    private func subtitle(_ item: JarvisSettingsItem) -> String {
        switch item {
        case .key: "A free Google AI Studio key. Kept in the DevDash vault."
        case .model: "Live models (voice in, voice out) this key can use."
        case .voice: "Used from the next conversation and for spoken reminders."
        case .usage: "Counted by DevDash from Gemini's own reports."
        case .hey: "Background listening with Apple's on-device speech."
        case .mic: "Jarvis uses the mic only while it is listening or open."
        case .look: "Preview each piece without the mic or Gemini."
        case .health: "Breaks, eye rest and water, within the hours you set."
        case .memory: "Facts you asked Jarvis to remember, and past conversations."
        case .defaults: "Used when you leave them out: \"USD rate\", \"weather\"."
        }
    }

    // MARK: Panels

    @ViewBuilder
    private func panelContent(_ item: JarvisSettingsItem) -> some View {
        switch item {
        case .key: keyPanel
        case .model: modelPanel
        case .voice:
            PanelSection("Voice") {
                SearchPicker(items: GeminiCatalog.voices.map { PickItem(id: $0, title: $0, detail: $0 == "Charon" ? "Deep, calm" : nil) },
                             selection: Binding(get: { session.voice }, set: { session.voice = $0; session.objectWillChange.send() }),
                             icon: "person.wave.2", minWidth: 320)
            }
        case .usage: usagePanel
        case .hey: heyPanel
        case .mic: micPanel
        case .look: lookPanel
        case .health: healthPanel
        case .memory: memoryPanel
        case .defaults: defaultsPanel
        }
    }

    private var keyPanel: some View {
        VStack(alignment: .leading, spacing: 18) {
            InfoBox { infoLine("Status", session.hasKey ? "Saved" : "Not set", color: session.hasKey ? .green : .orange) }
            PanelSection(session.hasKey ? "Replace the key" : "Paste your key") {
                SecureField("Gemini API key", text: $keyText).textFieldStyle(.app)
                HStack {
                    if session.hasKey { Button("Remove", role: .destructive) { confirmRemoveKey = true } }
                    Spacer()
                    Button("Get a free key") { open("https://aistudio.google.com/apikey") }
                    Button("Save") {
                        try? session.saveKey(keyText)
                        keyText = ""
                        Task { await loadModels() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(keyText.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            Text("Create one at aistudio.google.com/apikey without billing, so it stays on the free tier.")
                .font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var modelPanel: some View {
        VStack(alignment: .leading, spacing: 18) {
            PanelSection("Live model") {
                SearchPicker(items: (models.contains(session.model) ? models : [session.model] + models).map { PickItem(id: $0, title: $0) },
                             selection: Binding(get: { session.model }, set: { session.model = $0; session.objectWillChange.send() }),
                             icon: "cpu", mono: true, minWidth: 320)
                if let modelError { Text(modelError).font(.callout).foregroundColor(.red) }
                HStack {
                    Spacer()
                    Button { Task { await loadModels() } } label: {
                        if loadingModels { ProgressView().controlSize(.small) } else { Label("Refresh", systemImage: "arrow.clockwise") }
                    }
                    .disabled(!session.hasKey || loadingModels)
                }
            }
        }
    }

    private var usagePanel: some View {
        let t = usage.today
        let week = (0..<7).compactMap { usage.days[JarvisUsage.dayKey(Date().addingTimeInterval(Double(-$0) * 86_400))] }
        return VStack(alignment: .leading, spacing: 18) {
            PanelSection("Today") {
                InfoBox {
                    infoLine("Tokens", t.tokens.formatted()); Divider()
                    infoLine("Replies", String(t.replies)); Divider()
                    infoLine("Conversations", String(t.conversations)); Divider()
                    infoLine("Minutes", String(t.seconds / 60)); Divider()
                    infoLine("Free-limit refusals", String(t.refusals), color: t.refusals > 0 ? .orange : .primary)
                }
            }
            PanelSection("Last 7 days") {
                InfoBox {
                    infoLine("Tokens", week.reduce(0) { $0 + $1.tokens }.formatted()); Divider()
                    infoLine("Conversations", String(week.reduce(0) { $0 + $1.conversations })); Divider()
                    infoLine("Free-limit refusals", String(week.reduce(0) { $0 + $1.refusals }))
                }
            }
            Text("Google does not share the remaining free limits with apps. AI Studio shows them for each model.")
                .font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack { Spacer(); Button("Open AI Studio Usage") { NSWorkspace.shared.open(JarvisUsage.limitsURL) } }
        }
    }

    private var heyPanel: some View {
        VStack(alignment: .leading, spacing: 18) {
            InfoBox {
                infoRow("Listen for \"Hey Jarvis\"") {
                    Toggle("", isOn: Binding(get: { wake.enabled }, set: { wake.setEnabled($0) })).toggleStyle(.switch).labelsHidden()
                }
                Divider()
                infoRow("Speech engine") {
                    Picker(selection: Binding(get: { wake.engineChoice }, set: { wake.engineChoice = $0; wake.pause(); wake.resume() })) {
                        Text("Classic").tag("classic")
                        Text("New").tag("new")
                    } label: { EmptyView() }
                    .labelsHidden().fixedSize().disabled(!wake.enabled)
                }
                Divider()
                infoRow("Status") { ChipRow(chips: [(wakeText, wakeColor)]) }
            }
            if wake.status == .needsPermission {
                HStack { Spacer(); Button("Allow Microphone and Speech") { wake.requestPermissionAndStart() }.buttonStyle(.borderedProminent) }
            }
            Text("Classic knows the name Jarvis and is the better choice. It only works while someone is talking, and nothing leaves your Mac. Say \"Hey Jarvis\" or \"Hey Jarvis, what's on today?\"")
                .font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var micPanel: some View {
        VStack(alignment: .leading, spacing: 18) {
            InfoBox {
                infoRow("Access") {
                    ChipRow(chips: [(micText, micStatus == .authorized ? .green : .orange)])
                    if micStatus != .authorized {
                        Button("Allow") {
                            Task { _ = await WakeListener.askMic(); micStatus = AVCaptureDevice.authorizationStatus(for: .audio) }
                        }
                    }
                }
                Divider()
                infoRow("Built-in mic when headphones are on") {
                    Toggle("", isOn: Binding(get: { wake.preferBuiltIn },
                                             set: { wake.preferBuiltIn = $0; wake.objectWillChange.send(); wake.pause(); wake.resume() }))
                        .toggleStyle(.switch).labelsHidden()
                }
            }
            Text("Earbud mics often send little or no sound, and using them drops the earbuds into call mode. With the built-in mic, Jarvis hears you through the Mac and talks through your headphones.")
                .font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var lookPanel: some View {
        VStack(alignment: .leading, spacing: 18) {
            InfoBox {
                infoRow("HUD shape") {
                    Picker(selection: $hudShape) {
                        Text("Hexagon").tag("hex")
                        Text("Ring").tag("ring")
                    } label: { EmptyView() }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                // How the chosen HUD looks.
                JarvisRingPanel(d: JarvisDisplay(phase: .listening, mic: 0.05, voice: 0, heard: "", said: ""), answer: { _ in })
                    .environment(\.colorScheme, .dark)
                    .frame(width: JarvisPanel.size.width, height: JarvisPanel.size.height)
                    .scaleEffect(0.7)
                    .frame(width: JarvisPanel.size.width * 0.7, height: JarvisPanel.size.height * 0.7)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Color.black.opacity(0.35))
                    .id(hudShape)
                Divider()
                infoRow("HUD place") {
                    Picker(selection: $hudPlace) {
                        Text("Centre").tag("center")
                        Text("Menu bar").tag("menu")
                        Text("Dock").tag("dock")
                    } label: { EmptyView() }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                    .onChange(of: hudPlace) { _, _ in JarvisPanelController.shared.placeChanged() }
                }
            }
            PanelSection("Health reminders") {
                InfoBox {
                    ForEach(Array([JarvisHealthArt.eyes, .water, .walk].enumerated()), id: \.offset) { i, art in
                        if i > 0 { Divider() }
                        HealthPreviewRow(art: art)
                    }
                }
            }
            PanelSection("Preview") {
                InfoBox {
                    let parts = JarvisPreview.Part.allCases.filter { ![.eyes, .water, .walk].contains($0) }
                    ForEach(Array(parts.enumerated()), id: \.element) { i, p in
                        if i > 0 { Divider() }
                        infoRow(p.title) {
                            Text(p.note).font(.callout).foregroundColor(.secondary)
                            PlayButton(playing: preview.part == p, stop: { preview.closeAll() }) { preview.show(p) }
                        }
                    }
                }
                .disabled(session.isActive)
            }
            HStack {
                Text("Drag the HUD or any window to move it. In the menu bar or on the Dock, windows still open around the middle, without lines.").font(.callout).foregroundColor(.secondary)
                Spacer()
                Button("Close All") { preview.closeAll() }
            }
        }
    }

    private var defaultsPanel: some View {
        VStack(alignment: .leading, spacing: 18) {
            PanelSection("Saved") {
                InfoBox {
                    if defaults.items.isEmpty {
                        Text("None yet.").font(.callout).foregroundColor(.secondary).padding(.horizontal, 14).frame(minHeight: 44)
                    }
                    ForEach(Array(defaults.list.enumerated()), id: \.element.name) { i, item in
                        if i > 0 { Divider() }
                        infoRow(item.name.capitalized) {
                            Text(item.value).font(.callout).textSelection(.enabled)
                            RemoveRowButton(help: "Remove") { defaults.remove(item.name) }
                        }
                    }
                }
            }
            PanelSection("Add or change") {
                HStack(spacing: 8) {
                    InputField("Name, e.g. currency", text: $currencyText)
                    InputField("Value, e.g. LKR", text: $cityText)
                }
                HStack {
                    Spacer()
                    Button("Save") {
                        _ = defaults.set(currencyText, cityText)
                        currencyText = ""; cityText = ""
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(currencyText.trimmingCharacters(in: .whitespaces).isEmpty || cityText.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            Text("Jarvis asks the first time it needs one and offers to save it. Say \"show my defaults\" or \"change my default currency to EUR\".")
                .font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var healthPanel: some View {
        VStack(alignment: .leading, spacing: 18) {
            InfoBox {
                stepperRow("Break after use", $reminders.breakEvery, step: 5); Divider()
                stepperRow("Eye rest every", $reminders.eyesEvery, step: 5); Divider()
                stepperRow("Water every", $reminders.waterEvery, step: 15); Divider()
                infoRow("From") { Stepper(String(format: "%d:00", reminders.fromHour), value: $reminders.fromHour, in: 0...23).fixedSize() }
                Divider()
                infoRow("To") { Stepper(String(format: "%d:00", reminders.toHour), value: $reminders.toHour, in: 1...24).fixedSize() }
                Divider()
                infoRow("Say them out loud") { Toggle("", isOn: $reminders.speak).toggleStyle(.switch).labelsHidden() }
            }
            Text("Five minutes away from the keyboard and mouse counts as a break. 0 to 24 means all day; 22 to 6 means overnight. Spoken in Jarvis's voice when Jarvis is closed.")
                .font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func stepperRow(_ label: String, _ value: Binding<Int>, step: Int) -> some View {
        infoRow(label) {
            Stepper(value.wrappedValue == 0 ? "Off" : "\(value.wrappedValue) min", value: value, in: 0...240, step: step).fixedSize()
        }
    }

    private var memoryPanel: some View {
        VStack(alignment: .leading, spacing: 18) {
            ChipRow(chips: [("\(memory.facts.count) facts", .blue), ("\(memory.lineCount) conversation lines", .secondary)])
            PanelSection("Facts") {
                InfoBox {
                    if memory.facts.isEmpty {
                        Text("Nothing saved yet. Say \"remember that…\".").font(.callout).foregroundColor(.secondary)
                            .padding(.horizontal, 14).frame(minHeight: 44)
                    }
                    ForEach(Array(memory.facts.reversed().enumerated()), id: \.element.id) { i, f in
                        if i > 0 { Divider() }
                        HStack(alignment: .top, spacing: 10) {
                            Text(f.text).font(.callout).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                            RemoveRowButton(help: "Forget this") { memory.delete(f.id) }
                        }
                        .padding(.horizontal, 14).padding(.vertical, 10)
                    }
                }
            }
            HStack {
                Button("Clear Conversations", role: .destructive) { confirmClear = true }
                Spacer()
                Button("Open Folder") { NSWorkspace.shared.open(JarvisMemory.dir) }
            }
            Text("Kept on this Mac; conversations for 30 days. Jarvis searches them only when you ask about the past.")
                .font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Helpers

    private var wakeText: String {
        switch wake.status {
        case .off: wake.enabled ? "Paused while Jarvis is open" : "Off"
        case .needsPermission: "Needs access"
        case .preparing: "Starting"
        case .listening: "Listening"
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
        case .denied, .restricted: "Blocked in System Settings"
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

extension String {
    /// `other` when the string is empty.
    func ifEmpty(_ s: String) -> String { isEmpty ? s : self }
}

// MARK: - Todos

struct JarvisTodosView: View {
    @ObservedObject private var r = JarvisReminders.shared
    @State private var adding = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 24) {
                        summary.fixedSize()
                        Spacer(minLength: 16)
                        HStack(spacing: 10) { tiles }
                    }
                    VStack(alignment: .leading, spacing: 18) {
                        summary
                        FlowLayout(spacing: 10) { tiles }
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Text("Open").font(.callout.weight(.semibold))
                        Text(String(r.open.count)).font(.callout).foregroundColor(.secondary)
                    }
                    InfoBox {
                        if r.open.isEmpty {
                            HStack(spacing: 12) {
                                Text("Nothing open. Add one here or say \"Hey Jarvis, remind me at 3 to call Sam\".")
                                    .font(.callout).foregroundColor(.secondary)
                                Spacer(minLength: 12)
                                Button { adding = true } label: { Label("Add", systemImage: "plus") }
                            }
                            .padding(.horizontal, 14).frame(minHeight: 48)
                        }
                        ForEach(Array(r.open.enumerated()), id: \.element.id) { i, t in
                            if i > 0 { Divider().padding(.leading, 44) }
                            row(t)
                        }
                    }
                }
                let done = r.items.filter { $0.done != nil }.sorted { ($0.done ?? .distantPast) > ($1.done ?? .distantPast) }
                if !done.isEmpty {
                    FoldBox("Done", count: done.count, summary: "Kept 7 days") {
                        ForEach(done) { t in
                            Divider()
                            HStack(spacing: 12) {
                                Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
                                Text(t.text).font(.callout).strikethrough().foregroundColor(.secondary)
                                Spacer(minLength: 12)
                                RemoveRowButton(help: "Delete") { r.delete(t.id) }
                            }
                            .padding(.horizontal, 14).frame(minHeight: 40)
                        }
                    }
                }
            }
            .padding(.horizontal, 24).padding(.vertical, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .sheet(isPresented: $adding) { JarvisAddTodoSheet { adding = false } }
    }

    private var summary: some View {
        let overdue = r.open.filter { ($0.due ?? .distantFuture) < Date() }.count
        let timed = r.open.filter { $0.due != nil }.count
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "checklist").foregroundColor(.blue)
                Text("Todos").font(.title2.weight(.semibold))
            }
            ChipRow(chips: [
                ("\(r.open.count) open", .secondary),
                timed > 0 ? ("\(timed) with a time", .blue) : nil,
                overdue > 0 ? ("\(overdue) overdue", .orange) : nil,
            ].compactMap { $0 })
            Text("A todo with a time is also a reminder: a window, a notification and Jarvis's voice when it is due.")
                .font(.callout).foregroundColor(.secondary)
        }
    }

    @ViewBuilder private var tiles: some View {
        settingsTile("Add", "plus") { adding = true }
        settingsTile("Show", "rectangle.on.rectangle") { JarvisStage.shared.open("Todos", .todos) }
    }

    private func row(_ t: JarvisTodo) -> some View {
        HStack(spacing: 12) {
            Button { r.complete(t.id) } label: { Image(systemName: "circle").font(.title3).foregroundColor(.blue) }
                .buttonStyle(.plain).pointerStyle(.link).tip("Mark done")
            Text(t.text).font(.callout).textSelection(.enabled)
            Spacer(minLength: 12)
            if let d = t.due {
                Label(d.formatted(date: .abbreviated, time: .shortened), systemImage: "bell")
                    .font(.callout).foregroundColor(d < Date() ? .orange : .secondary)
            }
            RemoveRowButton(help: "Delete") { r.delete(t.id) }
        }
        .padding(.horizontal, 14).frame(minHeight: 48)
    }
}

struct JarvisAddTodoSheet: View {
    let done: () -> Void
    @State private var text = ""
    @State private var withTime = false
    @State private var due = Date().addingTimeInterval(3600)

    var body: some View {
        SheetForm("Add a todo", subtitle: "Give it a time to be reminded when it is due.") {
            PanelSection("Todo") { InputField("Call Sam about the release", text: $text) }
            InfoBox {
                CheckRow(on: withTime, toggle: { withTime.toggle() }) { Text("Remind me at a time") }
                if withTime {
                    Divider()
                    infoRow("When") { DatePicker("", selection: $due, in: Date()...).labelsHidden() }
                }
            }
        } footer: {
            Button("Cancel", action: done).keyboardShortcut(.cancelAction)
            Button("Add") {
                JarvisReminders.shared.add(text, due: withTime ? due : nil)
                done()
            }
            .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }
}
