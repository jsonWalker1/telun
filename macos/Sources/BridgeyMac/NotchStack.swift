import AppKit
import SwiftUI

/// PROD-10 (docs: Calls & Messages proposal, part C): the phone's notification shade in the notch
/// overview. Three groups, then "Show All (N)". A click does what a click in Notification Center does:
/// the app's rule in Settings ▸ Notification click actions (user 2026-11-24); the chevron opens a group here (its last five messages and a
/// Reply field when the app offers one). Dismiss also clears it on the phone; there is no global
/// Clear All here.
struct NotchStackSection: View {
    let stack: NotificationStack
    let actions: AppActions

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded: String?
    @State private var showAll = false
    @State private var hovered: String?
    @State private var reply = ""

    private static let collapsedGroups = 3
    private static let messagesPerGroup = 5

    private var groups: [PhoneNotificationGroup] {
        showAll ? stack.groups : Array(stack.groups.prefix(Self.collapsedGroups))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(groups) { group in
                row(group)
                if expanded == group.id { detail(group) }
            }
            if stack.groups.count > Self.collapsedGroups {
                Button(showAll ? "Show Less" : "Show \(stack.groups.count - Self.collapsedGroups) More") { showAll.toggle() }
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
            .help("Dismiss here and on your phone")
            .accessibilityLabel("Dismiss \(newest.title) on Mac and phone")
            .opacity(hovered == group.id || NSWorkspace.shared.isVoiceOverEnabled ? 1 : 0)
        }
        .onHover { hovered = $0 ? group.id : (hovered == group.id ? nil : hovered) }
        .contextMenu {
            if newest.openToken != nil { Button("Open on Phone") { actions.openPhoneNotification(newest) } }
            Button("Dismiss") { dismiss(group) }
        }
        .accessibilityLabel("\(newest.applicationName), \(newest.title), \(group.items.count) \(group.items.count == 1 ? "notification" : "notifications")")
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
            // Oldest of the five at the top, like a conversation.
            ForEach(group.items.prefix(Self.messagesPerGroup).reversed()) { item in
                Text(item.text)
                    .font(.system(size: 12))
                    .foregroundStyle(Ink.ink)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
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
        actions.dismissPhoneNotifications(group.items)
    }
}
