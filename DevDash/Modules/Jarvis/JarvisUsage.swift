//
//  JarvisUsage.swift
//  DevDash
//
//  Counts Jarvis's own Gemini use per day: tokens (from Live's usageMetadata, one report per reply), replies,
//  conversations, minutes, and free-limit refusals. Google does not share the remaining free limits through the API
//  (they are shown in AI Studio), so this is what DevDash itself has used. Kept 30 days in UserDefaults.
//

import Foundation
import Combine

@MainActor
final class JarvisUsage: ObservableObject {
    static let shared = JarvisUsage()
    static let limitsURL = URL(string: "https://aistudio.google.com/usage")!

    struct Day: Codable, Equatable {
        var tokens = 0, replies = 0, conversations = 0, seconds = 0, refusals = 0
        var lastRefusal: Date?
    }

    @Published private(set) var days: [String: Day] = [:]
    private let key = "jarvis.usage.days"
    private var started: Date?

    private init() {
        if let d = UserDefaults.standard.data(forKey: key), let v = try? JSONDecoder.iso.decode([String: Day].self, from: d) { days = v }
    }

    nonisolated static func dayKey(_ date: Date = Date()) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX")
        return f.string(from: date)
    }

    var today: Day { days[Self.dayKey()] ?? Day() }

    private func change(_ edit: (inout Day) -> Void) {
        let k = Self.dayKey()
        var d = days[k] ?? Day()
        edit(&d)
        days[k] = d
        let limit = Self.dayKey(Date().addingTimeInterval(-30 * 86_400))
        days = days.filter { $0.key >= limit }
        if let data = try? JSONEncoder.iso.encode(days) { UserDefaults.standard.set(data, forKey: key) }
    }

    func conversationStarted() { started = Date(); change { $0.conversations += 1 } }
    func conversationEnded() {
        guard let s = started else { return }
        started = nil
        let secs = Int(Date().timeIntervalSince(s))
        change { $0.seconds += secs }
    }
    func reply(tokens: Int) { change { $0.tokens += tokens; $0.replies += 1 } }
    func refused() { change { $0.refusals += 1; $0.lastRefusal = Date() } }

    /// Today and the last 7 days, for Jarvis to read out.
    func report() -> [String: Any] {
        let week = (0..<7).compactMap { days[Self.dayKey(Date().addingTimeInterval(Double(-$0) * 86_400))] }
        let t = today
        var out: [String: Any] = [
            "today": ["tokens": t.tokens, "replies": t.replies, "conversations": t.conversations,
                      "minutes": t.seconds / 60, "free_limit_refusals": t.refusals],
            "last_7_days": ["tokens": week.reduce(0) { $0 + $1.tokens }, "conversations": week.reduce(0) { $0 + $1.conversations },
                            "minutes": week.reduce(0) { $0 + $1.seconds } / 60, "free_limit_refusals": week.reduce(0) { $0 + $1.refusals }],
            "note": "Counted by DevDash. Google does not share the remaining free limits through the API; they are in AI Studio's usage page.",
        ]
        if let r = t.lastRefusal { out["last_refusal_today"] = r.formatted(date: .omitted, time: .shortened) }
        return out
    }
}
