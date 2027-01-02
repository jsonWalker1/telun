import AppKit
import EventKit
import Foundation

// CALENDAR NEXT TO A CALL (PROD-13, user 2026-11-23: the Mac's own Calendar, no Google sign-in).
// Two things, both read on this Mac and never sent anywhere:
// - your next meeting ("In 10 min: Standup"), from your own calendars;
// - whether the person you are about to call is busy, when their calendar is in Calendar (a shared
//   or subscribed calendar named with their e-mail, as Google and Exchange name them). Only busy or
//   free and until when. The title of someone else's meeting only with Labs ▸ "Show event titles from
//   shared calendars" (off), and only when their calendar shares details (free/busy-only reads "Busy").

struct CalendarSpan: Equatable {
    let start: Date
    let end: Date
    let title: String
    let busy: Bool
    let allDay: Bool
}

enum Availability: Equatable {
    /// In a meeting until [until]; [title] is the current meeting's, only when titles are shown.
    case busy(until: Date, title: String? = nil)
    /// Free now; the next meeting starts at [next] (nil: nothing more today).
    case free(next: Date?)
}

enum CalendarMath {
    /// Busy now (merging back-to-back meetings), else free until the next busy span today.
    /// QA D7: an all-day event marked busy (out of office, a trip) is busy all day; a free one is not.
    /// [titles]: the current meeting's title too (Labs), when the calendar gives one.
    static func availability(_ spans: [CalendarSpan], at now: Date, titles: Bool = false, calendar: Calendar = .current) -> Availability {
        let relevant = spans.filter { $0.busy && $0.end > now }.sorted { $0.start < $1.start }
        if let current = relevant.first(where: { $0.start <= now }) {
            var until = current.end
            // Back to back (within 5 min) reads as one meeting.
            for span in relevant where span.start <= until.addingTimeInterval(300) && span.end > until { until = span.end }
            return .busy(until: until, title: titles ? sharedTitle(current.title) : nil)
        }
        // QA D8: tomorrow's midnight, not 24 h (a DST day has 23 or 25).
        let endOfDay = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now.addingTimeInterval(24 * 3600)
        return .free(next: relevant.first { $0.start < endOfDay }?.start)
    }

    /// Your next (or current) meeting within [window], not all-day; free, cancelled and declined
    /// events are not meetings (QA D2).
    static func nextMeeting(_ spans: [CalendarSpan], at now: Date, window: TimeInterval = 12 * 3600) -> CalendarSpan? {
        spans.filter { $0.busy && !$0.allDay && $0.end > now && $0.start < now.addingTimeInterval(window) }
            .min { $0.start < $1.start }
    }

    /// "In 10 min: Standup", "Now: Standup (until 10:30)".
    static func describe(_ meeting: CalendarSpan, at now: Date, calendar: Calendar = .current) -> String {
        let time = clock(meeting.end, now: now, calendar: calendar)
        if meeting.start <= now { return "Now: \(meeting.title) (until \(time))" }
        let minutes = Int(meeting.start.timeIntervalSince(now) / 60)
        let when = minutes < 60 ? "In \(max(1, minutes)) min" : "At \(clock(meeting.start, now: now, calendar: calendar))"
        return "\(when): \(meeting.title)"
    }

    /// QA D8: a time on another day says the day ("Tue 9:00").
    static func clock(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        guard !calendar.isDate(date, inSameDayAs: now) else { return time }
        let day = date.formatted(Date.FormatStyle(calendar: calendar).weekday(.abbreviated))
        return "\(day) \(time)"
    }

    /// The contact card's Calendar section: their busy spans from now to the end of today, all-day
    /// first. A title only with [titles] and when their calendar gives one, else "Busy".
    static func schedule(_ spans: [CalendarSpan], at now: Date, titles: Bool = false, calendar: Calendar = .current) -> [CalendarSpan] {
        let endOfDay = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now.addingTimeInterval(24 * 3600)
        return spans.filter { $0.busy && $0.end > now && $0.start < endOfDay }
            .sorted { ($0.allDay ? 0 : 1, $0.start) < ($1.allDay ? 0 : 1, $1.start) }
            .map { CalendarSpan(start: $0.start, end: $0.end, title: (titles ? sharedTitle($0.title) : nil) ?? "Busy", busy: true, allDay: $0.allDay) }
    }

    /// A free/busy-only calendar gives no title (EventKit reads "Busy" or nothing): then none.
    static func sharedTitle(_ title: String) -> String? {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty || title.lowercased() == "busy" ? nil : title
    }

