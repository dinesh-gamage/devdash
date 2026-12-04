//
//  CredentialsManager.swift
//  DevDash
//
//  Created by Dinesh Gamage on 2026-02-21.
//
//  All credentials, secrets included, live in one sealed SecretVault item (`credentials.v2`).
//  The vault opens with the start-up login, so there are no further prompts.
//

import Foundation
import SwiftUI
import AppKit
import Combine
import os

// MARK: - Import / export format

/// File format for export, import and backup. Older files used `password` / `accessToken` /
/// `recoveryCodes`. Those still import and become secret fields.
struct ImportCredential: Codable {
    var id: String?
    var title: String
    var project: String?
    var category: String
    var username: String?
    var url: String?
    var password: String?
    var accessToken: String?
    var recoveryCodes: String?
    var additionalFields: [ImportCredentialField]?
    var notes: String?
    var createdAt: Double?
    var lastModified: Double?

    enum CodingKeys: String, CodingKey {
        case id, title, project, category, username, url, password, accessToken, recoveryCodes, additionalFields, notes, createdAt, lastModified
    }

    init(_ c: Credential) {
        id = c.id.uuidString
        title = c.title
        project = c.project
        category = c.category
        username = c.username
        url = c.url
        additionalFields = c.fields.map { ImportCredentialField(key: $0.key, value: $0.value, isSecret: $0.isSecret) }
        notes = c.notes
        createdAt = c.createdAt.timeIntervalSince1970
        lastModified = c.lastModified.timeIntervalSince1970
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        project = try c.decodeIfPresent(String.self, forKey: .project)
        category = try c.decodeIfPresent(String.self, forKey: .category) ?? CredentialCategory.other
        username = try c.decodeIfPresent(String.self, forKey: .username)
        url = try c.decodeIfPresent(String.self, forKey: .url)
        password = try c.decodeIfPresent(String.self, forKey: .password)
        accessToken = try c.decodeIfPresent(String.self, forKey: .accessToken)
        recoveryCodes = try c.decodeIfPresent(String.self, forKey: .recoveryCodes)
        additionalFields = try c.decodeIfPresent([ImportCredentialField].self, forKey: .additionalFields)
        notes = try c.decodeIfPresent(String.self, forKey: .notes)
        createdAt = Self.time(c, .createdAt)
        lastModified = Self.time(c, .lastModified)
    }

    /// Unix seconds or an ISO 8601 string.
    private static func time(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Double? {
        if let d = try? c.decodeIfPresent(Double.self, forKey: key) { return d }
        guard let s = try? c.decodeIfPresent(String.self, forKey: key) else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return (f.date(from: s) ?? ISO8601DateFormatter().date(from: s))?.timeIntervalSince1970
    }

    var credential: Credential {
        var fields: [CredentialField] = []
        for (key, value) in [("Password", password), ("Access Token", accessToken), ("Recovery Codes", recoveryCodes)] {
            if let value, !value.isEmpty { fields.append(CredentialField(key: key, value: value, isSecret: true)) }
        }
        fields += (additionalFields ?? []).map { CredentialField(key: $0.key, value: $0.value, isSecret: $0.isSecret) }
        let project = project?.trimmingCharacters(in: .whitespaces)
        return Credential(
            id: id.flatMap(UUID.init(uuidString:)) ?? UUID(),
            title: title, project: project?.isEmpty == false ? project : nil, category: category,
            url: url, username: username, fields: fields, notes: notes,
            createdAt: createdAt.map(Date.init(timeIntervalSince1970:)) ?? Date(),
            lastModified: lastModified.map(Date.init(timeIntervalSince1970:)) ?? Date())
    }
}

struct ImportCredentialField: Codable {
    let key: String
    let value: String
    let isSecret: Bool
}

// MARK: - Manager

@MainActor
class CredentialsManager: ObservableObject {
    @Published private(set) var credentials: [Credential] = []
    @Published private(set) var isLoading = true
    @Published private(set) var loadError: String?

    static let vaultItem = "credentials.v2"
    private static let log = Logger(subsystem: "dinesh.gamage.DevDash", category: "credentials")
    private let auth = BiometricAuthManager.shared
    private weak var alertQueue: AlertQueue?
    private weak var toastQueue: ToastQueue?

