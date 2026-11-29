//
//  KeychainManager.swift
//  DevDash
//
//  Created by Dinesh Gamage on 2026-02-21.
//

import Foundation
import Security
import LocalAuthentication
import os

enum KeychainError: Error, LocalizedError {
    case duplicateItem
    case itemNotFound
    case invalidData
    case unexpectedStatus(OSStatus)
    case unableToEncode
    case unableToDecode
    case vaultLocked

    var errorDescription: String? {
        switch self {
        case .duplicateItem:
            return "Item already exists in keychain"
        case .itemNotFound:
            return "Item not found in keychain"
        case .invalidData:
            return "Invalid data format"
        case .unexpectedStatus(let status):
            return "Keychain error: \(status)"
        case .unableToEncode:
            return "Unable to encode data"
        case .unableToDecode:
            return "Unable to decode data"
        case .vaultLocked:
            return "DevDash is locked. Log in first."
        }
    }
}

class KeychainManager {
    static let shared = KeychainManager()

    private let service = "com.devdash.credentials"

    private init() {}

    // MARK: - Save

    /// Save a string value to keychain
    func save(_ value: String, for key: String, context: LAContext? = nil) throws {
        guard let data = value.data(using: .utf8) else {
            throw KeychainError.unableToEncode
        }

        try save(data, for: key, context: context)
    }

    /// Save data. It goes to DevDash's Secure Enclave vault (see SecretVault), which the start-up login unlocks.
    func save(_ data: Data, for key: String, context: LAContext? = nil) throws {
        try SecretVault.shared.set(data, for: key, context: context)
    }

    // MARK: - Retrieve

    /// Retrieve a string value from keychain
    func retrieve(_ key: String, context: LAContext? = nil) throws -> String {
        let data = try retrieveData(key, context: context)

        guard let value = String(data: data, encoding: .utf8) else {
            throw KeychainError.unableToDecode
        }

        return value
    }

    /// Retrieve data. Reads the vault; a value still only in the old Keychain is read from there once
    /// (the last Keychain prompt for it) and copied into the vault. The Keychain copy is left in place.
    func retrieveData(_ key: String, context: LAContext? = nil) throws -> Data {
        do {
            if let data = try SecretVault.shared.value(key, context: context) { return data }
        } catch {
            SecretVault.log.error("vault read \(key, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            throw error
        }
        let data: Data
        do { data = try legacyRetrieveData(key, context: context) } catch {
            SecretVault.log.error("keychain read \(key, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            throw error
        }
        do { try SecretVault.shared.set(data, for: key, context: context) } catch {
            SecretVault.log.error("vault move \(key, privacy: .public) failed (context: \(context != nil, privacy: .public)): \(String(describing: error), privacy: .public)")
            throw error
        }
        SecretVault.log.notice("moved \(key, privacy: .public) into the vault")
        return data
    }

    private func legacyRetrieveData(_ key: String, context: LAContext? = nil) throws -> Data {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        // Pass authenticated context to prevent password prompts
        // This tells Security framework to use the already-authenticated session
        if let context = context {
            query[kSecUseAuthenticationContext as String] = context
        }

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        guard status == errSecSuccess else {
            if status == errSecItemNotFound {
                throw KeychainError.itemNotFound
            }
            throw KeychainError.unexpectedStatus(status)
        }

        guard let data = result as? Data else {
            throw KeychainError.invalidData
        }

        return data
    }

    // MARK: - Delete

    /// Delete an item from the vault and the old Keychain.
    func delete(_ key: String) throws {
        try SecretVault.shared.remove(key)
        try legacyDelete(key)
    }

    private func legacyDelete(_ key: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]

        let status = SecItemDelete(query as CFDictionary)

        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.unexpectedStatus(status)
        }
    }

    /// Delete all items from the vault and the old Keychain.
    func deleteAll() throws {
        try SecretVault.shared.removeAll()
        try legacyDeleteAll()
    }

    private func legacyDeleteAll() throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service
        ]

        let status = SecItemDelete(query as CFDictionary)

        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.unexpectedStatus(status)
        }
    }

    // MARK: - Existence Check

    /// Check if an item exists (vault, or not yet moved from the old Keychain). Never prompts.
    func exists(_ key: String) -> Bool {
        SecretVault.shared.contains(key) || legacyExists(key)
    }

    private func legacyExists(_ key: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: false
        ]

        let status = SecItemCopyMatching(query as CFDictionary, nil)
        return status == errSecSuccess
    }
}
