//
//  GeminiLive.swift
//  DevDash
//
//  A Gemini Live API session over one WebSocket (BidiGenerateContent, v1beta).
//  Sends mic audio as it comes, receives spoken audio, captions and tool calls.
//  The server does voice detection and barge-in; it says `interrupted` when the user talks over the reply.
//  Docs: https://ai.google.dev/gemini-api/docs/live
//

import Foundation

/// What the server tells the session. Parsed from JSON so it can be unit tested.
nonisolated enum LiveEvent: Equatable, Sendable {
    case setupComplete
    case audio(Data)
    case inputText(String)
    case outputText(String)
    case interrupted
    case turnComplete
    case toolCall([LiveFunctionCall])
    case goAway
    case resumeHandle(String)
    case usage(Int)

    /// One server message can hold several events (audio + caption + turn end).
    static func parse(_ data: Data) -> [LiveEvent] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        var out: [LiveEvent] = []
        if obj["setupComplete"] != nil { out.append(.setupComplete) }
        if let sc = obj["serverContent"] as? [String: Any] {
            if let it = (sc["inputTranscription"] as? [String: Any])?["text"] as? String, !it.isEmpty { out.append(.inputText(it)) }
            if let ot = (sc["outputTranscription"] as? [String: Any])?["text"] as? String, !ot.isEmpty { out.append(.outputText(ot)) }
            if let parts = (sc["modelTurn"] as? [String: Any])?["parts"] as? [[String: Any]] {
                for p in parts {
                    if let inline = p["inlineData"] as? [String: Any], let b64 = inline["data"] as? String,
                       let pcm = Data(base64Encoded: b64) { out.append(.audio(pcm)) }
                }
            }
            if sc["interrupted"] as? Bool == true { out.append(.interrupted) }
            if sc["turnComplete"] as? Bool == true { out.append(.turnComplete) }
        }
        if let tc = obj["toolCall"] as? [String: Any], let calls = tc["functionCalls"] as? [[String: Any]] {
            out.append(.toolCall(calls.compactMap(LiveFunctionCall.init)))
        }
        if obj["goAway"] != nil { out.append(.goAway) }
        if let u = obj["usageMetadata"] as? [String: Any], let total = u["totalTokenCount"] as? Int { out.append(.usage(total)) }
        if let su = obj["sessionResumptionUpdate"] as? [String: Any], su["resumable"] as? Bool != false,
           let h = su["newHandle"] as? String, !h.isEmpty { out.append(.resumeHandle(h)) }
        return out
    }
}

