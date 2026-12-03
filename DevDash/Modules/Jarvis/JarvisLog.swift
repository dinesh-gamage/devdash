//
//  JarvisLog.swift
//  DevDash
//
//  Debug log for Jarvis, one plain-text line per event:
//  ~/Library/Application Support/DevDash/Jarvis/logs/jarvis-<date>.log
//  Everything that happens (session, audio, socket, server messages, captions, errors), never the API key and never
//  raw audio. Server audio chunks are counted, not written. Files older than 7 days are deleted.
//

import Foundation

nonisolated enum JarvisLog {
    static let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("DevDash/Jarvis/logs", isDirectory: true)
    private static let queue = DispatchQueue(label: "jarvis.log")
    nonisolated(unsafe) private static var secrets: [String] = []
    nonisolated(unsafe) private static var audioChunks = 0
    nonisolated(unsafe) private static var audioBytes = 0
    nonisolated(unsafe) private static var cleaned = false

    static var todayURL: URL {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        return dir.appendingPathComponent("jarvis-\(f.string(from: Date())).log")
    }

    /// Values that must never reach the file (the API key). Replaced by "‹key›".
    static func hide(_ secret: String) {
        guard secret.count >= 8 else { return }
        queue.async { if !secrets.contains(secret) { secrets.append(secret) } }
    }

    static func write(_ area: String, _ message: String) {
        let time = Date()
        queue.async {
            var text = message
            for s in secrets { text = text.replacingOccurrences(of: s, with: "‹key›") }
            text = scrubKeyParams(text)
            let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"
            append("\(f.string(from: time)) [\(area)] \(text)\n")
        }
    }

    /// A server message: audio chunks are counted and summed; anything else is written with base64 blobs shortened.
    static func server(_ data: Data) {
        queue.async {
            guard let obj = try? JSONSerialization.jsonObject(with: data) else {
                append(stamp() + " [server] (not JSON, \(data.count) bytes)\n"); return
            }
            if isAudioOnly(obj) {
                audioChunks += 1
                audioBytes += data.count
                return
            }
            flushAudioCount()
            let short = shorten(obj)
            let json = (try? JSONSerialization.data(withJSONObject: short, options: [.sortedKeys]))
                .flatMap { String(data: $0, encoding: .utf8) } ?? "?"
            var text = json
            for s in secrets { text = text.replacingOccurrences(of: s, with: "‹key›") }
            append(stamp() + " [server] " + text + "\n")
        }
    }

    // MARK: Helpers (on the queue)

    private static func flushAudioCount() {
        guard audioChunks > 0 else { return }
        append(stamp() + " [server] … \(audioChunks) audio chunks, \(audioBytes / 1024) KB\n")
        audioChunks = 0; audioBytes = 0
    }

    private static func isAudioOnly(_ obj: Any) -> Bool {
        guard let d = obj as? [String: Any], d.count == 1, let sc = d["serverContent"] as? [String: Any],
              sc.count == 1, let turn = sc["modelTurn"] as? [String: Any],
              let parts = turn["parts"] as? [[String: Any]] else { return false }
        return parts.allSatisfy { $0.count == 1 && $0["inlineData"] != nil }
    }

    private static func shorten(_ v: Any) -> Any {
        if let d = v as? [String: Any] {
            var out: [String: Any] = [:]
            for (k, val) in d {
                if let s = val as? String, s.count > 300 { out[k] = "‹\(s.count) chars›" } else { out[k] = shorten(val) }
            }
            return out
        }
        if let a = v as? [Any] { return a.map(shorten) }
        return v
    }

    private static func scrubKeyParams(_ s: String) -> String {
        s.replacingOccurrences(of: #"(?i)(key=)[^&\s"]+"#, with: "$1‹key›", options: .regularExpression)
    }

    private static func stamp() -> String {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"
        return f.string(from: Date())
    }

    private static func append(_ line: String) {
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if !cleaned { cleaned = true; removeOld() }
        let url = todayURL
        if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
        guard let h = try? FileHandle(forWritingTo: url) else { return }
        h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
    }

    private static func removeOld() {
        let fm = FileManager.default
        let limit = Date().addingTimeInterval(-7 * 86_400)
        for url in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            if let d = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, d < limit {
                try? fm.removeItem(at: url)
            }
        }
    }
}
