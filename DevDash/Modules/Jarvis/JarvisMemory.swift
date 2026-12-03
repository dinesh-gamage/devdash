//
//  JarvisMemory.swift
//  DevDash
//
//  What Jarvis remembers, in ~/Library/Application Support/DevDash/Jarvis/memory/ (folder 0700, files 0600):
//  - facts.json: things the user asked Jarvis to remember. Kept until the user removes them.
//  - conversations.jsonl: every conversation line (you, Jarvis, actions). Kept 30 days.
//  Keys, tokens and passwords are removed (Redactor) before anything is written.
//  - summaries: when a conversation closes, a 2–3 sentence summary is written (one Gemini text call) as a
//    "summary" line. Only the last summary goes into the next conversation's context.
//  Facts and older conversations are never loaded up front. Jarvis searches them with a tool only when asked.
//

import Foundation
import Combine

struct JarvisFact: Codable, Identifiable, Equatable {
    var id = UUID()
    var text: String
    var date = Date()
}

nonisolated struct JarvisMemoryLine: Codable, Equatable, Sendable {
    let conv: String
    let at: Date
    let who: String      // you, jarvis, action, summary
    let text: String
}

@MainActor
final class JarvisMemory: ObservableObject {
    static let shared = JarvisMemory()

    static let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("DevDash/Jarvis/memory", isDirectory: true)
    private var factsURL: URL { Self.dir.appendingPathComponent("facts.json") }
    private var convURL: URL { Self.dir.appendingPathComponent("conversations.jsonl") }
    static let keepDays: Double = 30

    @Published private(set) var facts: [JarvisFact] = []
    @Published private(set) var lineCount = 0

    private init() {
        ensureDir()
        if let d = try? Data(contentsOf: factsURL), let f = try? JSONDecoder().decode([JarvisFact].self, from: d) { facts = f }
        prune()
    }

    // MARK: Facts

    @discardableResult
    func remember(_ raw: String) -> JarvisFact? {
        let text = Redactor.clean(raw).text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let same = facts.first(where: { $0.text.lowercased() == text.lowercased() }) { return same }
        let f = JarvisFact(text: text)
        facts.append(f)
        saveFacts()
        JarvisLog.write("memory", "remembered: \(text)")
        return f
    }

    /// Removes facts that contain every word of `query` (case ignored). Returns what was removed.
    func forget(_ query: String) -> [String] {
        let words = Self.words(query)
        guard !words.isEmpty else { return [] }
        let gone = facts.filter { f in let w = Self.words(f.text); return words.allSatisfy { q in w.contains { $0.hasPrefix(q) } } }
        guard !gone.isEmpty else { return [] }
        facts.removeAll { g in gone.contains { $0.id == g.id } }
        saveFacts()
        JarvisLog.write("memory", "forgot: \(gone.map(\.text))")
        return gone.map(\.text)
    }

    func delete(_ id: UUID) {
        facts.removeAll { $0.id == id }
        saveFacts()
    }

    // MARK: Conversations

