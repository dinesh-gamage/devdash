//
//  WhatsAppDrafter.swift
//  DevDash
//
//  Opens a WhatsApp chat with the message typed in, using WhatsApp's own link (whatsapp://send). Never sends.
//  The number comes from what the user said, or from macOS Contacts by name (asks for Contacts access once;
//  only phone numbers of matching names are read). With no number, WhatsApp opens its chat picker with the text.
//

import AppKit
import Contacts

nonisolated enum WhatsAppDrafter {
    enum Result { case drafted(String), picker(String), failed(String) }

    static func draft(_ text: String, to who: String, number spoken: String) async -> Result {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .failed("No message to draft.") }
        guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: "net.whatsapp.WhatsApp") != nil
                || NSWorkspace.shared.urlForApplication(toOpen: URL(string: "whatsapp://send")!) != nil else {
            return .failed("WhatsApp is not installed.")
        }
        var number = digits(spoken)
        var name = who
        if number.isEmpty, !who.isEmpty {
            switch await lookUp(who) {
            case .success(let hit): (name, number) = hit
            case .failure(let e):
                open(text: text, phone: nil)
                return .picker("\(e.text) WhatsApp is open with the message; pick the chat.")
            }
        }
        if number.isEmpty {
            open(text: text, phone: nil)
            return .picker("WhatsApp is open with the message; pick the chat.")
        }
        open(text: text, phone: number)
        return .drafted(name.isEmpty ? number : name)
    }

    private static func open(text: String, phone: String?) {
        var c = URLComponents()
        c.scheme = "whatsapp"; c.host = "send"
        var q: [URLQueryItem] = []
        if let phone { q.append(URLQueryItem(name: "phone", value: phone)) }
        q.append(URLQueryItem(name: "text", value: text))
        c.queryItems = q
        if let url = c.url { DispatchQueue.main.async { NSWorkspace.shared.open(url) } }
    }

    /// International digits only: "+94 77 123 4567" → "94771234567". A local number (leading 0) cannot be used.
    static func digits(_ s: String) -> String {
        var d = s.filter(\.isNumber)
        if d.hasPrefix("00") { d.removeFirst(2) }
        return d.count >= 8 ? d : ""
    }

    /// One contact whose name contains every spoken word, with one usable mobile number.
    static func lookUp(_ who: String) async -> Swift.Result<(String, String), JarvisError> {
        let store = CNContactStore()
        let status = CNContactStore.authorizationStatus(for: .contacts)
        if status == .notDetermined {
            let ok = (try? await store.requestAccess(for: .contacts)) ?? false
            if !ok { return .failure(JarvisError("No access to Contacts.")) }
        } else if status != .authorized {
            return .failure(JarvisError("No access to Contacts (System Settings, Privacy and Security, Contacts)."))
        }
        let keys = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactNicknameKey, CNContactPhoneNumbersKey] as [CNKeyDescriptor]
        let words = who.lowercased().split(separator: " ").map(String.init)
        var hits: [CNContact] = []
        let req = CNContactFetchRequest(keysToFetch: keys)
        try? store.enumerateContacts(with: req) { c, _ in
            let name = "\(c.givenName) \(c.familyName) \(c.nickname)".lowercased()
            let parts = name.split(separator: " ")
            if words.allSatisfy({ w in parts.contains { $0.hasPrefix(w) } }) { hits.append(c) }
        }
        func full(_ c: CNContact) -> String { "\(c.givenName) \(c.familyName)".trimmingCharacters(in: .whitespaces) }
        guard hits.count == 1, let c = hits.first else {
            return .failure(JarvisError(hits.isEmpty ? "No contact called \(who)."
                : "Several contacts match \(who): \(hits.prefix(4).map(full).joined(separator: ", ")). Say the full name."))
        }
        let numbers = c.phoneNumbers.map { ($0.label ?? "", $0.value.stringValue) }
        let pick = numbers.first { $0.0 == CNLabelPhoneNumberMobile || $0.0 == CNLabelPhoneNumberiPhone } ?? numbers.first
        guard let raw = pick?.1 else { return .failure(JarvisError("\(full(c)) has no phone number in Contacts.")) }
        let d = raw.trimmingCharacters(in: .whitespaces).hasPrefix("+") || raw.hasPrefix("00") ? digits(raw) : ""
        guard !d.isEmpty else {
            return .failure(JarvisError("\(full(c))'s number in Contacts has no country code (+…), so WhatsApp can't use it."))
        }
        return .success((full(c), d))
    }
}
