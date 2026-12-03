//
//  SecretConsent.swift
//  DevDash
//
//  Secrets leave DevDash through the CLI only after Touch ID (or the Mac password) for that caller.
//  An approval covers one caller (e.g. this `claude` process) and one secret for 1 hour.
//  Always a fresh LAContext: the shared login context would approve without asking.
//  Locking DevDash clears every approval. Settings › Command Line lists them and the activity log.
//

import Foundation
import Combine
import LocalAuthentication

@MainActor
final class SecretConsent: ObservableObject {
    static let shared = SecretConsent()
    static let approvalTime: TimeInterval = 3600

    struct Approval: Identifiable, Equatable {
        var id: String { callerKey + "|" + secret }
        let callerKey: String
        let caller: String
        let chain: String
        let secret: String
        let until: Date
    }

    struct Entry: Identifiable {
        let id = UUID()
        let date: Date
        let caller: String
        let command: String
        let result: String
    }

    @Published private(set) var approvals: [Approval] = []
    @Published private(set) var log: [Entry] = []
    private var cancellable: AnyCancellable?

    private init() {
        cancellable = BiometricAuthManager.shared.$isAuthenticated.sink { [weak self] unlocked in
            if !unlocked { self?.approvals.removeAll() }
        }
    }

    enum Outcome { case allowed, denied, locked }

    /// Asks once for all `refs` not yet approved for this caller.
    func request(_ refs: [SecretRef], caller: CallerInfo, purpose: String) async -> Outcome {
        guard BiometricAuthManager.shared.isAuthenticated else { return .locked }
        let now = Date()
        approvals.removeAll { $0.until < now }
        // Scripts and services DevDash started itself run as the app.
        if caller.isDevDash { return .allowed }
        let needed = refs.filter { ref in !approvals.contains { $0.callerKey == caller.key && $0.secret == ref.label } }
        if needed.isEmpty { return .allowed }

        let ctx = LAContext()
        let what = needed.map(\.label).joined(separator: ", ")
        let reason = "let \(caller.name) (pid \(caller.pid)) read \(what) for \(purpose). Allowed for 1 hour"
        do {
            guard try await ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) else { return .denied }
        } catch {
            return .denied
        }
        let until = Date().addingTimeInterval(Self.approvalTime)
        for ref in needed {
            approvals.append(Approval(callerKey: caller.key, caller: caller.name, chain: caller.chain, secret: ref.label, until: until))
        }
        return .allowed
    }

    func revoke(_ a: Approval) { approvals.removeAll { $0.id == a.id } }
    func revokeAll() { approvals.removeAll() }

    func record(caller: CallerInfo, args: [String], result: String) {
        log.insert(Entry(date: Date(), caller: "\(caller.name) (\(caller.pid))", command: args.joined(separator: " "), result: result), at: 0)
        if log.count > 300 { log.removeLast(log.count - 300) }
    }
}
