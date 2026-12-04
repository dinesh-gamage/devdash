//
//  JarvisLive.swift
//  DevDash
//
//  Live numbers from free public services, no key and no account:
//  - Exchange rates: Frankfurter (European Central Bank reference rates, ~30 major currencies), then
//    ExchangeRate-API's open endpoint (166 currencies incl. LKR, updated daily) for the rest.
//  - Weather: Open-Meteo (place lookup, then current conditions and today's forecast).
//

import Foundation

nonisolated enum JarvisLive {
    private static func json(_ url: URL) async -> [String: Any]? {
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.httpShouldHandleCookies = false
        guard let (data, resp) = try? await URLSession(configuration: .ephemeral).data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    // MARK: Exchange rates

    static func rate(from: String, to: String, amount: Double) async -> Result<(lines: [String], answer: String), JarvisError> {
        let f = from.uppercased().trimmingCharacters(in: .whitespaces), t = to.uppercased().trimmingCharacters(in: .whitespaces)
        guard f.count == 3, t.count == 3, f.allSatisfy(\.isLetter), t.allSatisfy(\.isLetter) else {
            return .failure(JarvisError("Use three-letter currency codes, like USD and INR."))
        }
        var c = URLComponents(string: "https://api.frankfurter.dev/v1/latest")!
        c.queryItems = [URLQueryItem(name: "base", value: f), URLQueryItem(name: "symbols", value: t),
                        URLQueryItem(name: "amount", value: String(amount))]
        guard let o = await json(c.url!), let rates = o["rates"] as? [String: Any], let v = (rates[t] as? NSNumber)?.doubleValue else {
            return await openRate(from: f, to: t, amount: amount)
        }
        let date = o["date"] as? String ?? "latest"
        let amt = amount == 1 ? "1" : String(format: "%g", amount)
        let answer = "\(amt) \(f) = \(String(format: "%.2f", v)) \(t)"
        return .success(([answer, "Reference rate of \(date) (European Central Bank)",
                          "Banks and cards add their own margin"], answer + " (rate of \(date))"))
    }

    /// Wider list (166 currencies), updated once a day. Attribution required by the provider.
    private static func openRate(from f: String, to t: String, amount: Double) async -> Result<(lines: [String], answer: String), JarvisError> {
        guard let o = await json(URL(string: "https://open.er-api.com/v6/latest/\(f)")!), o["result"] as? String == "success",
              let rates = o["rates"] as? [String: Any], let r = (rates[t] as? NSNumber)?.doubleValue else {
            return .failure(JarvisError("No rate found for \(f) to \(t)."))
        }
        let v = r * amount
        let when = (o["time_last_update_utc"] as? String).map { String($0.prefix(16)) } ?? "today"
        let amt = amount == 1 ? "1" : String(format: "%g", amount)
        let answer = "\(amt) \(f) = \(String(format: "%.2f", v)) \(t)"
        return .success(([answer, "Rate of \(when) (ExchangeRate-API)", "Banks and cards add their own margin"],
                         answer + " (updated \(when))"))
    }

    // MARK: Weather

    static func weather(_ place: String) async -> Result<(title: String, lines: [String], answer: String), JarvisError> {
        var g = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")!
        g.queryItems = [URLQueryItem(name: "name", value: place), URLQueryItem(name: "count", value: "1")]
        guard let geo = await json(g.url!), let hit = (geo["results"] as? [[String: Any]])?.first,
              let lat = hit["latitude"] as? Double, let lon = hit["longitude"] as? Double else {
            return .failure(JarvisError("I couldn't find a place called \(place)."))
        }
        let name = [hit["name"] as? String, hit["country"] as? String].compactMap { $0 }.joined(separator: ", ")
        var w = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        w.queryItems = [URLQueryItem(name: "latitude", value: String(lat)), URLQueryItem(name: "longitude", value: String(lon)),
                        URLQueryItem(name: "current", value: "temperature_2m,apparent_temperature,weather_code,wind_speed_10m,relative_humidity_2m"),
                        URLQueryItem(name: "daily", value: "temperature_2m_max,temperature_2m_min,precipitation_probability_max"),
                        URLQueryItem(name: "timezone", value: "auto"), URLQueryItem(name: "forecast_days", value: "1")]
        guard let o = await json(w.url!), let cur = o["current"] as? [String: Any] else {
            return .failure(JarvisError("The weather service did not answer."))
        }
        func num(_ d: [String: Any]?, _ k: String) -> Double? { (d?[k] as? NSNumber)?.doubleValue }
        func first(_ k: String) -> Double? { ((o["daily"] as? [String: Any])?[k] as? [NSNumber])?.first?.doubleValue }
        let sky = describe(Int(num(cur, "weather_code") ?? -1))
        let temp = num(cur, "temperature_2m").map { String(format: "%.0f°C", $0) } ?? "?"
        var lines = ["\(sky), \(temp)"]
        if let f = num(cur, "apparent_temperature") { lines.append(String(format: "Feels like %.0f°C", f)) }
        if let h = num(cur, "relative_humidity_2m") { lines.append(String(format: "Humidity %.0f%%", h)) }
        if let wnd = num(cur, "wind_speed_10m") { lines.append(String(format: "Wind %.0f km/h", wnd)) }
        if let hi = first("temperature_2m_max"), let lo = first("temperature_2m_min") { lines.append(String(format: "Today %.0f° / %.0f°", hi, lo)) }
        if let rain = first("precipitation_probability_max") { lines.append(String(format: "Chance of rain %.0f%%", rain)) }
        return .success((name, lines, "\(name): \(sky.lowercased()), \(temp)" + (first("precipitation_probability_max").map { String(format: ", %.0f%% chance of rain", $0) } ?? "")))
    }

    /// WMO weather codes in plain words.
    static func describe(_ code: Int) -> String {
        switch code {
        case 0: "Clear"; case 1: "Mostly clear"; case 2: "Partly cloudy"; case 3: "Overcast"
        case 45, 48: "Fog"; case 51, 53, 55, 56, 57: "Drizzle"; case 61, 63, 65, 66, 67: "Rain"
        case 71, 73, 75, 77: "Snow"; case 80, 81, 82: "Rain showers"; case 85, 86: "Snow showers"
        case 95, 96, 99: "Thunderstorm"; default: "Unknown"
        }
    }

    /// Questions that need today's data (prices, rates, scores, news): stale encyclopedia text is not good enough.
    static func needsLiveData(_ q: String) -> Bool {
        let words = ["price", "rate", "exchange", "today", "now", "current", "latest", "score", "news", "stock", "weather",
                     "forecast", "live", "this week", "tonight", "tomorrow", "result", "traffic"]
        let low = q.lowercased()
        return words.contains { low.contains($0) }
    }
}
