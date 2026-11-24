import AppKit
import SwiftUI

/// Notch island N3 (docs/reskin.md §4.1): calls. Ringing shows Decline on the outer edge of the left
/// wing and Accept on the outer edge of the right one (the camera between them); an active call is
/// compact (time), a click expands it with the call's own actions.
enum NotchCall {
    static func phase(_ call: RemoteCallStatus?) -> NotchInputs.Call {
        switch call?.type {
        case "incoming": .ringing
        case "ongoing": .active
        default: .none
        }
    }

    /// The phone's actions sorted into the two ringing buttons and the rest (titles come from the
    /// phone, so they are matched by meaning, not by position).
    /// Titles the phone sends in its own language ("Odmítnout", "Přijmout") match nothing: then
    /// the order decides, as in Android's call style (decline first, answer last).
    static func split(_ actions: [RemoteCallAction]) -> (decline: RemoteCallAction?, answer: RemoteCallAction?, others: [RemoteCallAction]) {
        var decline = actions.first { isDecline($0.title) }
        var answer = actions.first { isAnswer($0.title) }
        if decline == nil, answer == nil, actions.count >= 2 {
            decline = actions.first
            answer = actions.last
        }
        let others = orderedCallActions(actions).filter { $0 != decline && $0 != answer }
        return (decline, answer, others)
    }

    static func isAnswer(_ title: String) -> Bool {
        ["answer", "accept"].contains { title.localizedCaseInsensitiveContains($0) }
    }

    static func isDecline(_ title: String) -> Bool {
        ["decline", "reject"].contains { title.localizedCaseInsensitiveContains($0) }
    }

    /// Ends a call: shown in system red (decision 11).
    static func isEnd(_ title: String) -> Bool {
        isDecline(title) || ["hang up", "end"].contains { title.localizedCaseInsensitiveContains($0) }
    }

    /// Clicks in the first 300 ms of ringing are ignored (a click already in progress lands on Accept).
    static let ringingClickDelay: TimeInterval = 0.3

    static func acceptsClick(ringingSince: Date?, now: Date) -> Bool {
        guard let ringingSince else { return true }
        return now.timeIntervalSince(ringingSince) >= ringingClickDelay
    }

    static func elapsed(since start: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(start)))
        return seconds >= 3600
            ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
            : String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

/// When the current call started ringing and became active, kept per call identity in the
/// controller (so a rebuilt panel keeps the timer, and a new ringing call gets its own 300 ms guard).
struct NotchCallTiming: Equatable {
    var identity: String?
    var ringingSince: Date?
    var activeSince: Date?

    /// Returns true when a ringing call starts (it is announced to VoiceOver).
    mutating func observe(_ call: RemoteCallStatus?, now: Date) -> Bool {
        guard let call else {
            self = NotchCallTiming()
            return false
        }
        let id = "\(call.deviceID)/\(call.notificationID)"
        if id != identity { self = NotchCallTiming(identity: id) }
        switch NotchCall.phase(call) {
        case .ringing:
            if ringingSince == nil {
                ringingSince = now
                return true
            }
        case .active:
            ringingSince = nil
            if activeSince == nil { activeSince = now }
        case .none:
            ringingSince = nil
        }
        return false
    }
}

@MainActor
final class NotchCallModel: ObservableObject {
    @Published var call: RemoteCallStatus?
    @Published var deviceName = ""
    /// PROD-13: the Mac's Calendar next to the call (the caller's availability, your next meeting).
    @Published var calendarTheirs: String?
    @Published var calendarMine: String?
    @Published var state: NotchState = .idle
    /// When the call became active here (the timer starts at 0:00 like the study's).
    @Published var activeSince: Date?
    /// When ringing started here (clicks in its first 300 ms are ignored).
    var ringingSince: Date?
    /// DEBUG demo: the buttons do nothing (a real call's actions must never be touched).
    var demo = false
}

struct NotchCallView: View {
    @ObservedObject var model: NotchCallModel
    let notch: NotchGeometry
    let size: CGSize
    let actions: AppActions
    let onExpand: () -> Void
    /// The expanded call's content height, so the shape fits it.
    let onExpandedHeight: (CGFloat) -> Void

    private var call: RemoteCallStatus? { model.call }
    private var who: String { call.map { $0.caller.isEmpty ? $0.applicationName : $0.caller } ?? "" }

    var body: some View {
        Group {
            switch model.state {
            case .ringing: ringing
            case .call: compact
            case .callExpanded: expanded
            default: EmptyView()
            }
        }
        .frame(width: size.width, height: size.height, alignment: .top)
        .foregroundStyle(Ink.ink)
        .environment(\.colorScheme, .dark)
        .animation(.easeInOut(duration: 0.15), value: model.state)
    }

    private func wing(_ state: NotchState) -> CGFloat {
        max(0, (state.spec.width * notch.width - notch.width) / 2 - 14)
    }

    // MARK: Ringing: Decline … camera … Accept (ux-designer variant A)

    /// Each button: a 28 pt circle 8 pt from the outer edge, inside a 52 pt wide hit strip that runs
    /// from the screen's top edge to the shape's bottom (the pointer stops at the top edge).
    static let hitWidth: CGFloat = 52
    static let circle: CGFloat = 28

