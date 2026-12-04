//
//  JarvisReminders.swift
//  DevDash
//
//  Todos, timed reminders and health breaks.
//  - Stored in ~/Library/Application Support/DevDash/Jarvis/todos.json (folder 0700, file 0600). Done items are kept
//    7 days.
//  - A check runs every 15 s. When something is due: a Jarvis window in the middle of the screen (Done / Snooze),
//    a macOS notification, and Jarvis says it (in the conversation if one is open, otherwise with the Mac's own
//    Jarvis's Gemini voice, made once per phrase and kept on the Mac).
//  - Health: a break after about 50 minutes of actual use (time away from the keyboard and mouse resets it), and
//    optional eye-rest and water reminders. Quiet outside the set hours.
//

import AppKit
import AVFoundation
import Combine
import UserNotifications

struct JarvisTodo: Codable, Identifiable, Equatable {
    var id = UUID()
    var text: String
    var due: Date?
    var done: Date?
    var created = Date()
    /// Set once the reminder has been shown, so it fires only once (snooze clears it).
    var fired = false
}

@MainActor
final class JarvisReminders: ObservableObject {
    static let shared = JarvisReminders()

    @Published private(set) var items: [JarvisTodo] = []
    /// The reminder or health nudge on screen now.
    @Published private(set) var showing: (id: UUID?, title: String, text: String)?

    // Health settings
    @Published var breakEvery: Int { didSet { save("breakEvery", breakEvery) } }        // minutes of use, 0 = off
    @Published var eyesEvery: Int { didSet { save("eyesEvery", eyesEvery) } }          // 0 = off
    @Published var waterEvery: Int { didSet { save("waterEvery", waterEvery) } }        // 0 = off
    @Published var fromHour: Int { didSet { save("fromHour", fromHour) } }
    @Published var toHour: Int { didSet { save("toHour", toHour) } }
    @Published var speak: Bool { didSet { UserDefaults.standard.set(speak, forKey: "jarvis.remind.speak") } }

    private var activeSince = Date()       // start of the current stretch of use
    private var lastSkipLog = Date.distantPast
    private var lastEyes = Date(), lastWater = Date()
    private var timer: Timer?

    static let dir = JarvisMemory.dir.deletingLastPathComponent()
    private var url: URL { Self.dir.appendingPathComponent("todos.json") }

    private init() {
        let d = UserDefaults.standard
        breakEvery = d.object(forKey: "jarvis.remind.breakEvery") as? Int ?? 50
        eyesEvery = d.object(forKey: "jarvis.remind.eyesEvery") as? Int ?? 0
        waterEvery = d.object(forKey: "jarvis.remind.waterEvery") as? Int ?? 0
        fromHour = d.object(forKey: "jarvis.remind.fromHour") as? Int ?? 8
        toHour = d.object(forKey: "jarvis.remind.toHour") as? Int ?? 20
        speak = d.object(forKey: "jarvis.remind.speak") as? Bool ?? true
        if let data = try? Data(contentsOf: url), let v = try? JSONDecoder.iso.decode([JarvisTodo].self, from: data) { items = v }
        prune()
    }

    private func save(_ key: String, _ v: Int) { UserDefaults.standard.set(v, forKey: "jarvis.remind.\(key)") }

