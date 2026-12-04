//
//  JarvisVoice.swift
//  DevDash
//
//  Speaks a short line when no conversation is open (reminders), in the same Gemini voice as Jarvis.
//  Gemini's voices run on Google's servers and cannot be downloaded, so each phrase is made once with Gemini's
//  text-to-speech model and kept as a small WAV in ~/Library/Application Support/DevDash/Jarvis/voice/ (0600; the
//  newest 200 kept). Repeated phrases (break, eyes, water) never call Google again.
//  If that fails: the best English voice installed on the Mac (premium or enhanced first).
//

import AVFoundation
import CryptoKit

@MainActor
final class JarvisVoice {
    static let shared = JarvisVoice()
    static let dir = JarvisMemory.dir.deletingLastPathComponent().appendingPathComponent("voice", isDirectory: true)
    private var player: AVAudioPlayer?
    private let mac = AVSpeechSynthesizer()
    private var ttsModel: String?

    func speak(_ text: String) {
        Task { await speakNow(text) }
    }

    private func speakNow(_ text: String) async {
        let voice = JarvisSession.shared.voice
        let file = Self.dir.appendingPathComponent(Self.hash(voice + "|" + text) + ".wav")
        JarvisLog.write("voice", "speak \"\(text)\"")
        if FileManager.default.fileExists(atPath: file.path) { play(file); return }
        JarvisLog.write("voice", "not kept yet; asking Gemini")
        if let key = JarvisSession.shared.loadKey(), let pcm = await synthesize(text, voice: voice, key: key) {
            try? FileManager.default.createDirectory(at: Self.dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            if (try? Self.wav(pcm).write(to: file, options: .atomic)) != nil {
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
                prune()
                play(file)
                return
            }
        }
        JarvisLog.write("voice", "Gemini voice unavailable; using the Mac voice")
        let u = AVSpeechUtterance(string: text)
        u.voice = Self.bestMacVoice()
        u.volume = Self.volume
        u.rate = AVSpeechUtteranceDefaultSpeechRate * 0.85
        mac.speak(u)
    }

    /// How loud reminders play (0–1).
    static let volume: Float = 0.8

    /// Stops a reminder that is speaking (and brings other apps back up).
    func stop() {
        player?.stop()
        mac.stopSpeaking(at: .immediate)
        JarvisDuck.shared.stop()
    }

    /// Slower, same pitch.
    static let rate: Float = 0.88
    /// Speech already cleaned and slowed, kept in memory so playing does no work.
    private var ready: [String: AVAudioPCMBuffer] = [:]

    /// A kept phrase, cleaned and slowed, from memory or made now.
    private func prepared(_ url: URL) -> AVAudioPCMBuffer? {
        if let b = ready[url.path] { JarvisLog.write("voice", "speech from memory"); return b }
        let t0 = Date()
        guard let file = try? Data(contentsOf: url), file.count > 44,
              let raw = JarvisDuck.buffer(Self.cleaned(Self.audioOnly(file.dropFirst(44)), peak: 0.95)) else { return nil }
        let b = JarvisDuck.stretched(raw, rate: Self.rate) ?? raw
        if ready.count > 20 { ready.removeAll() }
        ready[url.path] = b
        JarvisLog.write("voice", "speech prepared from disk in \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
        return b
    }

    /// Gets phrases ready ahead of time (only ones already kept on disk: no network, no key).
    func preload(_ texts: [String]) {
        let voice = JarvisSession.shared.voice
        for text in texts {
            let file = Self.dir.appendingPathComponent(Self.hash(voice + "|" + text) + ".wav")
            if FileManager.default.fileExists(atPath: file.path) { _ = prepared(file) }
        }
    }

    /// Plays a kept phrase with other apps made quiet.
    private func play(_ url: URL) {
        if let speech = prepared(url), JarvisDuck.shared.play(speech, volume: Self.volume) { return }
        // No ducking: play it plainly.
        guard let file = try? Data(contentsOf: url), file.count > 44 else { return }
        let pcm = Self.cleaned(Self.audioOnly(file.dropFirst(44)), peak: 0.95)
        player = try? AVAudioPlayer(data: Self.wav(pcm))
        player?.volume = Self.volume
        player?.enableRate = true
        player?.rate = Self.rate
        player?.play()
    }

    // MARK: Gemini text-to-speech

    /// 24 kHz 16-bit mono PCM for the text, in the given Gemini voice.
    private func synthesize(_ text: String, voice: String, key: String) async -> Data? {
        JarvisLog.hide(key)
        if ttsModel == nil { ttsModel = await Self.findTTSModel(key: key) }
        guard let model = ttsModel else { JarvisLog.write("voice", "no text-to-speech model on this key"); return nil }
        var c = URLComponents(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent")!
        c.queryItems = [URLQueryItem(name: "key", value: key)]
        var req = URLRequest(url: c.url!, timeoutInterval: 20)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            // Just the words: an instruction here ("say calmly…") gets read out too.
            "contents": [["parts": [["text": text]]]],
            "generationConfig": ["responseModalities": ["AUDIO"],
                                 "speechConfig": ["voiceConfig": ["prebuiltVoiceConfig": ["voiceName": voice]]]],
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, resp) = try? await URLSession(configuration: .ephemeral).data(for: req) else { return nil }
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200, let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let parts = (((o["candidates"] as? [[String: Any]])?.first?["content"]) as? [String: Any])?["parts"] as? [[String: Any]],
              let b64 = parts.compactMap({ ($0["inlineData"] as? [String: Any])?["data"] as? String }).first,
              let pcm = Data(base64Encoded: b64) else {
            JarvisLog.write("voice", "\(model) failed: HTTP \(status)")
            return nil
        }
        JarvisLog.write("voice", "made \(pcm.count / 48_000) s of speech with \(model)")
        return Self.audioOnly(pcm)
    }

    /// The newest text-to-speech model this key lists.
    nonisolated private static func findTTSModel(key: String) async -> String? {
        var c = URLComponents(string: "https://generativelanguage.googleapis.com/v1beta/models")!
        c.queryItems = [URLQueryItem(name: "key", value: key), URLQueryItem(name: "pageSize", value: "200")]
        guard let (data, _) = try? await URLSession(configuration: .ephemeral).data(from: c.url!),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = o["models"] as? [[String: Any]] else { return nil }
        let tts = models.compactMap { m -> String? in
            guard let n = m["name"] as? String, n.contains("tts"),
                  (m["supportedGenerationMethods"] as? [String])?.contains("generateContent") == true else { return nil }
            return n.replacingOccurrences(of: "models/", with: "")
        }
        // Flash before Pro (cheaper, faster), newest name last alphabetically within each.
        return tts.sorted { ($0.contains("flash") ? 1 : 0, $0) > ($1.contains("flash") ? 1 : 0, $1) }.first
    }

    // MARK: Cleaning

    /// Gemini adds a "content credentials" block (C2PA, marking the audio as AI-made) after the sound.
    /// Played as sound it is a burst of static, so it is cut off here.
    nonisolated static func audioOnly(_ pcm: Data) -> Data {
        let bytes = [UInt8](pcm)
        let mark = Array("C2PA".utf8), box = Array("jumb".utf8)
        guard bytes.count > 16 else { return pcm }
        var i = 0
        while i + 4 <= bytes.count {
            if Array(bytes[i..<i + 4]) == mark {
                let end = min(bytes.count, i + 48)
                let near = Array(bytes[i..<end])
                if near.indices.dropLast(3).contains(where: { Array(near[$0..<$0 + 4]) == box }) {
                    return Data(bytes[0..<(i & ~1)])
                }
            }
            i += 1
        }
        return pcm
    }

    /// Clean speech from raw 24 kHz 16-bit mono PCM: soften the high hiss, silence the hiss between words,
    /// fade the ends so they don't click, and bring the peak to a comfortable level. Pure, so it is tested.
    nonisolated static func cleaned(_ pcm: Data, rate: Double = 24_000, peak target: Float = 0.4) -> Data {
        var n = pcm.count / 2
        guard n > 0 else { return pcm }
        var x = [Float](repeating: 0, count: n)
        pcm.withUnsafeBytes { raw in
            let s = raw.bindMemory(to: Int16.self)
            for i in 0..<n { x[i] = Float(Int16(littleEndian: s[i])) / 32768 }
        }
        // Low-pass at 8 kHz: clear speech, only the hiss above it goes.
        let w0 = 2 * Double.pi * 8000 / rate, alpha = sin(w0) / (2 * 0.707), c = cos(w0)
        let a0 = 1 + alpha
        let b0 = Float((1 - c) / 2 / a0), b1 = Float((1 - c) / a0), b2 = b0
        let a1 = Float(-2 * c / a0), a2 = Float((1 - alpha) / a0)
        var x1: Float = 0, x2: Float = 0, y1: Float = 0, y2: Float = 0
        for i in 0..<n {
            let y = b0 * x[i] + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
            x2 = x1; x1 = x[i]; y2 = y1; y1 = y
            x[i] = y
        }
        // Measure each 10 ms window: loudness, and how noisy it is (noise crosses zero far more often than voice).
        let win = Int(rate / 100)
        var windows = (n + win - 1) / win
        var rms = [Float](repeating: 0, count: windows), zcr = [Float](repeating: 0, count: windows)
        for w in 0..<windows {
            let a = w * win, b = min(n, a + win)
            var sum: Float = 0, cross = 0
            for i in a..<b {
                sum += x[i] * x[i]
                if i > a, (x[i] >= 0) != (x[i - 1] >= 0) { cross += 1 }
            }
            rms[w] = sqrtf(sum / Float(b - a))
            zcr[w] = Float(cross) / Float(max(1, b - a))
        }
        let loudest = rms.max() ?? 0
        let quiet = max(0.008, loudest * 0.1)
        // The tail: cut the hiss or radio-like crackle after the last word.
        var last = windows - 1
        while last >= 0, rms[last] < quiet || zcr[last] > 0.3 { last -= 1 }
        guard last >= 0 else { return Data(count: pcm.count) }
        let keep = min(n, (last + 1) * win + Int(rate * 0.06))
        if keep < n { x.removeLast(n - keep) }
        n = keep
        windows = (n + win - 1) / win
        // Gate: quiet windows (hiss between words) go silent, with smooth changes.
        var gain = [Float](repeating: 1, count: windows)
        for w in 0..<windows { gain[w] = rms[w] < quiet ? 0 : 1 }
        var g: Float = gain.first ?? 1
        for i in 0..<n {
            let target = gain[i / win]
            g += (target - g) * (target > g ? 0.02 : 0.004)
            x[i] *= g
        }
        // Fade in over 15 ms, out over 80 ms.
        let fadeIn = min(n / 2, Int(rate * 0.015)), fadeOut = min(n / 2, Int(rate * 0.08))
        for i in 0..<fadeIn { x[i] *= Float(i) / Float(fadeIn) }
        for i in 0..<fadeOut { x[n - 1 - i] *= Float(i) / Float(fadeOut) }
        // Peak at 40% of full scale: soft, not loud.
        let peak = x.reduce(0) { max($0, abs($1)) }
        let k: Float = peak > 0 ? target / peak : 1
        var out = Data(count: n * 2)
        out.withUnsafeMutableBytes { raw in
            let d = raw.bindMemory(to: Int16.self)
            for i in 0..<n { d[i] = Int16(max(-1, min(1, x[i] * k)) * 32767).littleEndian }
        }
        return out
    }

    // MARK: Helpers

    /// Wraps raw 24 kHz 16-bit mono PCM in a WAV header. Pure, so it is tested.
    nonisolated static func wav(_ pcm: Data, rate: UInt32 = 24_000) -> Data {
        var d = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: UInt16) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 2)) }
        d.append(Data("RIFF".utf8)); u32(36 + UInt32(pcm.count)); d.append(Data("WAVE".utf8))
        d.append(Data("fmt ".utf8)); u32(16); u16(1); u16(1); u32(rate); u32(rate * 2); u16(2); u16(16)
        d.append(Data("data".utf8)); u32(UInt32(pcm.count)); d.append(pcm)
        return d
    }

    nonisolated static func hash(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// Premium, then enhanced, English voice; British first to match Jarvis.
    static func bestMacVoice() -> AVSpeechSynthesisVoice? {
        let en = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("en") }
        for q in [AVSpeechSynthesisVoiceQuality.premium, .enhanced] {
            if let v = en.first(where: { $0.quality == q && $0.language == "en-GB" }) ?? en.first(where: { $0.quality == q }) { return v }
        }
        return AVSpeechSynthesisVoice(language: "en-GB")
    }

    private func prune() {
        let fm = FileManager.default
        let files = ((try? fm.contentsOfDirectory(at: Self.dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
            .sorted { $0.1 > $1.1 }
        for (u, _) in files.dropFirst(200) { try? fm.removeItem(at: u) }
    }
}