    /// QA D1/D6: a calendar named with an e-mail that is not its own account's is someone else's
    /// (Google and Exchange name shared calendars so); never "yours", whoever is calling.
    static func isSomeoneElses(title: String, accountTitle: String) -> Bool {
        let title = title.trimmingCharacters(in: .whitespaces).lowercased()
        return title.contains("@") && title != accountTitle.trimmingCharacters(in: .whitespaces).lowercased()
    }

    static func describe(_ availability: Availability, at now: Date = Date(), calendar: Calendar = .current) -> String {
        switch availability {
        case let .busy(until, nil): "In a meeting until \(clock(until, now: now, calendar: calendar))"
        case let .busy(until, title?): "In a meeting until \(clock(until, now: now, calendar: calendar)) · \(title)"
        case let .free(next?): "Free until \(clock(next, now: now, calendar: calendar))"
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
    /// Labs: the title of the meeting the other person is in (when their calendar shares it). Off.
    var showsTheirTitles = false {
        didSet { if showsTheirTitles != oldValue { revision += 1 } }
    }

    private let store = EKEventStore()
    private var observer: NSObjectProtocol?

    private var activeObserver: NSObjectProtocol?

    init() {
        access = Self.currentAccess()
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.revision += 1 }
        }
        // QA D5: granted or revoked in System Settings while Telun runs counts at once.
        activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.recheckAccess() }
        }
    }

    func recheckAccess() {
        let now = Self.currentAccess()
        guard now != access else { return }
        access = now
        store.reset() // a store made before the grant may see no calendars until reset
        revision += 1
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
                if granted { self?.store.reset() }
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
        return store.calendars(for: .event).filter {
            wanted.contains($0.title.lowercased()) && CalendarMath.isSomeoneElses(title: $0.title, accountTitle: $0.source?.title ?? "")
        }
    }

    private func spans(in calendars: [EKCalendar]?, from: Date, to: Date) -> [CalendarSpan] {
        guard access == .granted, calendars?.isEmpty != true else { return [] }
        let predicate = store.predicateForEvents(withStart: from, end: to, calendars: calendars)
        return store.events(matching: predicate).map { event in
            // QA D2: an invitation you (or they, on their calendar) declined is not a meeting.
            let declined = event.attendees?.first(where: \.isCurrentUser)?.participantStatus == .declined
            return CalendarSpan(start: event.startDate, end: event.endDate, title: event.title ?? "Busy",
                                busy: event.availability != .free && event.status != .canceled && !declined, allDay: event.isAllDay)
        }
    }

    /// nil: no calendar of theirs on this Mac (or no access); the UI then says nothing.
    func availability(emails: [String], at now: Date = Date()) -> Availability? {
        _ = revision
        let theirs = calendars(for: emails)
        guard !theirs.isEmpty else { return nil }
        return CalendarMath.availability(spans(in: theirs, from: now.addingTimeInterval(-12 * 3600), to: now.addingTimeInterval(24 * 3600)),
                                         at: now, titles: showsTheirTitles)
    }

    /// The rest of their day for the contact card; nil: no calendar of theirs on this Mac (or no access).
    func schedule(emails: [String], at now: Date = Date()) -> [CalendarSpan]? {
        _ = revision
        let theirs = calendars(for: emails)
        guard !theirs.isEmpty else { return nil }
        return CalendarMath.schedule(spans(in: theirs, from: now.addingTimeInterval(-12 * 3600), to: now.addingTimeInterval(24 * 3600)),
                                     at: now, titles: showsTheirTitles)
    }

    /// Your next meeting from your own calendars: never one named with someone else's e-mail (QA D1),
    /// subscribed or birthdays.
    func nextMeeting(excludingEmails: Set<String> = [], at now: Date = Date()) -> CalendarSpan? {
        _ = revision
        guard access == .granted else { return nil }
        let mine = store.calendars(for: .event).filter {
            !excludingEmails.contains($0.title.lowercased()) && $0.type != .birthday && $0.type != .subscription &&
                !CalendarMath.isSomeoneElses(title: $0.title, accountTitle: $0.source?.title ?? "")
        }
        return CalendarMath.nextMeeting(spans(in: mine, from: now.addingTimeInterval(-6 * 3600), to: now.addingTimeInterval(12 * 3600)), at: now)
    }

    /// The notch call card: the caller's availability (when their calendar is here), then your next
    /// meeting. Empty without access; never asks for it (the Phone window does).
    func callNotes(contactEmails: [String], at now: Date = Date()) -> (theirs: String?, mine: String?) {
        guard access == .granted else { return (nil, nil) }
        let theirs = availability(emails: contactEmails, at: now).map { CalendarMath.describe($0, at: now) }
        let mine = nextMeeting(excludingEmails: Set(contactEmails.map { $0.lowercased() }), at: now)
            .map { CalendarMath.describe($0, at: now) }
        return (theirs, mine)
    }
}
