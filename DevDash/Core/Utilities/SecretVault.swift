//
//  SecretVault.swift
//  DevDash
//
//  DevDash's secret store. Values are sealed with AES-GCM under a key derived from a
//  Secure Enclave key that never leaves this Mac and needs the user's presence (Touch ID or
//  the Mac password). The start-up login's authenticated LAContext unlocks it, so there is no
//  further prompt for the rest of the session — and no Keychain prompts after rebuilds, because
//  nothing depends on the app's code signature.
//
//  Files (in ~/Library/Application Support/DevDash/Vault, owner-only):
//    enclave-key  the Secure Enclave key's encrypted handle (useless on any other Mac)
//    vault.json   { version, peerPublicKey, items: { name: sealed value } }
//

import Foundation
import CryptoKit
import LocalAuthentication
import Security
import os

final class SecretVault: @unchecked Sendable {
    static let shared = SecretVault()
    static let log = Logger(subsystem: "dinesh.gamage.DevDash", category: "vault")

    private struct File: Codable {
        var version = 1
        var peerPublicKey: Data           // x9.63; the matching private key was discarded
        var items: [String: Data] = [:]   // AES-GCM combined box; the item name is bound in as AAD
    }

    private let lock = NSLock()
    private let folder: URL
    private var file: File?
    private var key: SymmetricKey?        // cached for the session once unlocked

    private init() {
        folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DevDash/Vault", isDirectory: true)
    }

    private var vaultURL: URL { folder.appendingPathComponent("vault.json") }
    private var enclaveKeyURL: URL { folder.appendingPathComponent("enclave-key") }

    /// The rule on the Secure Enclave key: usable only with the user present (Touch ID or password).
    /// nil when this Mac has no Secure Enclave.
    static let accessControl: SecAccessControl? = SecureEnclave.isAvailable
        ? SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage, .userPresence], nil)
        : nil

    // MARK: - API

    /// Unlocks (or creates) the vault with a context that already authorized `accessControl`.
    func open(context: LAContext) throws {
        lock.lock(); defer { lock.unlock() }
        _ = try unlock(context)
    }

    func contains(_ name: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return (try? loadFile())?.items[name] != nil
    }

    /// The value, or nil if there is none. Unlocks the vault on first use.
    func value(_ name: String, context: LAContext?) throws -> Data? {
        lock.lock(); defer { lock.unlock() }
        guard let sealed = try loadFile()?.items[name] else { return nil }
        let box = try AES.GCM.SealedBox(combined: sealed)
        return try AES.GCM.open(box, using: try unlock(context), authenticating: Data(name.utf8))
    }

    func set(_ data: Data, for name: String, context: LAContext?) throws {
        lock.lock(); defer { lock.unlock() }
        let key = try unlock(context)
        guard var f = try loadFile() else { throw KeychainError.invalidData }
        f.items[name] = try AES.GCM.seal(data, using: key, authenticating: Data(name.utf8)).combined
        try save(f)
    }

    func remove(_ name: String) throws {
        lock.lock(); defer { lock.unlock() }
        guard var f = try loadFile(), f.items.removeValue(forKey: name) != nil else { return }
        try save(f)
    }

    func removeAll() throws {
        lock.lock(); defer { lock.unlock() }
        guard var f = try loadFile() else { return }
        f.items = [:]
        try save(f)
    }

    /// Forgets the session key (called when the login session ends); the next read needs the user again.
    func lockVault() {
        lock.lock(); defer { lock.unlock() }
        key = nil
    }

    // MARK: - Key

    private func unlock(_ context: LAContext?) throws -> SymmetricKey {
        if let key { return key }
        // Only the start-up login unlocks the vault; a read before it must not raise its own prompt.
        guard let context else { throw KeychainError.vaultLocked }
        let enclaveKey: SecureEnclave.P256.KeyAgreement.PrivateKey
        if let blob = try? Data(contentsOf: enclaveKeyURL), let f = try loadFile() {
            enclaveKey = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: blob, authenticationContext: context)
            key = try derive(enclaveKey, peer: P256.KeyAgreement.PublicKey(x963Representation: f.peerPublicKey))
        } else {
            // First use: a new Secure Enclave key that only works with the user present.
            guard let access = Self.accessControl else { throw KeychainError.unexpectedStatus(errSecNotAvailable) }
            enclaveKey = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access, authenticationContext: context)
            let peer = P256.KeyAgreement.PrivateKey()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try write(enclaveKey.dataRepresentation, to: enclaveKeyURL)
            try save(File(peerPublicKey: peer.publicKey.x963Representation))
            key = try derive(enclaveKey, peer: peer.publicKey)
        }
        return key!
    }

    private func derive(_ enclaveKey: SecureEnclave.P256.KeyAgreement.PrivateKey, peer: P256.KeyAgreement.PublicKey) throws -> SymmetricKey {
        try enclaveKey.sharedSecretFromKeyAgreement(with: peer)
            .hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data("DevDash vault v1".utf8), sharedInfo: Data(), outputByteCount: 32)
    }

    // MARK: - File

    private func loadFile() throws -> File? {
        if let file { return file }
        guard let data = try? Data(contentsOf: vaultURL) else { return nil }
        file = try JSONDecoder().decode(File.self, from: data)
        return file
    }

    private func save(_ f: File) throws {
        try write(try JSONEncoder().encode(f), to: vaultURL)
        file = f
    }

    private func write(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