    func log(conv: UUID, who: String, _ text: String) {
        let t = Redactor.clean(text).text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        let line = JarvisMemoryLine(conv: conv.uuidString, at: Date(), who: who, text: t)
        guard var data = try? JSONEncoder.iso.encode(line) else { return }
        data.append(0x0A)
        ensureDir()
        let fm = FileManager.default
        if !fm.fileExists(atPath: convURL.path) {
            fm.createFile(atPath: convURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        if let h = try? FileHandle(forWritingTo: convURL) { h.seekToEndOfFile(); h.write(data); try? h.close() }
        lineCount += 1
    }

    func allLines() -> [JarvisMemoryLine] {
        guard let d = try? Data(contentsOf: convURL) else { return [] }
        return d.split(separator: 0x0A).compactMap { try? JSONDecoder.iso.decode(JarvisMemoryLine.self, from: Data($0)) }
    }

    /// The last finished conversation: its summary if one was written, otherwise its last few lines.
    func previousConversation(excluding current: UUID?) -> (text: String, ended: Date)? {
        let lines = allLines().filter { $0.conv != current?.uuidString }
        guard let last = lines.last else { return nil }
        let conv = lines.filter { $0.conv == last.conv }
        if let summary = conv.last(where: { $0.who == "summary" }) { return (summary.text, last.at) }
        let tail = conv.suffix(6).map { "\(Self.label($0.who)): \(Self.short($0.text, 200))" }.joined(separator: "\n")
        return (tail, last.at)
    }

    /// Lines of one conversation, for its summary.
    func transcript(_ conv: UUID) -> String {
        allLines().filter { $0.conv == conv.uuidString && $0.who != "summary" }
            .map { "\(Self.label($0.who)): \(Self.short($0.text, 400))" }.joined(separator: "\n")
    }

    /// Facts and older conversation lines that contain every word of the query, newest first.
    func search(_ query: String, limit: Int = 15) -> (facts: [String], talk: [String]) {
        let words = Self.words(query)
        guard !words.isEmpty else { return (facts.suffix(limit).map(\.text), []) }
        func hit(_ text: String) -> Bool {
            let w = Self.words(text); return words.contains { q in w.contains { $0.hasPrefix(q) } }
        }
        func score(_ text: String) -> Int { let w = Self.words(text); return words.filter { q in w.contains { $0.hasPrefix(q) } }.count }
        let f = facts.filter { hit($0.text) }.sorted { score($0.text) > score($1.text) }.prefix(limit).map(\.text)
        return (Array(f), searchTalk(words, limit: limit))
    }

    private func searchTalk(_ words: [String], limit: Int) -> [String] {
        let f = DateFormatter(); f.dateFormat = "d MMM HH:mm"
        let need = max(1, (words.count + 1) / 2)    // at least half the words
        return allLines().reversed().filter { l in
            let w = Self.words(l.text); return words.filter { q in w.contains { $0.hasPrefix(q) } }.count >= need
        }.prefix(limit).map { "\(f.string(from: $0.at)) \(Self.label($0.who)): \(Self.short($0.text, 300))" }
    }

    func clearConversations() {
        try? FileManager.default.removeItem(at: convURL)
        lineCount = 0
        JarvisLog.write("memory", "conversation history cleared")
    }

    // MARK: For the persona

    /// Small on purpose: the last conversation's summary and a pointer to the memory. Nothing else.
    func context(current: UUID?) -> String {
        var out = ""
        if let prev = previousConversation(excluding: current) {
            out += "Your last conversation with \(Self.firstName) ended \(Self.ago(Date().timeIntervalSince(prev.ended))). Summary:\n\(prev.text)\n"
        } else {
            out += "This is your first conversation with \(Self.firstName).\n"
        }
        out += "You also have a long-term memory (\(facts.count) saved facts and \(Int(Self.keepDays)) days of past conversations). It is not loaded here.\n"
        return out
    }

    // MARK: Summary

    /// Writes a 2–3 sentence summary of a finished conversation with one Gemini text call. Falls back to nothing
    /// (the next conversation then sees the last few lines).
    func summarize(_ conv: UUID, apiKey: String) {
        let text = transcript(conv)
        guard text.split(separator: "\n").count >= 2 else { return }
        Task.detached {
            let prompt = """
            Summarise this voice conversation between \(Self.firstName) and their assistant Jarvis in at most three short \
            sentences, from Jarvis's point of view ("\(Self.firstName) asked me…"). Keep names, projects, numbers and \
            anything left unfinished. No preamble.

            \(text)
            """
            for model in ["gemini-2.5-flash-lite", "gemini-2.5-flash", "gemini-flash-latest"] {
                if let s = await Self.generate(prompt, model: model, apiKey: apiKey) {
                    await MainActor.run { self.log(conv: conv, who: "summary", s); JarvisLog.write("memory", "summary (\(model)): \(s)") }
                    return
                }
            }
            JarvisLog.write("memory", "summary failed; the next conversation will see the last lines instead")
        }
    }

    nonisolated private static func generate(_ prompt: String, model: String, apiKey: String) async -> String? {
        var c = URLComponents(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent")!
        c.queryItems = [URLQueryItem(name: "key", value: apiKey)]
        var req = URLRequest(url: c.url!, timeoutInterval: 20)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = ["contents": [["parts": [["text": prompt]]]],
                                   "generationConfig": ["maxOutputTokens": 200, "temperature": 0.2]]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, resp) = try? await URLSession(configuration: .ephemeral).data(for: req) else { return nil }
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200,
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let parts = ((o["candidates"] as? [[String: Any]])?.first?["content"] as? [String: Any])?["parts"] as? [[String: Any]] else {
            JarvisLog.write("memory", "summary with \(model) failed: HTTP \(status)")
            return nil
        }
        let text = parts.compactMap { $0["text"] as? String }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    // MARK: Helpers

    nonisolated static var firstName: String { NSFullUserName().split(separator: " ").first.map(String.init) ?? "there" }

    nonisolated static func label(_ who: String) -> String {
        switch who { case "you": firstName; case "jarvis": "Jarvis"; default: "Action" }
    }

    nonisolated static func words(_ s: String) -> [String] {
        s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    nonisolated static func short(_ s: String, _ n: Int) -> String { s.count > n ? String(s.prefix(n)) + "…" : s }

    nonisolated static func ago(_ t: TimeInterval) -> String {
        switch t {
        case ..<120: "a moment ago"
        case ..<3600: "\(Int(t / 60)) minutes ago"
        case ..<86_400: "\(Int(t / 3600)) hours ago"
        default: "\(Int(t / 86_400)) days ago"
        }
    }

    private func ensureDir() {
        try? FileManager.default.createDirectory(at: Self.dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
    }

    private func saveFacts() {
        ensureDir()
        guard let d = try? JSONEncoder.iso.encode(facts) else { return }
        try? d.write(to: factsURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: factsURL.path)
    }

    /// Drops conversation lines older than 30 days.
    private func prune() {
        let limit = Date().addingTimeInterval(-Self.keepDays * 86_400)
        let lines = allLines()
        lineCount = lines.count
        guard let first = lines.first, first.at < limit else { return }
        let keep = lines.filter { $0.at >= limit }
        let data = keep.compactMap { try? JSONEncoder.iso.encode($0) }.reduce(into: Data()) { $0.append($1); $0.append(0x0A) }
        try? data.write(to: convURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: convURL.path)
        lineCount = keep.count
    }
}

extension JSONEncoder {
    nonisolated static var iso: JSONEncoder { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e }
}

extension JSONDecoder {
    nonisolated static var iso: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }
}
