//
//  BiometricAuthManager.swift
//  DevDash
//
//  Created by Dinesh Gamage on 2026-02-21.
//

import Foundation
import LocalAuthentication
import Combine
import AppKit
import os

enum BiometricAuthError: Error, LocalizedError {
    case notAvailable
    case authenticationFailed
    case userCancelled
    case systemCancelled
    case passcodeNotSet
    case biometricNotEnrolled
    case unknown(Error)

    var errorDescription: String? {
        switch self {
        case .notAvailable:
            return "Biometric authentication is not available"
        case .authenticationFailed:
            return "Authentication failed"
        case .userCancelled:
            return "Authentication was cancelled"
        case .systemCancelled:
            return "System cancelled authentication"
        case .passcodeNotSet:
            return "Passcode is not set on this device"
        case .biometricNotEnrolled:
            return "No biometric data enrolled"
        case .unknown(let error):
            return error.localizedDescription
        }
    }
}

@MainActor
class BiometricAuthManager: ObservableObject {
    static let shared = BiometricAuthManager()

    @Published private(set) var isAuthenticated = false
    @Published private(set) var biometricType: LABiometryType = .none

    private var context = LAContext()
    private var sessionStartTime: Date?
    private var isAuthenticating = false  // Track if authentication is in progress

    private init() {
        checkBiometricType()
        setupSessionInvalidation()
    }

    // MARK: - Biometric Availability

    private func checkBiometricType() {
        var error: NSError?
        if context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) {
            biometricType = context.biometryType
        } else {
            biometricType = .none
        }
    }

    var isDevicePasswordAvailable: Bool {
        var error: NSError?
        return context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
    }

    var biometricTypeName: String {
        switch biometricType {
        case .faceID:
            return "Face ID"
        case .touchID:
            return "Touch ID"
        case .opticID:
            return "Optic ID"
        case .none:
            return "Device Password"
        @unknown default:
            return "Biometric"
        }
    }

    // MARK: - Authentication

    /// Authenticate user with biometric or device password
    func authenticate(reason: String = "Authenticate to access credentials") async throws {
        // Check if already authenticated in this session
        if isAuthenticated {
            return
        }

        // Reuse existing context if authenticated, don't recreate
        // Creating a new context invalidates the previous one, breaking keychain access
        context.localizedCancelTitle = "Cancel"

        // Always use deviceOwnerAuthentication on macOS for better UX
        // This automatically uses Touch ID if available, with password fallback
        let policy: LAPolicy = .deviceOwnerAuthentication

        var error: NSError?
        guard context.canEvaluatePolicy(policy, error: &error) else {
            if let error = error {
                throw mapLAError(error)
            }
            throw BiometricAuthError.notAvailable
        }

        // Set flag before authentication starts
        isAuthenticating = true

        do {
            // One prompt for everything: authorize the secret vault's key rule (Touch ID or password,
            // the same as .deviceOwnerAuthentication), then open the vault with this context now, so
            // no secret read asks again this session.
            let success: Bool
            if let access = SecretVault.accessControl {
                success = try await context.evaluateAccessControl(access, operation: .useKeyKeyExchange, localizedReason: reason)
                if success {
                    let context = self.context
                    do { try await Task.detached { try SecretVault.shared.open(context: context) }.value } catch {
                        SecretVault.log.error("vault open failed: \(String(describing: error), privacy: .public)")
                    }
                }
            } else {
                success = try await context.evaluatePolicy(policy, localizedReason: reason)
            }

            if success {
                // Authentication successful - context is now authenticated
                // This context can be passed to keychain operations to avoid system prompts
                isAuthenticated = true
                sessionStartTime = Date()
                isAuthenticating = false
            } else {
                isAuthenticating = false
                throw BiometricAuthError.authenticationFailed
            }
        } catch let laError as LAError {
            isAuthenticating = false
            throw mapLAError(laError)
        } catch {
            isAuthenticating = false
            throw BiometricAuthError.unknown(error)
        }
    }

    /// Verify authentication is still valid for this session
    func verifyAuthentication(reason: String = "Authenticate to access credentials") async throws {
        if isAuthenticated {
            return
        }
        try await authenticate(reason: reason)
    }

    /// Returns once the user has logged in (immediately if already).
    func waitUntilAuthenticated() async {
        if isAuthenticated { return }
        for await ok in $isAuthenticated.values where ok { return }
    }

    /// Get the authenticated context for use in keychain operations
    /// Returns nil if not authenticated
    func getAuthenticatedContext() -> LAContext? {
        guard isAuthenticated else {
            return nil
        }
        return context
    }

    /// Invalidate current session
    func invalidateSession() {
        // Don't invalidate if authentication is in progress
        // This prevents the auth dialog from being cancelled when it takes focus
        if isAuthenticating {
            return
        }

        isAuthenticated = false
        sessionStartTime = nil
        context.invalidate()
        SecretVault.shared.lockVault()   // secrets need the user again after the session ends
    }

    // MARK: - Session Management

    private func setupSessionInvalidation() {
        // Only invalidate session when app terminates
        // Don't invalidate on app hide - file pickers and other dialogs hide the app temporarily
        // but we want to maintain the authenticated session for keychain operations
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.invalidateSession()
            }
        }
    }

    // MARK: - Error Mapping

    private func mapLAError(_ error: Error) -> BiometricAuthError {
        guard let laError = error as? LAError else {
            return .unknown(error)
        }

        switch laError.code {
        case .authenticationFailed:
            return .authenticationFailed
        case .userCancel:
            return .userCancelled
        case .systemCancel:
            return .systemCancelled
        case .passcodeNotSet:
            return .passcodeNotSet
        case .biometryNotEnrolled:
            return .biometricNotEnrolled
        default:
            return .unknown(error)
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }
}