nonisolated struct LiveFunctionCall: Equatable, Sendable {
    let id: String
    let name: String
    let argsJSON: String

    init?(_ d: [String: Any]) {
        guard let name = d["name"] as? String else { return nil }
        self.id = d["id"] as? String ?? UUID().uuidString
        self.name = name
        let args = d["args"] ?? [String: Any]()
        self.argsJSON = (try? JSONSerialization.data(withJSONObject: args)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }
}

nonisolated struct LiveConfig: Sendable {
    var model: String
    var voice: String
    var instructions: String
    /// The Live "tools" list, already JSON-ready: function declarations and built-in tools such as googleSearch.
    var tools: [[String: any Sendable]] = []
    var resumeHandle: String?
}

/// Why a session ended, in words the panel can show and speak.
nonisolated enum LiveEnd: Equatable, Sendable {
    case closed
    case freeLimit
    case badKey
    case failed(String)

    var message: String? {
        switch self {
        case .closed: nil
        case .freeLimit: "Free limit reached for now. Try again later."
        case .badKey: "The Gemini API key was refused. Check it in Jarvis settings."
        case .failed(let why): why
        }
    }

    static func from(code: Int, reason: String) -> LiveEnd {
        let r = reason.lowercased()
        if code == 1000 { return .closed }
        if r.contains("quota") || r.contains("resource_exhausted") || r.contains("rate limit") || r.contains("429") { return .freeLimit }
        if r.contains("api key") || r.contains("permission") || r.contains("unauthenticated") { return .badKey }
        return .failed(reason.isEmpty ? "Connection closed (\(code))." : reason)
    }
}

nonisolated final class GeminiLive: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    private var task: URLSessionWebSocketTask?
    private var session: URLSession?
    private let onEvent: @Sendable (LiveEvent) -> Void
    private let onEnd: @Sendable (LiveEnd) -> Void
    private var ended = false
    private let lock = NSLock()

    init(onEvent: @escaping @Sendable (LiveEvent) -> Void, onEnd: @escaping @Sendable (LiveEnd) -> Void) {
        self.onEvent = onEvent
        self.onEnd = onEnd
    }

    func connect(apiKey: String, config: LiveConfig) {
        var c = URLComponents(string: "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent")!
        c.queryItems = [URLQueryItem(name: "key", value: apiKey)]
        let s = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        let t = s.webSocketTask(with: c.url!)
        t.maximumMessageSize = 16 * 1024 * 1024
        session = s
        task = t
        JarvisLog.hide(apiKey)
        JarvisLog.write("socket", "connecting model=\(config.model) voice=\(config.voice) resume=\(config.resumeHandle == nil ? "no" : "yes") tools=\(config.tools.count)")
        t.resume()
        let setup = Self.setupMessage(config)
        if let d = try? JSONSerialization.data(withJSONObject: setup, options: [.sortedKeys]), let s = String(data: d, encoding: .utf8) {
            JarvisLog.write("socket", "send setup \(s)")
        }
        send(setup)
        receive()
    }

    static func setupMessage(_ c: LiveConfig) -> [String: Any] {
        var setup: [String: Any] = [
            "model": c.model.hasPrefix("models/") ? c.model : "models/\(c.model)",
            "generationConfig": [
                "responseModalities": ["AUDIO"],
                "speechConfig": ["voiceConfig": ["prebuiltVoiceConfig": ["voiceName": c.voice]], "languageCode": "en-US"],
            ],
            "systemInstruction": ["parts": [["text": c.instructions]]],
            "inputAudioTranscription": [String: Any](),
            "outputAudioTranscription": [String: Any](),
            "contextWindowCompression": ["slidingWindow": [String: Any]()],
            "sessionResumption": c.resumeHandle.map { ["handle": $0] } ?? [String: Any](),
        ]
        if !c.tools.isEmpty { setup["tools"] = c.tools }
        return ["setup": setup]
    }

    func sendAudio(_ pcm: Data) {
        send(["realtimeInput": ["audio": ["mimeType": "audio/pcm;rate=16000", "data": pcm.base64EncodedString()]]])
    }

    /// Typed text, as if spoken.
    func sendText(_ text: String) {
        JarvisLog.write("socket", "send text: \(text)")
        send(["clientContent": ["turns": [["role": "user", "parts": [["text": text]]]], "turnComplete": true]])
    }

    func sendToolResponse(id: String, name: String, result: [String: Any]) {
        JarvisLog.write("socket", "send toolResponse \(name) id=\(id) \(result)")
        send(["toolResponse": ["functionResponses": [["id": id, "name": name, "response": result]]]])
    }

    func close() {
        JarvisLog.write("socket", "close (by Jarvis)")
        lock.withLock { ended = true }
        task?.cancel(with: .normalClosure, reason: nil)
        session?.invalidateAndCancel()
        task = nil
        session = nil
    }

    private func send(_ obj: [String: Any]) {
        guard let task, let data = try? JSONSerialization.data(withJSONObject: obj),
              let text = String(data: data, encoding: .utf8) else { return }
        task.send(.string(text)) { error in
            if let error { JarvisLog.write("socket", "send failed: \(error.localizedDescription)") }
        }
    }

    private func receive() {
        task?.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let msg):
                let data: Data? = switch msg {
                case .data(let d): d
                case .string(let s): s.data(using: .utf8)
                @unknown default: nil
                }
                if let data { JarvisLog.server(data); LiveEvent.parse(data).forEach(self.onEvent) }
                self.receive()
            case .failure(let error):
                JarvisLog.write("socket", "receive failed: \(error.localizedDescription) (\((error as NSError).domain) \((error as NSError).code))")
                // The server's close reason (quota, bad key) often lands just after the receive error. Prefer it.
                if let t = self.task, t.closeCode != .invalid {
                    let reason = t.closeReason.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                    self.finish(LiveEnd.from(code: t.closeCode.rawValue, reason: reason))
                } else {
                    DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { [weak self] in
                        self?.finish(.failed(error.localizedDescription))
                    }
                }
            }
        }
    }

    private func finish(_ end: LiveEnd) {
        let first = lock.withLock { () -> Bool in
            if ended { return false }
            ended = true
            return true
        }
        if first { JarvisLog.write("socket", "ended: \(end)"); onEnd(end) }
    }

    // MARK: URLSessionWebSocketDelegate

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        JarvisLog.write("socket", "open")
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let status = (task.response as? HTTPURLResponse)?.statusCode
        JarvisLog.write("socket", "task complete status=\(status.map(String.init) ?? "-") error=\(error?.localizedDescription ?? "none")")
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        let text = reason.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        JarvisLog.write("socket", "closed by server code=\(closeCode.rawValue) reason=\(text)")
        finish(LiveEnd.from(code: closeCode.rawValue, reason: text))
    }
}

// MARK: - Models and voices

nonisolated enum GeminiCatalog {
    /// Voices Gemini Live offers for every model. Charon is deep and calm, a good Jarvis.
    static let voices = ["Charon", "Orus", "Fenrir", "Puck", "Kore", "Aoede", "Leda", "Zephyr"]

    /// Live models this key can use (those that support bidiGenerateContent).
    static func liveModels(apiKey: String) async throws -> [String] {
        JarvisLog.hide(apiKey)
        var c = URLComponents(string: "https://generativelanguage.googleapis.com/v1beta/models")!
        c.queryItems = [URLQueryItem(name: "key", value: apiKey), URLQueryItem(name: "pageSize", value: "200")]
        let (data, resp) = try await URLSession.shared.data(from: c.url!)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        JarvisLog.write("models", "list status=\(status) bytes=\(data.count)")
        if status != 200 {
            let msg = ((obj["error"] as? [String: Any])?["message"] as? String) ?? "HTTP \(status)"
            throw NSError(domain: "Jarvis", code: status, userInfo: [NSLocalizedDescriptionKey: msg])
        }
        let models = obj["models"] as? [[String: Any]] ?? []
        let live = models.compactMap { m -> String? in
            guard let name = m["name"] as? String,
                  (m["supportedGenerationMethods"] as? [String])?.contains("bidiGenerateContent") == true else { return nil }
            return name.replacingOccurrences(of: "models/", with: "")
        }
        .sorted()
        JarvisLog.write("models", "\(models.count) models, live: \(live.joined(separator: ", "))")
        return live
    }
}