    /// Starts the 15 s check. Called once at launch.
    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { _ in Task { @MainActor in JarvisReminders.shared.tick() } }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        JarvisLog.write("access", "Accessibility permission: \(AX.trusted ? "granted" : "not granted")")
        // Health lines ready in memory, so they play smoothly.
        JarvisVoice.shared.preload([JarvisHealthArt.eyes, .water, .walk].map { $0.spoken(breakMinutes: breakEvery) })
    }

    // MARK: Todos

    @discardableResult
    func add(_ text: String, due: Date?) -> JarvisTodo? {
        let t = Redactor.clean(text).text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        let item = JarvisTodo(text: t, due: due)
        items.append(item)
        persist()
        JarvisLog.write("todo", "added: \(t)\(due.map { " due \($0)" } ?? "")")
        return item
    }

    var open: [JarvisTodo] { items.filter { $0.done == nil }.sorted { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) } }

    /// Open items whose text has every spoken word (word starts).
    func find(_ spoken: String) -> [JarvisTodo] {
        let list = open
        return JarvisDevDash.match(spoken, in: list.map(\.text)).map { list[$0] }
    }

    func complete(_ id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].done = Date()
        persist()
        if showing?.id == id { dismiss() }
    }

    func delete(_ id: UUID) {
        items.removeAll { $0.id == id }
        persist()
        if showing?.id == id { dismiss() }
    }

    func snooze(_ id: UUID, minutes: Int = 10) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].due = Date().addingTimeInterval(Double(minutes) * 60)
        items[i].fired = false
        persist()
        dismiss()
    }

    private func persist() {
        try? FileManager.default.createDirectory(at: Self.dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let data = try? JSONEncoder.iso.encode(items) else { return }
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private func prune() {
        let limit = Date().addingTimeInterval(-7 * 86_400)
        let before = items.count
        items.removeAll { ($0.done ?? .distantFuture) < limit }
        if items.count != before { persist() }
    }

    // MARK: The check

    func tick() {
        let now = Date()
        // Due reminders, oldest first, one at a time.
        if showing == nil, let i = items.firstIndex(where: { $0.done == nil && !$0.fired && ($0.due ?? .distantFuture) <= now }) {
            items[i].fired = true
            persist()
            remind(id: items[i].id, title: "Reminder", text: items[i].text)
            return
        }
        health(now)
    }

    /// Seconds since the last key press, click or mouse move.
    nonisolated static var idleSeconds: Double {
        // kCGAnyInputEventType (~0): any key, click or mouse move.
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0) ?? .mouseMoved)
    }

    private func health(_ now: Date) {
        let idle = Self.idleSeconds
        // Five minutes away counts as a break: start counting again.
        if idle > 300 { activeSince = now; lastEyes = now; return }
        let hour = Calendar.current.component(.hour, from: now)
        guard inHours(hour) else {
            if (breakEvery + eyesEvery + waterEvery) > 0, now.timeIntervalSince(lastSkipLog) > 1800 {
                lastSkipLog = now
                JarvisLog.write("todo", "health reminders paused: outside \(fromHour):00–\(toHour):00")
            }
            return
        }
        guard showing == nil, !JarvisSession.shared.isActive else { return }
        // Not while the screen is shared: they come once sharing ends.
        if JarvisScreenShare.isSharing {
            if now.timeIntervalSince(lastSkipLog) > 1800 { lastSkipLog = now; JarvisLog.write("todo", "health reminders held: screen is shared") }
            return
        }
        if breakEvery > 0, now.timeIntervalSince(activeSince) >= Double(breakEvery) * 60 {
            activeSince = now
            remind(id: nil, title: "Break", text: JarvisHealthArt.walk.spoken(breakMinutes: breakEvery))
        } else if eyesEvery > 0, now.timeIntervalSince(lastEyes) >= Double(eyesEvery) * 60 {
            lastEyes = now
            remind(id: nil, title: "Eyes", text: JarvisHealthArt.eyes.spoken(breakMinutes: breakEvery))
        } else if waterEvery > 0, now.timeIntervalSince(lastWater) >= Double(waterEvery) * 60 {
            lastWater = now
            remind(id: nil, title: "Water", text: JarvisHealthArt.water.spoken(breakMinutes: breakEvery))
        }
    }

    // MARK: Showing

    private func remind(id: UUID?, title: String, text: String) {
        showing = (id, title, text)
        JarvisLog.write("todo", "reminding: \(title): \(text)")
        if id == nil {
            // Health nudge: the small hexagon where the HUD sits.
            let art: JarvisHealthArt = title == "Eyes" ? .eyes : (title == "Water" ? .water : .walk)
            JarvisHealthBubble.shared.show(art, done: { [weak self] in self?.showing = nil }, snooze: { [weak self] in
                guard let self else { return }
                // Ask again in 10 minutes.
                switch art {
                case .walk: self.activeSince = Date().addingTimeInterval(-Double(max(0, self.breakEvery - 10)) * 60)
                case .eyes: self.lastEyes = Date().addingTimeInterval(-Double(max(0, self.eyesEvery - 10)) * 60)
                case .water: self.lastWater = Date().addingTimeInterval(-Double(max(0, self.waterEvery - 10)) * 60)
                }
                self.showing = nil
            })
        } else {
            JarvisDialogController.shared.notice(title: title, text: text, snoozable: true) { [weak self] action in
                guard let self, let id else { return }
                switch action {
                case .done: self.complete(id)
                case .snooze: self.snooze(id)
                }
            }
        }
        // macOS notification, in case the screen is busy.
        let content = UNMutableNotificationContent()
        content.title = "Jarvis: \(title)"
        content.body = text
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        // Say it: in the conversation if one is open, otherwise in Jarvis's Gemini voice (kept per phrase).
        if JarvisSession.shared.isActive {
            JarvisSession.shared.say("(Reminder now due, tell the user in a few words: \(text))")
        } else if speak {
            // Health phrases never change, so each is made once with Gemini and then played from the copy kept on
            // this Mac: no voice usage after the first time.
            JarvisVoice.shared.speak(title == "Reminder" ? "Reminder: \(text)" : text)
        }
    }

    /// Hours wrap past midnight: 22–6 means late evening to early morning. 0–24 means all day.
    func inHours(_ hour: Int) -> Bool { Self.inHours(hour, from: fromHour, to: toHour) }

    nonisolated static func inHours(_ hour: Int, from: Int, to: Int) -> Bool {
        if from == to || (from == 0 && to >= 24) { return true }
        return from < to ? (hour >= from && hour < to) : (hour >= from || hour < to)
    }

    /// Current health settings and when each one next comes, for Jarvis to read out.
    func healthStatus() -> [String: Any] {
        let now = Date()
        func next(_ every: Int, from: Date) -> String {
            guard every > 0 else { return "off" }
            let at = max(now, from.addingTimeInterval(Double(every) * 60))
            return "every \(every) min, next about \(at.formatted(date: .omitted, time: .shortened))"
        }
        return [
            "break": next(breakEvery, from: activeSince) + " (counts minutes of use; 5 min away resets it)",
            "eyes": next(eyesEvery, from: lastEyes),
            "water": next(waterEvery, from: lastWater),
            "hours": "\(fromHour):00 to \(toHour):00",
            "active_now": inHours(Calendar.current.component(.hour, from: now)),
            "spoken_when_jarvis_closed": speak,
        ]
    }

    func dismiss() {
        showing = nil
        JarvisHealthBubble.shared.hide()
        JarvisDialogController.shared.notice(title: nil, text: "", snoozable: false) { _ in }
    }

    // MARK: Parsing times

    /// "2026-12-05T15:00" (local) or minutes from now. Pure, so it is tested.
    nonisolated static func dueDate(at: String, inMinutes: Int?, now: Date = Date()) -> Date? {
        if let m = inMinutes, m > 0 { return now.addingTimeInterval(Double(m) * 60) }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = .current
        for fmt in ["yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm"] {
            f.dateFormat = fmt
            if let d = f.date(from: at.trimmingCharacters(in: .whitespaces)) { return d }
        }
        return nil
    }
}
