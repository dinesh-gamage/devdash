//
//  StackModels.swift
//  DevDash
//
//  A stack is an ordered group of services (and container engines) started and stopped together,
//  e.g. "iviva" = SQL, Mongo, Redis, RabbitMQ, nginx, then the iviva services. Replaces the `dev` CLI.
//

import Foundation

enum StackMember: Codable, Hashable {
    case service(UUID)
    /// A container engine (ContainerEngine raw value), e.g. Colima. Started first when listed first.
    case engine(String)
}

struct Stack: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    /// Start order. Stop runs in reverse.
    var members: [StackMember] = []
    /// Stop the stack after this many idle minutes. nil = never.
    var idleMinutes: Int?
    /// Library script that exits 0 while the stack is in use. Gets $DEVDASH_IDLE_MIN.
    var activityScript: String?
    /// Shown in the menu bar panel's Controls tab.
    var pinned: Bool?
    /// Stop an engine member after the stack stops, when no container is left running on it.
    var stopEngineWhenEmpty: Bool = true
}

enum StackStatus: Equatable {
    case up, partial, down
    case working(String)

    var label: String {
        switch self {
        case .up: "Running"
        case .partial: "Partly running"
        case .down: "Stopped"
        case .working(let s): s
        }
    }
}

/// Lightweight view of a stack for lists and the Controls tab.
struct StackInfo: Identifiable, Equatable {
    let id: UUID
    let name: String
    let status: StackStatus
    let running: Int
    let total: Int
    let isPinned: Bool
    let idleMinutes: Int?
    /// When the stack counts as idle and will stop, if auto-stop is on and it is up.
    let stopsAt: Date?
}
