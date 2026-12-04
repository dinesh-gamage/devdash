//
//  JarvisDefaults.swift
//  DevDash
//
//  The user's defaults, as a short list: home currency, home city, and anything else they ask Jarvis to keep
//  (units, usual playlist…). Jarvis asks once, offers to save, then uses them whenever a request leaves them out.
//  The list is a few short lines in each conversation's context. Shown live in a Jarvis window and in Settings.
//

import Foundation
import Combine

@MainActor
final class JarvisDefaults: ObservableObject {
    static let shared = JarvisDefaults()
    private static let key = "jarvis.defaults"

    /// Name → value, e.g. "currency" → "LKR". Names are lower case.
    @Published private(set) var items: [String: String] = [:]

    private init() {
        items = UserDefaults.standard.dictionary(forKey: Self.key) as? [String: String] ?? [:]
        // Earlier versions kept these two separately.
        for k in ["currency", "city"] {
            if items[k] == nil, let v = UserDefaults.standard.string(forKey: "jarvis.default.\(k)"), !v.isEmpty { items[k] = v }
        }
    }

    var currency: String { items["currency"] ?? "" }
    var city: String { items["city"] ?? "" }

    /// Sorted for display: currency and city first.
    var list: [(name: String, value: String)] {
        items.sorted { a, b in
            let order = ["currency": 0, "city": 1]
            return (order[a.key] ?? 2, a.key) < (order[b.key] ?? 2, b.key)
        }.map { ($0.key, $0.value) }
    }

    /// For the persona.
    var context: String {
        let set = list.map { "\($0.name) = \($0.value)" }.joined(separator: "; ")
        return "Defaults: " + (set.isEmpty ? "none set yet" : set) + "."
    }

    nonisolated static func currencyCode(_ s: String) -> String? {
        let c = s.trimmingCharacters(in: .whitespaces).uppercased()
        return c.count == 3 && c.allSatisfy({ $0.isLetter && $0.isASCII }) ? c : nil
    }

    nonisolated static func normalName(_ s: String) -> String {
        let n = s.lowercased().trimmingCharacters(in: .whitespaces)
        return ["location", "place", "home city", "home"].contains(n) ? "city" : (n == "home currency" ? "currency" : n)
    }

    func set(_ kind: String, _ value: String) -> [String: Any] {
        let name = Self.normalName(kind)
        var v = value.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !v.isEmpty else { return ["error": "Give a name and a value."] }
        if name == "currency" {
            guard let c = Self.currencyCode(v) else { return ["error": "Use a three-letter currency code, like LKR."] }
            v = c
        }
        items[name] = Redactor.clean(v).text
        save()
        JarvisLog.write("defaults", "\(name) = \(v)")
        return ["ok": true, "saved": "\(name) = \(v)"]
    }

    func remove(_ name: String) {
        items[Self.normalName(name)] = nil
        save()
    }

    private func save() { UserDefaults.standard.set(items, forKey: Self.key) }
}
