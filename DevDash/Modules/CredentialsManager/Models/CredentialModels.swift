//
//  CredentialModels.swift
//  DevDash
//
//  Created by Dinesh Gamage on 2026-02-21.
//

import Foundation
import Security

// MARK: - Credential Field

struct CredentialField: Identifiable, Codable, Hashable {
    var id = UUID()
    var key: String
    var value: String
    var isSecret: Bool
}

// MARK: - Credential

/// One credential. The whole list, secrets included, is stored as one sealed item in SecretVault.
struct Credential: Identifiable, Codable, Equatable, Hashable {
    var id = UUID()
    var title: String
    var project: String?
    var category: String
    var url: String?
    var username: String?
    var fields: [CredentialField] = []
    var notes: String?
    var createdAt = Date()
    var lastModified = Date()

    /// Matching key for import: title + project, trimmed, case-insensitive.
    var matchKey: String {
        [title, project ?? ""].map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.joined(separator: "|")
    }

    func matches(_ search: String) -> Bool {
        guard !search.isEmpty else { return true }
        let haystack = [title, project, category, username, url, notes].compactMap { $0 } + fields.map(\.key)
        return haystack.contains { $0.localizedCaseInsensitiveContains(search) }
    }
}

// MARK: - Credential Category

struct CredentialCategory {
    static let databases = "Databases"
    static let apiKeys = "API Keys"
    static let ssh = "SSH"
    static let websites = "Websites"
    static let servers = "Servers"
    static let applications = "Applications"
    static let other = "Other"

    static let all = [databases, apiKeys, ssh, websites, servers, applications, other]

    static func icon(_ category: String) -> String {
        switch category {
        case databases: return "cylinder.fill"
        case apiKeys: return "network"
        case ssh: return "terminal.fill"
        case websites: return "globe"
        case servers: return "server.rack"
        case applications: return "app.fill"
        default: return "key.fill"
        }
    }
}

// MARK: - Password generator

enum PasswordGenerator {
    private static let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789!@#%^*-_=+")

    /// Random password from the system's secure random source. Rejection sampling keeps it unbiased.
    static func make(length: Int = 24) -> String {
        var out = ""
        while out.count < length {
            var byte: UInt8 = 0
            guard SecRandomCopyBytes(kSecRandomDefault, 1, &byte) == errSecSuccess else { continue }
            let limit = 256 - 256 % alphabet.count
            if Int(byte) < limit { out.append(alphabet[Int(byte) % alphabet.count]) }
        }
        return out
    }
}
