//
//  JarvisResearch.swift
//  DevDash
//
//  "Look it up": Jarvis researches a question and shows the result in its own window (answer, key points, sources).
//  1. Gemini with Google Search grounding: Google runs the search and returns the sources it used (the supported way;
//     DevDash does not scrape search sites).
//  2. If that is refused (free-tier limits), Wikipedia's public API: search, take the top articles' text, and have
//     Gemini answer from it.
//  Only text comes back; nothing from a page runs.
//

import Foundation

struct JarvisSource: Equatable, Sendable {
    let title: String
    let url: String
}

struct JarvisResearchResult: Equatable, Sendable {
    let question: String
    let answer: String
    let points: [String]
    let sources: [JarvisSource]
    let via: String          // "Google Search" or "Wikipedia"
}

nonisolated enum JarvisResearch {
    static let format = """
    Reply in exactly this format, plain text, no markdown:
    ANSWER: one or two short sentences that answer the question directly.
    POINTS:
    - three to six short key facts, one per line, with numbers and dates where useful
    """

    static func run(_ question: String, apiKey: String) async -> Result<JarvisResearchResult, JarvisError> {
        let models = await GeminiText.models(apiKey: apiKey)
        let today = Date().formatted(date: .long, time: .omitted)
        // 1. Google Search through Gemini.
        let prompt = "Today is \(today). Research this on the web and answer it.\nQuestion: \(question)\n\n\(format)"
        for model in models.prefix(3) {
            if case .success(let r) = await GeminiText.generate(prompt, model: model, apiKey: apiKey, maxTokens: 700,
                                                                search: true, area: "research") {
                JarvisLog.write("research", "answered with Google Search (\(model)), \(r.sources.count) sources")
                return .success(parse(question, r.text, sources: r.sources.map { JarvisSource(title: $0.title, url: $0.url) },
                                      via: "Google Search"))
            }
        }
        // 2. Today's data (prices, scores, news) can't come from an encyclopedia: let the caller open a search instead.
        if JarvisLive.needsLiveData(question) {
            JarvisLog.write("research", "Google Search refused and the question needs live data")
            return .failure(JarvisError("LIVE"))
        }
        // 3. Wikipedia, then Gemini without tools.
        JarvisLog.write("research", "Google Search refused; trying Wikipedia")
        let pages = await wikipedia(question)
        guard !pages.isEmpty else { return .failure(JarvisError("I couldn't search the web just now, and Wikipedia had nothing on it.")) }
        let context = pages.map { "SOURCE: \($0.title)\n\($0.text)" }.joined(separator: "\n\n")
        let p2 = "Today is \(today). Answer the question using only these sources. If they do not answer it, say so.\n" +
                 "Question: \(question)\n\n\(context)\n\n\(format)"
        for model in models.prefix(3) {
            if case .success(let r) = await GeminiText.generate(p2, model: model, apiKey: apiKey, maxTokens: 700, area: "research") {
                return .success(parse(question, r.text, sources: pages.map { JarvisSource(title: $0.title, url: $0.url) }, via: "Wikipedia"))
            }
        }
        return .failure(JarvisError("Gemini could not answer just now (free limit or busy)."))
    }

    /// "ANSWER: … POINTS: - … - …" → parts. Anything unexpected becomes the answer. Pure, so it is tested.
    static func parse(_ question: String, _ text: String, sources: [JarvisSource], via: String) -> JarvisResearchResult {
        var answer = "", points: [String] = []
        var inPoints = false
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.uppercased().hasPrefix("ANSWER:") { answer = String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces); continue }
            if line.uppercased().hasPrefix("POINTS") { inPoints = true; continue }
            if inPoints, line.hasPrefix("-") || line.hasPrefix("•") || line.hasPrefix("*") {
                let p = line.drop(while: { "-•* ".contains($0) }).trimmingCharacters(in: .whitespaces)
                if !p.isEmpty { points.append(p.replacingOccurrences(of: "**", with: "")) }
            } else if !inPoints, answer.isEmpty == false, !line.isEmpty {
                answer += " " + line
            }
        }
        if answer.isEmpty { answer = text.split(separator: "\n").first.map(String.init) ?? text }
        // Same page twice (Google returns one link per passage): keep the first.
        var seen = Set<String>()
        let unique = sources.filter { seen.insert($0.title.lowercased()).inserted }
        return JarvisResearchResult(question: question, answer: answer.replacingOccurrences(of: "**", with: ""),
                                    points: Array(points.prefix(6)), sources: Array(unique.prefix(5)), via: via)
    }

    // MARK: Wikipedia

    struct Page { let title: String; let url: String; let text: String }

    /// Top 2 English Wikipedia articles for the question, plain text, about 4,000 characters each.
    static func wikipedia(_ question: String) async -> [Page] {
        func get(_ items: [URLQueryItem]) async -> [String: Any]? {
            var c = URLComponents(string: "https://en.wikipedia.org/w/api.php")!
            c.queryItems = items + [URLQueryItem(name: "format", value: "json"), URLQueryItem(name: "formatversion", value: "2")]
            var req = URLRequest(url: c.url!, timeoutInterval: 10)
            req.httpShouldHandleCookies = false
            req.setValue("DevDash-Jarvis/1.4 (personal macOS assistant)", forHTTPHeaderField: "User-Agent")
            guard let (data, _) = try? await URLSession(configuration: .ephemeral).data(for: req) else { return nil }
            return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        }
        guard let s = await get([URLQueryItem(name: "action", value: "query"), URLQueryItem(name: "list", value: "search"),
                                 URLQueryItem(name: "srsearch", value: question), URLQueryItem(name: "srlimit", value: "2")]),
              let hits = (s["query"] as? [String: Any])?["search"] as? [[String: Any]] else { return [] }
        var out: [Page] = []
        for h in hits {
            guard let title = h["title"] as? String,
                  let e = await get([URLQueryItem(name: "action", value: "query"), URLQueryItem(name: "prop", value: "extracts"),
                                     URLQueryItem(name: "explaintext", value: "1"), URLQueryItem(name: "exchars", value: "4000"),
                                     URLQueryItem(name: "titles", value: title)]),
                  let page = ((e["query"] as? [String: Any])?["pages"] as? [[String: Any]])?.first,
                  let text = page["extract"] as? String, !text.isEmpty else { continue }
            let slug = title.replacingOccurrences(of: " ", with: "_").addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? title
            out.append(Page(title: title, url: "https://en.wikipedia.org/wiki/\(slug)", text: text))
        }
        return out
    }
}