    init(alertQueue: AlertQueue? = nil, toastQueue: ToastQueue? = nil) {
        self.alertQueue = alertQueue
        self.toastQueue = toastQueue
        Task { await load() }
    }

    /// Project names in use, sorted.
    var projects: [String] {
        Array(Set(credentials.compactMap(\.project))).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    // MARK: Load / save

    func load() async {
        await auth.waitUntilAuthenticated()
        defer { isLoading = false }
        do {
            if let data = try SecretVault.shared.value(Self.vaultItem, context: auth.getAuthenticatedContext()) {
                credentials = try JSONDecoder().decode([Credential].self, from: data)
            } else {
                try migrateFromV1()
            }
            loadError = nil
        } catch {
            Self.log.error("load failed: \(String(describing: error), privacy: .public)")
            loadError = error.localizedDescription
        }
    }

    private func save() throws {
        try SecretVault.shared.set(try JSONEncoder().encode(credentials), for: Self.vaultItem, context: auth.getAuthenticatedContext())
    }

    // MARK: CRUD

    /// Adds or replaces (by id).
    func upsert(_ credential: Credential) throws {
        var c = credential
        c.title = c.title.trimmingCharacters(in: .whitespaces)
        c.project = c.project?.trimmingCharacters(in: .whitespaces)
        if c.project?.isEmpty == true { c.project = nil }
        c.fields = c.fields.filter { !$0.key.trimmingCharacters(in: .whitespaces).isEmpty || !$0.value.isEmpty }
        c.lastModified = Date()
        let old = credentials
        if let i = credentials.firstIndex(where: { $0.id == c.id }) { credentials[i] = c } else { credentials.append(c) }
        do { try save() } catch { credentials = old; throw error }
        toastQueue?.enqueue(message: "'\(c.title)' saved")
    }

    // MARK: Groups (the project field)

    /// Moves credentials into a group (nil = Ungrouped). Not an edit of their contents, so lastModified stays.
    func setProject(_ ids: Set<UUID>, to project: String?) {
        let p = project?.trimmingCharacters(in: .whitespaces)
        let target = (p?.isEmpty ?? true) ? nil : p
        let old = credentials
        for i in credentials.indices where ids.contains(credentials[i].id) { credentials[i].project = target }
        guard credentials != old else { return }
        do { try save() } catch {
            credentials = old
            alertQueue?.enqueue(title: "Move Failed", message: error.localizedDescription)
        }
    }

    /// Every credential in `project` (case-insensitive) gets `name`; nil empties the group.
    func renameProject(_ project: String, to name: String?) {
        let ids = Set(credentials.filter { ($0.project ?? "").caseInsensitiveCompare(project) == .orderedSame }.map(\.id))
        setProject(ids, to: name)
    }

    func delete(_ credential: Credential) {
        let old = credentials
        credentials.removeAll { $0.id == credential.id }
        do { try save() } catch {
            credentials = old
            alertQueue?.enqueue(title: "Delete Failed", message: error.localizedDescription)
        }
    }

    func clearAll() {
        let old = credentials
        credentials = []
        do { try save() } catch {
            credentials = old
            alertQueue?.enqueue(title: "Delete Failed", message: error.localizedDescription)
        }
    }

    /// `project`: nil = all, "" = no project.
    func filtered(search: String, project: String?, category: String?) -> [Credential] {
        credentials
            .filter { project == nil || ($0.project ?? "") == project }
            .filter { category == nil || $0.category == category }
            .filter { $0.matches(search) }
            .sorted { ($0.project ?? "~", $0.title.lowercased()) < ($1.project ?? "~", $1.title.lowercased()) }
    }

    // MARK: Import / export

    var exportItems: [ImportCredential] { credentials.map(ImportCredential.init) }

    /// Writes an `.enc` file sealed with the backup passphrase (Settings → Backup).
    func exportCredentials() {
        do {
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            let sealed = try FileEncryption.shared.encrypt(try enc.encode(exportItems), context: auth.getAuthenticatedContext())
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "credentials-\(Date().formatted(.iso8601.year().month().day())).enc"
            panel.title = "Export Credentials"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            try sealed.write(to: url, options: .atomic)
            toastQueue?.enqueue(message: "Exported \(credentials.count) credentials (encrypted)")
        } catch {
            alertQueue?.enqueue(title: "Export Failed", message: error.localizedDescription)
        }
    }

    /// Reads `.enc` (backup passphrase) or plain JSON. Same title + project updates the existing item.
    func importCredentials() {
        ImportExportManager.shared.importJSON(ImportCredential.self, title: "Import Credentials", context: auth.getAuthenticatedContext()) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let items):
                do {
                    let (added, updated) = try self.merge(items.map(\.credential))
                    self.toastQueue?.enqueue(message: "Imported \(added) new, updated \(updated)")
                } catch {
                    self.alertQueue?.enqueue(title: "Import Failed", message: error.localizedDescription)
                }
            case .failure(.userCancelled):
                break
            case .failure(let error):
                self.alertQueue?.enqueue(title: "Import Failed", message: error.localizedDescription)
            }
        }
    }

    @discardableResult
    func merge(_ incoming: [Credential]) throws -> (added: Int, updated: Int) {
        let old = credentials
        var added = 0, updated = 0
        for var c in incoming {
            if let i = credentials.firstIndex(where: { $0.matchKey == c.matchKey }) {
                c.id = credentials[i].id
                c.createdAt = credentials[i].createdAt
                credentials[i] = c
                updated += 1
            } else {
                if credentials.contains(where: { $0.id == c.id }) { c.id = UUID() }
                credentials.append(c)
                added += 1
            }
        }
        do { try save() } catch { credentials = old; throw error }
        return (added, updated)
    }

    // MARK: Migration from v1 (UserDefaults metadata + one vault item per secret)

    private struct V1Field: Codable { let id: UUID; let key: String; let value: String; let isSecret: Bool }
    private struct V1Credential: Codable {
        let id: UUID
        let title: String
        let category: String
        let url: String?
        let username: String?
        let passwordKeychainKey: String
        let accessTokenKeychainKey: String?
        let recoveryCodesKeychainKey: String?
        let additionalFields: [V1Field]
        let notes: String?
        let createdAt: Date
        let lastModified: Date
    }

    private func migrateFromV1() throws {
        guard let data = UserDefaults.standard.data(forKey: "credentials"),
              let old = try? JSONDecoder().decode([V1Credential].self, from: data) else { return }
        let keychain = KeychainManager.shared
        let ctx = auth.getAuthenticatedContext()
        var missing = 0
        credentials = old.map { o in
            var fields: [CredentialField] = []
            var notes = o.notes ?? ""
            func secret(_ name: String, _ key: String?) {
                guard let key else { return }
                if let v = try? keychain.retrieve(key, context: ctx) {
                    if !v.isEmpty { fields.append(CredentialField(key: name, value: v, isSecret: true)) }
                } else {
                    missing += 1
                    notes += (notes.isEmpty ? "" : "\n") + "\(name) could not be migrated."
                }
            }
            secret("Password", o.passwordKeychainKey)
            secret("Access Token", o.accessTokenKeychainKey)
            secret("Recovery Codes", o.recoveryCodesKeychainKey)
            for f in o.additionalFields {
                if f.isSecret { secret(f.key, f.value) } else { fields.append(CredentialField(id: f.id, key: f.key, value: f.value, isSecret: false)) }
            }
            return Credential(id: o.id, title: o.title, category: o.category, url: o.url, username: o.username,
                              fields: fields, notes: notes.isEmpty ? nil : notes, createdAt: o.createdAt, lastModified: o.lastModified)
        }
        try save()
        Self.log.notice("migrated \(old.count) credentials to v2, \(missing) secrets missing")
        // Saved: drop the old copies. Keep them all if any secret could not be read, so nothing is lost.
        guard missing == 0 else { return }
        for o in old {
            for key in [o.passwordKeychainKey, o.accessTokenKeychainKey, o.recoveryCodesKeychainKey].compactMap({ $0 })
                + o.additionalFields.filter(\.isSecret).map(\.value) {
                try? keychain.delete(key)
            }
        }
        UserDefaults.standard.removeObject(forKey: "credentials")
    }
}
