import EventKit
import Foundation

// CALENDAR NEXT TO A CALL (PROD-13, user 2026-11-23: the Mac's own Calendar, no Google sign-in).
// Two things, both read on this Mac and never sent anywhere:
// - your next meeting ("In 10 min: Standup"), from your own calendars;
// - whether the person you are about to call is busy, when their calendar is in Calendar (a shared
//   or subscribed calendar named with their e-mail, as Google and Exchange name them). Only busy or
//   free and until when: never the title of someone else's meeting.

struct CalendarSpan: Equatable {
    let start: Date
    let end: Date
    let title: String
    let busy: Bool
    let allDay: Bool
}

enum Availability: Equatable {
    /// In a meeting until [until].
    case busy(until: Date)
    /// Free now; the next meeting starts at [next] (nil: nothing more today).
    case free(next: Date?)
}

enum CalendarMath {
    /// Busy now (merging back-to-back meetings), else free until the next busy span today.
    static func availability(_ spans: [CalendarSpan], at now: Date, calendar: Calendar = .current) -> Availability {
        let relevant = spans.filter { $0.busy && !$0.allDay && $0.end > now }.sorted { $0.start < $1.start }
        if var until = relevant.first(where: { $0.start <= now })?.end {
            // Back to back (within 5 min) reads as one meeting.
            for span in relevant where span.start <= until.addingTimeInterval(300) && span.end > until { until = span.end }
            return .busy(until: until)
        }
        let endOfDay = calendar.startOfDay(for: now).addingTimeInterval(24 * 3600)
        return .free(next: relevant.first { $0.start < endOfDay }?.start)
    }

    /// Your next (or current) meeting within [window], not all-day.
    static func nextMeeting(_ spans: [CalendarSpan], at now: Date, window: TimeInterval = 12 * 3600) -> CalendarSpan? {
        spans.filter { !$0.allDay && $0.end > now && $0.start < now.addingTimeInterval(window) }
            .min { $0.start < $1.start }
    }

    /// "In 10 min: Standup", "Now: Standup (until 10:30)".
    static func describe(_ meeting: CalendarSpan, at now: Date) -> String {
        let time = meeting.end.formatted(date: .omitted, time: .shortened)
        if meeting.start <= now { return "Now: \(meeting.title) (until \(time))" }
        let minutes = Int(meeting.start.timeIntervalSince(now) / 60)
        let when = minutes < 60 ? "In \(max(1, minutes)) min" : "At \(meeting.start.formatted(date: .omitted, time: .shortened))"
        return "\(when): \(meeting.title)"
    }

    static func describe(_ availability: Availability) -> String {
        switch availability {
        case let .busy(until): "In a meeting until \(until.formatted(date: .omitted, time: .shortened))"
        case let .free(next?): "Free until \(next.formatted(date: .omitted, time: .shortened))"
        case .free(nil): "Free for the rest of the day"
        }
    }
}

@MainActor
final class CalendarAvailability: ObservableObject {
    enum Access { case unknown, granted, denied }

    @Published private(set) var access: Access = .unknown
    /// Bumped when Calendar changes, so views re-read.
    @Published private(set) var revision = 0

    private let store = EKEventStore()
    private var observer: NSObjectProtocol?

    init() {
        access = Self.currentAccess()
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.revision += 1 }
        }
    }

    private static func currentAccess() -> Access {
        let status = EKEventStore.authorizationStatus(for: .event)
        // 3 is full access (macOS 14) and "authorized" (macOS 13) alike; write-only (4) cannot read.
        if status == .notDetermined { return .unknown }
        return status.rawValue == 3 ? .granted : .denied
    }

    func requestAccess() {
        guard access == .unknown else { return }
        let done: (Bool) -> Void = { [weak self] granted in
            Task { @MainActor in
                self?.access = granted ? .granted : .denied
                self?.revision += 1
            }
        }
        if #available(macOS 14, *) {
            store.requestFullAccessToEvents { granted, _ in done(granted) }
        } else {
            store.requestAccess(to: .event) { granted, _ in done(granted) }
        }
    }

    /// Calendars that belong to a contact: named with one of their e-mails.
    private func calendars(for emails: [String]) -> [EKCalendar] {
        let wanted = Set(emails.map { $0.lowercased() })
        guard !wanted.isEmpty else { return [] }
        return store.calendars(for: .event).filter { wanted.contains($0.title.lowercased()) }
    }

    private func spans(in calendars: [EKCalendar]?, from: Date, to: Date) -> [CalendarSpan] {
        guard access == .granted, calendars?.isEmpty != true else { return [] }
        let predicate = store.predicateForEvents(withStart: from, end: to, calendars: calendars)
        return store.events(matching: predicate).map { event in
            CalendarSpan(start: event.startDate, end: event.endDate, title: event.title ?? "Busy",
                         busy: event.availability != .free && event.status != .canceled, allDay: event.isAllDay)
        }
    }

    /// nil: no calendar of theirs on this Mac (or no access); the UI then says nothing.
    func availability(emails: [String], at now: Date = Date()) -> Availability? {
        _ = revision
        let theirs = calendars(for: emails)
        guard !theirs.isEmpty else { return nil }
        return CalendarMath.availability(spans(in: theirs, from: now.addingTimeInterval(-12 * 3600), to: now.addingTimeInterval(24 * 3600)), at: now)
    }

    /// Your next meeting from your own calendars (not ones named after someone else's e-mail).
    func nextMeeting(excludingEmails: Set<String>, at now: Date = Date()) -> CalendarSpan? {
        _ = revision
        guard access == .granted else { return nil }
        let mine = store.calendars(for: .event).filter { !excludingEmails.contains($0.title.lowercased()) && $0.type != .birthday }
        return CalendarMath.nextMeeting(spans(in: mine, from: now.addingTimeInterval(-6 * 3600), to: now.addingTimeInterval(12 * 3600)), at: now)
    }
}
