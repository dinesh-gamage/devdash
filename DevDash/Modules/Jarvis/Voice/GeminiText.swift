//
//  GeminiText.swift
//  DevDash
//
//  One-shot Gemini text calls (generateContent), for conversation summaries and research.
//  With `search`, Gemini runs Google Search itself (grounding) and returns the source links it used.
//

import Foundation

nonisolated enum GeminiText {
    struct Reply: Sendable {
        let text: String
        let sources: [(title: String, url: String)]
    }
    enum Failure: Error { case http(Int), empty }

    /// Text models this key can use, cheapest first: the "latest" aliases, then up to three Flash models it lists.
    static func models(apiKey: String) async -> [String] {
        var out = ["gemini-flash-lite-latest", "gemini-flash-latest"]
        var c = URLComponents(string: "https://generativelanguage.googleapis.com/v1beta/models")!
        c.queryItems = [URLQueryItem(name: "key", value: apiKey), URLQueryItem(name: "pageSize", value: "200")]
        if let (data, _) = try? await URLSession(configuration: .ephemeral).data(from: c.url!),
           let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let models = o["models"] as? [[String: Any]] {
            let listed = models.compactMap { m -> String? in
                guard let n = m["name"] as? String, (m["supportedGenerationMethods"] as? [String])?.contains("generateContent") == true
                else { return nil }
                let id = n.replacingOccurrences(of: "models/", with: "")
                return id.contains("flash") && !id.contains("image") && !id.contains("tts") && !id.contains("live") ? id : nil
            }
            // Newest version first (old ones get retired for new users), lite before full at the same version.
            func version(_ id: String) -> Double {
                guard let r = id.range(of: #"\d+(\.\d+)?"#, options: .regularExpression) else { return 0 }
                return Double(id[r]) ?? 0
            }
            let sorted = listed.filter { !$0.contains("preview") && !$0.contains("exp") }
                .sorted { (version($0), $0.contains("lite") ? 1 : 0) > (version($1), $1.contains("lite") ? 1 : 0) }
            out += sorted.filter { !out.contains($0) }.prefix(3)
        }
        return out
    }

    static func generate(_ prompt: String, model: String, apiKey: String, maxTokens: Int = 200, search: Bool = false,
                         area: String = "gemini") async -> Result<Reply, Failure> {
        JarvisLog.hide(apiKey)
        var c = URLComponents(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent")!
        c.queryItems = [URLQueryItem(name: "key", value: apiKey)]
        var req = URLRequest(url: c.url!, timeoutInterval: search ? 40 : 20)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["contents": [["parts": [["text": prompt]]]],
                                   "generationConfig": ["maxOutputTokens": maxTokens, "temperature": 0.2]]
        if search { body["tools"] = [["google_search": [String: Any]()]] }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, resp) = try? await URLSession(configuration: .ephemeral).data(for: req) else {
            JarvisLog.write(area, "\(model): no response"); return .failure(.http(0))
        }
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200, let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cand = (o["candidates"] as? [[String: Any]])?.first else {
            let msg = ((try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? [String: Any])?["message"] as? String
            JarvisLog.write(area, "\(model) failed: HTTP \(status) \(msg.map { String($0.prefix(160)) } ?? "")")
            return .failure(.http(status))
        }
        let parts = (cand["content"] as? [String: Any])?["parts"] as? [[String: Any]] ?? []
        let text = parts.compactMap { $0["text"] as? String }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { JarvisLog.write(area, "\(model): empty reply"); return .failure(.empty) }
        let chunks = (cand["groundingMetadata"] as? [String: Any])?["groundingChunks"] as? [[String: Any]] ?? []
        let sources = chunks.compactMap { ch -> (String, String)? in
            guard let w = ch["web"] as? [String: Any], let u = w["uri"] as? String else { return nil }
            return ((w["title"] as? String) ?? u, u)
        }
        return .success(Reply(text: text, sources: sources))
    }
}