    private var ringing: some View {
        let parts = NotchCall.split(call?.actions ?? [])
        let locked = call?.actionSent == true
        let width = NotchState.ringing.spec.width * notch.width
        let text = max(0, (width - notch.width - 28) / 2 - Self.hitWidth - 6)
        return HStack(spacing: 0) {
            if let decline = parts.decline {
                callButton(decline, symbol: "phone.down.fill", color: Color(nsColor: .systemRed), locked: locked,
                           label: "Decline call from \(who)", edge: .leading)
            } else {
                Color.clear.frame(width: Self.hitWidth)
            }
            Text(who).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                .frame(width: text, alignment: .leading)
                .padding(.leading, 6)
            Color.clear.frame(width: notch.width + 28)
            Text(model.deviceName).font(.system(size: 12)).foregroundStyle(Ink.muted).lineLimit(1)
                .frame(width: text, alignment: .trailing)
                .padding(.trailing, 6)
            if let answer = parts.answer {
                callButton(answer, symbol: "phone.fill", color: Color(nsColor: .systemGreen), locked: locked,
                           label: "Accept call from \(who) on \(model.deviceName)", edge: .trailing)
            } else {
                Color.clear.frame(width: Self.hitWidth)
            }
        }
        .frame(width: width, height: notch.height)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Incoming call from \(who) on \(model.deviceName)")
    }

    private func callButton(_ action: RemoteCallAction, symbol: String, color: Color, locked: Bool,
                            label: String, edge: HorizontalAlignment) -> some View {
        Button {
            // A click already on its way when the ringing appeared never answers or declines.
            guard !model.demo, NotchCall.acceptsClick(ringingSince: model.ringingSince, now: Date()) else { return }
            actions.callAction(action)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: Self.circle, height: Self.circle)
                .background(color, in: Circle())
                .padding(edge == .leading ? .leading : .trailing, 8)
                .frame(width: Self.hitWidth, height: notch.height, alignment: edge == .leading ? .leading : .trailing)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(locked)
        .opacity(locked ? 0.4 : 1)
        .accessibilityLabel(label)
    }

    // MARK: Active call: time; a click expands

    private var compact: some View {
        Button(action: onExpand) {
            HStack(spacing: 0) {
                HStack(spacing: 6) {
                    Image(systemName: "phone.fill").font(.system(size: 11))
                    timer
                }
                .frame(width: wing(.call), alignment: .leading)
                Color.clear.frame(width: notch.width + 28)
                Text(who).font(.system(size: 12)).foregroundStyle(Ink.muted).lineLimit(1)
                    .frame(width: wing(.call), alignment: .trailing)
            }
            .frame(width: NotchState.call.spec.width * notch.width, height: notch.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Call with \(who)")
        .accessibilityHint("Shows the call controls")
    }

    private var timer: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            Text(NotchCall.elapsed(since: model.activeSince ?? context.date, now: context.date))
                .font(.system(size: 12, weight: .medium)).monospacedDigit()
        }
    }

    // MARK: Expanded call: caller, time, the phone's actions

    private var expanded: some View {
        let parts = NotchCall.split(call?.actions ?? [])
        let buttons = (parts.answer.map { [$0] } ?? []) + parts.others + (parts.decline.map { [$0] } ?? [])
        let locked = call?.actionSent == true
        let width = NotchState.callExpanded.spec.width * notch.width
        return VStack(alignment: .leading, spacing: 10) {
            // Top band at notch level: caller left of the camera, time right of it.
            HStack(spacing: 0) {
                Text(who).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Color.clear.frame(width: notch.width + 20)
                timer.foregroundStyle(Ink.muted)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .frame(height: notch.height)
            if let detail = call?.detail, !detail.isEmpty, detail != who {
                Text(detail).font(.caption).foregroundStyle(Ink.muted).lineLimit(1)
            }
            if let theirs = model.calendarTheirs {
                Label(theirs, systemImage: "person.crop.circle").font(.caption).foregroundStyle(Ink.muted).lineLimit(1)
                    .accessibilityLabel("\(who): \(theirs)")
            }
            if let mine = model.calendarMine {
                Label(mine, systemImage: "calendar").font(.caption).foregroundStyle(Ink.muted).lineLimit(1)
            }
            HStack(spacing: 8) {
                if buttons.isEmpty {
                    Text("Use the phone to control this call.").font(.caption).foregroundStyle(Ink.muted)
                }
                ForEach(buttons) { action in
                    Button(action.title) { if !model.demo { actions.callAction(action) } }
                        .buttonStyle(NotchCallButtonStyle(role: NotchCall.isEnd(action.title) ? .end : NotchCall.isAnswer(action.title) ? .answer : .other))
                        .disabled(locked)
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 16)
        .frame(width: width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(GeometryReader { proxy in
            Color.clear.onAppear { onExpandedHeight(proxy.size.height) }
                .onChange(of: proxy.size.height) { onExpandedHeight($0) }
        })
    }
}

/// Call colours are the one exception to "no green" (decision 11): answer green, end red, the rest Ink.
struct NotchCallButtonStyle: ButtonStyle {
    enum Role { case answer, end, other }
    let role: Role
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let fill: Color = switch role {
        case .answer: Color(nsColor: .systemGreen)
        case .end: Color(nsColor: .systemRed)
        case .other: Ink.chip
        }
        return configuration.label
            .font(.callout.weight(.semibold))
            .foregroundStyle(role == .other ? Ink.ink : .white)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(fill.opacity(configuration.isPressed ? 0.8 : 1), in: Capsule())
            .opacity(isEnabled ? 1 : 0.4)
    }
}
