import AppKit
import SwiftUI

/// Phone & Messages look like Mac apps (ux 2026-11-23: the Mac Messages layout and a compact Phone
/// window); only the phone's words and its coloured initials come from the phone. System colours
/// wherever one exists; the rest are named colours with dark and Increased Contrast variants
/// (contrast measured against the window background, AA).
enum PhoneAppsStyle {
    private static func rgb(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    private static func color(_ light: UInt32, _ dark: UInt32, contrastLight: UInt32? = nil, contrastDark: UInt32? = nil) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            switch appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]) {
            case .accessibilityHighContrastDarkAqua?: rgb(contrastDark ?? dark)
            case .accessibilityHighContrastAqua?: rgb(contrastLight ?? light)
            case .darkAqua?: rgb(dark)
            default: rgb(light)
            }
        })
    }

    static let secondary = color(0x6B6B6B, 0xA1A1A6, contrastLight: 0x4A4A4A, contrastDark: 0xC7C7CC)
    static let missed = color(0xD70015, 0xFF6961)
    static let sentBubble = color(0x0B63CE, 0x1F6FD6)
    static let receivedBubble = color(0xE9E9EB, 0x3A3A3C)
    static let call = color(0x248A3D, 0x248A3D)
    static let key = color(0xE5E5EA, 0x3A3A3C)

    static var increasedContrast: Bool { NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast }

    private static let avatarColors: [UInt32] = [0x8FB5FF, 0xFFB38A, 0x8ED5A9, 0xE2A1F0, 0xF7C873, 0x7FD1DB, 0xF29BA4]

    static func avatarColor(for name: String) -> Color {
        let index = abs(name.unicodeScalars.reduce(0) { $0 &* 31 &+ Int($1.value) }) % avatarColors.count
        return Color(nsColor: rgb(avatarColors[index]))
    }
}

/// The phone's pastel initial: decorative, so hidden from VoiceOver.
struct PhoneAvatar: View {
    let name: String
    var size: CGFloat = 32

    var body: some View {
        let initial = name.first(where: { $0.isLetter }).map { String($0).uppercased() }
        ZStack {
            Circle().fill(PhoneAppsStyle.avatarColor(for: name))
            if let initial {
                Text(initial).font(.system(size: size * 0.44, weight: .semibold)).foregroundStyle(.white)
            } else {
                Image(systemName: "person.fill").font(.system(size: size * 0.42)).foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// A search field as the Mac draws one (rounded, magnifying glass), for list columns.
struct PhoneSearchField: View {
    let prompt: String
    @Binding var text: String
    var focus: FocusState<Bool>.Binding

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(prompt, text: $text).textFieldStyle(.plain).focused(focus)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.borderless).accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: .quaternaryLabelColor).opacity(0.5)))
    }
}

/// What a list shows while there is nothing to show: why, and what to do.
struct PhoneAppsStatusView: View {
    var phone = "Your phone"
    let status: PhoneAppsStore.Status
    let empty: String
    var retry: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            switch status {
            case .loading, .idle:
                ProgressView().controlSize(.small)
            default:
                Text(message).font(.subheadline).foregroundStyle(PhoneAppsStyle.secondary).multilineTextAlignment(.center)
                if status != .ready {
                    Button(status == .off || status == .permission || status == .wifiOnly || status == .notAllowed ? "Check Again" : "Try Again", action: retry).buttonStyle(.link)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    private var message: String {
        switch status {
        case .off: "Turn on Phone & Messages on \(phone): Telun ▸ Settings ▸ Labs."
        case .notAllowed: "This Mac isn't allowed on \(phone). To see contacts, calls and texts here, turn on this Mac on your phone: Telun ▸ Settings ▸ Labs ▸ Phone & Messages."
        case .permission: "Telun on \(phone) can't read contacts, call log or SMS. On your phone, open Settings ▸ Apps ▸ Telun ▸ Permissions."
        case .unavailable: "Connect \(phone) to see this."
        case .failed: "\(phone) could not read this."
        case .noAnswer: "\(phone) didn't answer. Try again in a moment."
        case .linkNoAnswer: "\(phone) is connected over Bluetooth only and didn't answer. Try again in a moment, or connect both to the same Wi‑Fi network."
        case .wifiOnly: "\(phone) is connected over Bluetooth only. Contacts and Recents need Wi‑Fi: connect it and this Mac to the same network."
        default: empty
        }
    }
}

/// The calendar line, always secondary with the calendar symbol (never red: red means a missed call).
struct AvailabilityLabel: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "calendar").font(.subheadline).foregroundStyle(PhoneAppsStyle.secondary).lineLimit(1)
    }
}

enum PhoneAppsFormat {
    static func time(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        if let days = calendar.dateComponents([.day], from: date, to: now).day, days < 7 {
            return date.formatted(.dateTime.weekday(.wide))
        }
        return date.formatted(.dateTime.day().month(.abbreviated))
    }

    static func dayHeader(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(.dateTime.weekday(.wide).day().month(.wide))
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let s = Int(seconds)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }

    /// "Galaxy S23 · Standup in 10 min" / "Galaxy S23 · In Standup until 10:30" / "Galaxy S23".
    /// A contact's date as the phone stores it ("1990-05-17", or "--05-17" without a year).
    static func contactDate(_ value: String) -> String {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.dateFormat = value.hasPrefix("--") ? "--MM-dd" : "yyyy-MM-dd"
        guard let date = parser.date(from: value) else { return value }
        let out = DateFormatter()
        out.setLocalizedDateFormatFromTemplate(value.hasPrefix("--") ? "MMMMd" : "yMMMMd")
        return out.string(from: date)
    }

    /// A website as typed on the phone ("example.com"): opened as https when it has no scheme.
    static func webURL(_ site: String) -> String {
        site.lowercased().hasPrefix("http://") || site.lowercased().hasPrefix("https://") ? site : "https://\(site)"
    }

    static func windowSubtitle(phone: String, meeting: CalendarSpan?, now: Date = Date()) -> String {
        guard let meeting else { return phone }
        if meeting.start <= now {
            return "\(phone) · In \(meeting.title) until \(meeting.end.formatted(date: .omitted, time: .shortened))"
        }
        let minutes = Int(meeting.start.timeIntervalSince(now) / 60)
        let when = minutes < 60 ? "in \(max(1, minutes)) min" : "at \(meeting.start.formatted(date: .omitted, time: .shortened))"
        return "\(phone) · \(meeting.title) \(when)"
    }
}
