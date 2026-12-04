//
//  SecretRef.swift
//  DevDash
//
//  A pointer to one value in the Credentials vault, by title, optional project and field.
//  Services and scripts store refs, never the secret. The value is read at run time.
//

import Foundation

struct SecretRef: Codable, Hashable {
    var title: String
    var project: String?
    /// A custom field key, or "username" for the credential's username.
    var field: String = "password"

    var label: String { "\(project.map { "\($0) › " } ?? "")\(title) › \(field)" }
}

/// Environment variable name → secret, as stored on a service or script.
typealias SecretEnv = [String: SecretRef]

@MainActor
enum SecretResolver {
    enum Failure: LocalizedError {
        case locked, notFound(SecretRef)
        var errorDescription: String? {
            switch self {
            case .locked: "DevDash is locked. Unlock it to read secrets."
            case .notFound(let ref): "No credential value for \(ref.label)."
            }
        }
    }

    private static var credentials: [Credential] { CredentialsManagerState.shared.manager.credentials }

    /// The value for `ref`. Title and project match case-insensitively. A missing project matches any project
    /// only when exactly one credential has that title.
    static func value(_ ref: SecretRef) throws -> String {
        guard BiometricAuthManager.shared.isAuthenticated else { throw Failure.locked }
        let title = ref.title.trimmingCharacters(in: .whitespaces).lowercased()
        var matches = credentials.filter { $0.title.trimmingCharacters(in: .whitespaces).lowercased() == title }
        if let project = ref.project?.trimmingCharacters(in: .whitespaces).lowercased(), !project.isEmpty {
            let inProject = matches.filter { ($0.project ?? "").lowercased() == project }
            // Moved to another group or the group was renamed: a title that is still unique keeps working.
            if !inProject.isEmpty || matches.count != 1 { matches = inProject }
        }
        guard matches.count == 1, let c = matches.first else { throw Failure.notFound(ref) }
        let field = ref.field.trimmingCharacters(in: .whitespaces).lowercased()
        if field == "username", let u = c.username, !u.isEmpty { return u }
        guard let v = c.fields.first(where: { $0.key.trimmingCharacters(in: .whitespaces).lowercased() == field })?.value,
              !v.isEmpty else { throw Failure.notFound(ref) }
        return v
    }

    /// Resolves every ref. Missing ones are left out and reported in `missing`.
    static func environment(_ env: SecretEnv) -> (values: [String: String], missing: [String]) {
        var values: [String: String] = [:], missing: [String] = []
        for (name, ref) in env {
            if let v = try? value(ref) { values[name] = v } else { missing.append("\(name) (\(ref.label))") }
        }
        return (values, missing.sorted())
    }
}
