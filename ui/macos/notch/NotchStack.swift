import AppKit
import SwiftUI

/// PROD-10 (docs: Calls & Messages proposal, part C): the phone's notification shade in the notch
/// overview. Three groups, then "Show All (N)". A click does what a click in Notification Center does:
/// the app's rule in Settings ▸ Notification click actions (user 2026-11-24); the chevron opens a group here (its last five messages and a
/// Reply field when the app offers one). Dismiss also clears it on the phone; there is no global
/// Clear All here. TLN-0017 (ux 2026-11-29): with two or more phones, one section per phone under
/// its name, the notch's selected phone first; a phone that is not connected stays, folded.
struct NotchStackSection: View {
    let stack: NotificationStack
    /// The phone the notch has selected: its section comes first (nothing is hidden).
    let selectedDeviceID: String?
    let deviceName: (String) -> String
    /// Connected over Wi-Fi or Bluetooth: a dismiss reaches it now.
    let isConnected: (String) -> Bool
    let actions: AppActions

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded: String?
    @State private var showAll = false
    @State private var hovered: String?
    @State private var reply = ""
    /// Sections of phones that are not connected, opened by the user (folded otherwise).
    @State private var openedDevices: Set<String> = []

    private static let collapsedGroups = 3
    private static let messagesPerGroup = 5

    private var sections: [PhoneNotificationSection] { stack.sections(selected: selectedDeviceID) }

    private func visible(_ groups: [PhoneNotificationGroup]) -> [PhoneNotificationGroup] {
        showAll ? groups : Array(groups.prefix(Self.collapsedGroups))
    }

    /// Groups past the first three of each shown section ("Show N More").
    private var hiddenCount: Int {
        sections.filter(shown).reduce(0) { $0 + max(0, $1.groups.count - Self.collapsedGroups) }
    }

