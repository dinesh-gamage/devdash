//
//  JarvisCalendar.swift
//  DevDash
//
//  The Mac's Calendar (every account added in macOS Calendar: Google, iCloud, Exchange…) through EventKit.
//  Reads events for a day or a range; adds an event only after the user says yes. Asks macOS for Calendar access once.
//

import EventKit
import AppKit

@MainActor
enum JarvisCalendar {
    static let store = EKEventStore()

    static func access() async -> Bool {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: return true
        case .notDetermined: return (try? await store.requestFullAccessToEvents()) ?? false
        default: return false
        }
    }

    static let noAccess = "No access to Calendar. Allow DevDash in System Settings, Privacy and Security, Calendars."

    /// Events from the start of `day` for `days` days, all calendars, sorted.
    static func events(day: Date, days: Int) async -> Result<[EKEvent], JarvisError> {
        guard await access() else { return .failure(JarvisError(noAccess)) }
        let start = Calendar.current.startOfDay(for: day)
        let end = Calendar.current.date(byAdding: .day, value: max(1, min(31, days)), to: start)!
        let pred = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        return .success(store.events(matching: pred).sorted { $0.startDate < $1.startDate })
    }

    static func line(_ e: EKEvent, showDay: Bool) -> String {
        let f = DateFormatter()
        f.dateFormat = showDay ? "EEE d MMM HH:mm" : "HH:mm"
        let time = e.isAllDay ? (showDay ? Self.dayName(e.startDate) + " all day" : "all day")
                              : "\(f.string(from: e.startDate))–\(DateFormatter.localizedString(from: e.endDate, dateStyle: .none, timeStyle: .short))"
        var s = "\(time)  \(e.title ?? "Untitled")"
        if let loc = e.location, !loc.isEmpty { s += " · \(loc)" }
        return s
    }

    static func dayName(_ d: Date) -> String { let f = DateFormatter(); f.dateFormat = "EEE d MMM"; return f.string(from: d) }

    /// For Jarvis: the events as short lines, and a window beside the HUD.
    static func show(day: Date, days: Int) async -> [String: Any] {
        switch await events(day: day, days: days) {
        case .failure(let e): return ["error": e.text]
        case .success(let list):
            let multi = days > 1
            let lines = list.map { line($0, showDay: multi) }
            let title = multi ? "\(dayName(day)) +\(days - 1) days" : (Calendar.current.isDateInToday(day) ? "Today" :
                         Calendar.current.isDateInTomorrow(day) ? "Tomorrow" : dayName(day))
            JarvisStage.shared.open("Calendar · \(title)", .list(lines.isEmpty ? ["Nothing scheduled."] : lines), group: "calendar")
            return ["events": lines, "count": lines.count, "note": "The list is on screen. Summarise briefly: count, first and anything notable."]
        }
    }

    static func next() async -> [String: Any] {
        switch await events(day: Date(), days: 7) {
        case .failure(let e): return ["error": e.text]
        case .success(let list):
            guard let e = list.first(where: { !$0.isAllDay && $0.endDate > Date() }) else { return ["next": "Nothing in the next 7 days."] }
            let mins = Int(e.startDate.timeIntervalSinceNow / 60)
            return ["next": line(e, showDay: !Calendar.current.isDateInToday(e.startDate)),
                    "starts_in_minutes": max(0, mins), "calendar": e.calendar.title]
        }
    }

    static func calendars() -> [EKCalendar] { store.calendars(for: .event).filter(\.allowsContentModifications) }

    /// The event to add, as a question for the yes/no window.
    static func planAdd(title: String, start: Date, minutes: Int, allDay: Bool, calendar: String, location: String,
                        notes: String) async -> Result<JarvisPlan, JarvisError> {
        guard await access() else { return .failure(JarvisError(noAccess)) }
        var cal = store.defaultCalendarForNewEvents
        if !calendar.isEmpty {
            let list = calendars()
            let hits = JarvisDevDash.match(calendar, in: list.map(\.title))
            guard hits.count == 1 else {
                return .failure(JarvisError(hits.isEmpty ? "No calendar called \(calendar). Calendars: \(list.map(\.title).joined(separator: ", "))."
                                                         : "Several calendars match \(calendar). Which one?"))
            }
            cal = list[hits[0]]
        }
        guard let cal else { return .failure(JarvisError("No calendar to add to.")) }
        let when = allDay ? "\(dayName(start)), all day" : start.formatted(date: .abbreviated, time: .shortened) + " for \(minutes) min"
        return .success(JarvisPlan(question: "Add \"\(title)\" on \(when) to \(cal.title)?") {
            let e = EKEvent(eventStore: store)
            e.title = title
            e.startDate = start
            e.endDate = allDay ? start : start.addingTimeInterval(Double(max(5, minutes)) * 60)
            e.isAllDay = allDay
            e.calendar = cal
            if !location.isEmpty { e.location = location }
            if !notes.isEmpty { e.notes = notes }
            do {
                try store.save(e, span: .thisEvent)
                JarvisLog.write("calendar", "added \(title) at \(start) to \(cal.title)")
                return ["ok": true, "done": "added \(title)"]
            } catch {
                return ["error": "Calendar did not save it: \(error.localizedDescription)"]
            }
        })
    }
}
