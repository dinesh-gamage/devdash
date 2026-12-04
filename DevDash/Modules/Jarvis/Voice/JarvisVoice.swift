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
        if FileManager.default.fileExists(atPath: file.path) { play(file); return }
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
        mac.speak(u)
    }

    private func play(_ url: URL) {
        player = try? AVAudioPlayer(contentsOf: url)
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
        return pcm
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