    private func shown(_ section: PhoneNotificationSection) -> Bool {
        sections.count == 1 || isConnected(section.deviceID) || openedDevices.contains(section.deviceID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            // One phone: exactly as before, no header.
            ForEach(sections) { section in
                VStack(alignment: .leading, spacing: 2) {
                    if sections.count > 1 { header(section) }
                    if shown(section) {
                        ForEach(visible(section.groups)) { group in
                            row(group)
                            if expanded == group.id { detail(group) }
                        }
                    }
                }
                .padding(.bottom, sections.count > 1 ? 6 : 0)
                .accessibilityElement(children: .contain)
                .accessibilityLabel(deviceName(section.deviceID))
            }
            if hiddenCount > 0 || showAll {
                Button(showAll ? "Show Less" : "Show \(hiddenCount) More") { showAll.toggle() }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(Ink.muted)
                    .padding(.top, 4)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: expanded)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Phone notifications")
    }

    private func row(_ group: PhoneNotificationGroup) -> some View {
        let newest = group.newest
        return Button {
            actions.clickPhoneNotification(newest)
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(newest.title.isEmpty ? newest.applicationName : newest.title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Ink.ink)
                        .lineLimit(1)
                    if group.items.count > 1 {
                        Text("\(group.items.count)")
                            .font(.caption2.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(Ink.muted)
                            .padding(.horizontal, 5)
                            .background(Capsule().fill(Ink.chip))
                    }
                    Button { toggle(group) } label: {
                        Image(systemName: expanded == group.id ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9, weight: .semibold)).foregroundStyle(Ink.muted)
                            .frame(width: 20, height: 20).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(expanded == group.id ? "Collapse" : "Show messages and reply")
                    .accessibilityLabel(expanded == group.id ? "Collapse" : "Show messages")
                    Spacer(minLength: 8)
                    Text("\(newest.applicationName) · \(NotchTime.short(newest.postedAt))")
                        .font(.caption)
                        .foregroundStyle(Ink.muted)
                        .lineLimit(1)
                        .fixedSize()
                        .opacity(hovered == group.id ? 0 : 1)
                }
                if expanded != group.id, !newest.text.isEmpty {
                    Text(newest.text)
                        .font(.system(size: 11))
                        .foregroundStyle(Ink.muted)
                        .lineLimit(1)
                }
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topTrailing) {
            Button { dismiss(group) } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Ink.muted)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isConnected(newest.deviceID) ? "Dismiss here and on \(deviceName(newest.deviceID))"
                                                : "Dismiss here; clears on \(deviceName(newest.deviceID)) when it reconnects")
            .accessibilityLabel("Dismiss \(newest.title) on Mac and \(deviceName(newest.deviceID))")
            .opacity(hovered == group.id || NSWorkspace.shared.isVoiceOverEnabled ? 1 : 0)
        }
        .onHover { hovered = $0 ? group.id : (hovered == group.id ? nil : hovered) }
        .contextMenu {
            if newest.openToken != nil { Button("Open on Phone") { actions.openPhoneNotification(newest) } }
            Button("Dismiss") { dismiss(group) }
        }
        .accessibilityLabel(rowLabel(group))
        .accessibilityAction(named: "Dismiss") { dismiss(group) }
        .accessibilityAction(named: "Show Messages") { toggle(group) }
        .help("Open")
    }

    private func toggle(_ group: PhoneNotificationGroup) {
        reply = ""
        expanded = expanded == group.id ? nil : group.id
    }

    private func detail(_ group: PhoneNotificationGroup) -> some View {
        let newest = group.newest
        return VStack(alignment: .leading, spacing: 4) {
            // Oldest of the five at the top, like a conversation. A click opens that message, like the row does.
            ForEach(group.items.prefix(Self.messagesPerGroup).reversed()) { item in
                Button { actions.clickPhoneNotification(item) } label: {
                    Text(item.text)
                        .font(.system(size: 12))
                        .foregroundStyle(Ink.ink)
                        .lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Open")
            }
            HStack(spacing: 6) {
                if newest.replyToken != nil {
                    TextField("Reply…", text: $reply)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12))
                        .onSubmit { send(to: newest) }
                    Button("Send") { send(to: newest) }
                        .buttonStyle(InkChipButtonStyle())
                        .font(.caption)
                        .disabled(reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if newest.openToken != nil {
                    Button("Open on Phone") { actions.openPhoneNotification(newest) }
                        .buttonStyle(InkChipButtonStyle())
                        .font(.caption)
                }
            }
        }
        .padding(.leading, 8)
        .padding(.bottom, 6)
    }

    private func send(to item: PhoneNotification) {
        actions.replyToPhoneNotification(item, text: reply)
        reply = ""
    }

    private func dismiss(_ group: PhoneNotificationGroup) {
        if expanded == group.id { expanded = nil }
        announceQueued(group.newest.deviceID)
        actions.dismissPhoneNotifications(group.items)
    }

    private func dismissAll(_ section: PhoneNotificationSection) {
        if section.groups.contains(where: { $0.id == expanded }) { expanded = nil }
        announceQueued(section.deviceID)
        actions.dismissPhoneNotifications(section.groups.flatMap(\.items))
    }

    /// A phone that is not connected clears them when it reconnects: said, never silent.
    private func announceQueued(_ deviceID: String) {
        guard !isConnected(deviceID) else { return }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: "Will clear on \(deviceName(deviceID)) when it reconnects",
                                        .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    private func rowLabel(_ group: PhoneNotificationGroup) -> String {
        let newest = group.newest
        let count = "\(group.items.count) \(group.items.count == 1 ? "notification" : "notifications")"
        let base = "\(newest.applicationName), \(newest.title), \(count)"
        guard sections.count > 1 else { return base }
        return "\(deviceName(newest.deviceID)), \(base)" + (isConnected(newest.deviceID) ? "" : ", not connected")
    }

    /// The phone's name; a phone that is not connected says so, and its count while folded.
    private func header(_ section: PhoneNotificationSection) -> some View {
        let name = deviceName(section.deviceID)
        let connected = isConnected(section.deviceID)
        let open = shown(section)
        let title = connected ? name : open ? "\(name) · Not connected" : "\(name) · Not connected · \(section.count)"
        return Button {
            guard !connected else { return }
            if openedDevices.contains(section.deviceID) { openedDevices.remove(section.deviceID) } else { openedDevices.insert(section.deviceID) }
        } label: {
            HStack(spacing: 4) {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Ink.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !connected {
                    Image(systemName: open ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8, weight: .semibold)).foregroundStyle(Ink.muted)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(connected ? name : open ? "Hide" : "Show notifications from \(name)")
        .contextMenu { Button("Dismiss All from \(name)") { dismissAll(section) } }
        .accessibilityAddTraits(.isHeader)
        .accessibilityAction(named: "Dismiss All") { dismissAll(section) }
    }
}
