//
//  SidebarOrder.swift
//  DevDash
//
//  The user's drag-and-drop order for sidebar lists (module list, and each module's item list).
//  Saved by item id in UserDefaults ("sidebarOrder.<key>"). Each list's order is read once into memory
//  and only rebuilt when the user drags a row.
//

import Foundation
import Combine
import SwiftUI   // Array.move(fromOffsets:toOffset:)

@MainActor
final class SidebarOrder: ObservableObject {
    static let shared = SidebarOrder()

    /// Bumped on each drag, so open lists re-sort. Nothing else publishes.
    @Published private(set) var version = 0

    /// list key → (item id → position). Filled on first use, replaced only by `move`.
    private var cache: [String: [String: Int]] = [:]

    private func storageKey(_ key: String) -> String { "sidebarOrder.\(key)" }

    private func ranks(_ key: String) -> [String: Int] {
        if let cached = cache[key] { return cached }
        let ids = UserDefaults.standard.stringArray(forKey: storageKey(key)) ?? []
        let ranks = Dictionary(ids.enumerated().map { ($1, $0) }) { first, _ in first }
        cache[key] = ranks
        return ranks
    }

    /// Items in the saved order. `group` sorts first (lower first), e.g. pinned services on top.
    /// Items never dragged keep their incoming order, after the ones that were.
    func sorted<Item: Identifiable>(_ items: [Item], key: String, group: ((Item) -> Int)? = nil) -> [Item] {
        let ranks = ranks(key)
        guard !ranks.isEmpty || group != nil else { return items }
        return items.enumerated().sorted { a, b in
            let ga = group?(a.element) ?? 0, gb = group?(b.element) ?? 0
            if ga != gb { return ga < gb }
            let ra = ranks[Self.id(a.element)] ?? Int.max, rb = ranks[Self.id(b.element)] ?? Int.max
            return ra != rb ? ra < rb : a.offset < b.offset
        }.map(\.element)
    }

    /// Saves the new order of `shown` (the list as on screen) after a drag.
    /// Rows hidden by a filter (e.g. a credentials project) keep their place: only the shown rows' slots are rearranged.
    func move<Item: Identifiable>(_ shown: [Item], key: String, from source: IndexSet, to destination: Int) {
        var moved = shown.map(Self.id)
        moved.move(fromOffsets: source, toOffset: destination)
        let shownSet = Set(moved)
        var ids = UserDefaults.standard.stringArray(forKey: storageKey(key)) ?? []
        ids += moved.filter { !ids.contains($0) }
        var next = moved.makeIterator()
        ids = ids.map { shownSet.contains($0) ? next.next()! : $0 }
        UserDefaults.standard.set(ids, forKey: storageKey(key))
        cache[key] = Dictionary(ids.enumerated().map { ($1, $0) }) { first, _ in first }
        version += 1
    }

    private static func id<Item: Identifiable>(_ item: Item) -> String { String(describing: item.id) }
}
