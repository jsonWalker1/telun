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
    /// the order decides, as in Android's call style (decline first, answer last). Without a Decline, an action that
    /// ends the call (Hang Up) takes its place: a Samsung call the phone cannot tell from ringing has only that
    /// (HW 2026-12-27, the notch showed no button for 20 minutes).
    static func split(_ actions: [RemoteCallAction]) -> (decline: RemoteCallAction?, answer: RemoteCallAction?, others: [RemoteCallAction]) {
        var decline = actions.first { isDecline($0.title) } ?? actions.first { $0.title.localizedCaseInsensitiveContains("hang up") }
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

    /// UX 2026-11-26: who is calling - the contact's name when known (the phone's or this Mac's
    /// contacts), else the whole number, grouped; [number] is the number beside a name.
    struct Caller: Equatable {
        let title: String
        let number: String?
        /// The title is a number: it may lose leading digits when short of room, never the end.
        let titleIsNumber: Bool
    }

    static func caller(_ call: RemoteCallStatus, contactName: String?) -> Caller {
        let raw = call.caller.trimmingCharacters(in: .whitespaces)
        let number = [raw, call.detail.trimmingCharacters(in: .whitespaces)].first(where: isNumber).map(formattedNumber)
        if let contactName, !contactName.isEmpty { return Caller(title: contactName, number: number, titleIsNumber: false) }
        if !raw.isEmpty, !isNumber(raw) { return Caller(title: raw, number: number, titleIsNumber: false) }
        if let number { return Caller(title: number, number: nil, titleIsNumber: true) }
        return Caller(title: call.applicationName, number: nil, titleIsNumber: false)
    }

    static func isNumber(_ text: String) -> Bool {
        let digits = text.filter(\.isNumber).count
        return digits >= 3 && text.allSatisfy { $0.isNumber || " +-().".contains($0) }
    }

    /// "+420777123456" -> "+420 777 123 456"; a 9-digit national number in threes; anything else
    /// in threes after the country code (best effort, never drops a digit). A grouped number stays.
    static func formattedNumber(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let digits = trimmed.filter(\.isNumber)
        // Already grouped (the phone formatted it): kept as it is.
        guard isNumber(trimmed), digits.count >= 6, !trimmed.contains(where: { " -().".contains($0) }) else { return trimmed }
        func threes(_ s: Substring) -> String {
            var out: [String] = []
            var rest = s
            while !rest.isEmpty { out.append(String(rest.prefix(3))); rest = rest.dropFirst(3) }
            return out.joined(separator: " ")
        }
        if trimmed.hasPrefix("+") {
            let codeLength = digits.count > 9 ? min(3, digits.count - 9) : 0
            guard codeLength > 0 else { return "+" + threes(Substring(digits)) }
            return "+" + digits.prefix(codeLength) + " " + threes(digits.dropFirst(codeLength))
        }
        return threes(Substring(digits))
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
    /// More than one phone connected: the call says which one rings.
    @Published var severalPhones = false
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
    private var caller: NotchCall.Caller? { call.map { NotchCall.caller($0, contactName: actions.callerName($0)) } }
    private var who: String { caller?.title ?? "" }
    /// The full caller for VoiceOver: never shortened.
    private var whoSpoken: String {
        guard let caller else { return "" }
        return caller.number.map { "\(caller.title), \($0)" } ?? caller.title
    }
    private var onPhone: String { model.severalPhones && !model.deviceName.isEmpty ? " on \(model.deviceName)" : "" }
    /// Ringing's right wing: which phone (several), else the number beside a name, else "Incoming call".
    private var ringingDetail: String {
        if model.severalPhones, !model.deviceName.isEmpty { return model.deviceName }
        return caller?.number ?? "Incoming call"
    }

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
    /// The audio-output menu beside Accept, shown only when the phone reported outputs for this call.
    static let routeWidth: CGFloat = 24

    private var routes: [String] { call?.availableAudioRoutes ?? [] }

    private var ringing: some View {
        let parts = NotchCall.split(call?.actions ?? [])
        let locked = call?.actionSent == true
        let width = NotchState.ringing.spec.width * notch.width
        let text = max(0, (width - notch.width - 28) / 2 - Self.hitWidth - 6)
        return HStack(spacing: 0) {
            if let decline = parts.decline {
                callButton(decline, symbol: "phone.down.fill", color: Color(nsColor: .systemRed), locked: locked,
                           label: "Decline call from \(whoSpoken)", edge: .leading)
            } else {
                Color.clear.frame(width: Self.hitWidth)
            }
            Text(who).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                .truncationMode(caller?.titleIsNumber == true ? .head : .tail)
                .minimumScaleFactor(0.85)
                .frame(width: text, alignment: .leading)
                .padding(.leading, 6)
            Color.clear.frame(width: notch.width + 28)
            Text(ringingDetail).font(.system(size: 12)).foregroundStyle(Ink.muted).lineLimit(1)
                .truncationMode(.head)
                .minimumScaleFactor(0.85)
                .frame(width: max(0, text - (routes.isEmpty ? 0 : Self.routeWidth)), alignment: .trailing)
                .padding(.trailing, 6)
            // HW 2026-12-27: answer on the earpiece, the speaker or Bluetooth, as the call overlay offers.
            if let answer = parts.answer, !routes.isEmpty {
                Menu {
                    ForEach(routes, id: \.self) { route in
                        Button("\(answer.title) · \(audioRouteLabel(route, bluetoothName: call?.bluetoothRouteName))") {
                            guard !model.demo, NotchCall.acceptsClick(ringingSince: model.ringingSince, now: Date()) else { return }
                            actions.callAction(answer, route: route)
                        }
                    }
                } label: {
                    Image(systemName: "speaker.wave.2.fill").font(.system(size: 11))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .frame(width: Self.routeWidth, height: notch.height)
                .disabled(locked)
                .accessibilityLabel("Answer on a chosen audio output")
            }
            if let answer = parts.answer {
                callButton(answer, symbol: "phone.fill", color: Color(nsColor: .systemGreen), locked: locked,
                           label: "Accept call from \(whoSpoken)\(onPhone)", edge: .trailing)
            } else {
                Color.clear.frame(width: Self.hitWidth)
            }
        }
        .frame(width: width, height: notch.height)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Incoming call from \(whoSpoken)\(onPhone)")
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

    // MARK: Active call: time, caller and Hang Up; a click elsewhere expands

    private var compact: some View {
        // HW 2026-12-27: ending a call needed the expanded view; the compact one has its own Hang Up.
        let end = NotchCall.split(call?.actions ?? []).decline
        let nameWidth = max(0, wing(.call) - (end == nil ? 0 : Self.hitWidth))
        return HStack(spacing: 0) {
            Button(action: onExpand) {
                HStack(spacing: 0) {
                    HStack(spacing: 6) {
                        Image(systemName: "phone.fill").font(.system(size: 11))
                        timer
                    }
                    .frame(width: wing(.call), alignment: .leading)
                    Color.clear.frame(width: notch.width + 28)
                    Text(who).font(.system(size: 12)).foregroundStyle(Ink.muted).lineLimit(1)
                        .truncationMode(caller?.titleIsNumber == true ? .head : .tail)
                        .frame(width: nameWidth, alignment: .trailing)
                }
                .frame(height: notch.height)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("On call with \(whoSpoken)")
            .accessibilityHint("Shows the call controls and more")
            if let end {
                callButton(end, symbol: "phone.down.fill", color: Color(nsColor: .systemRed), locked: call?.actionSent == true,
                           label: "End call with \(whoSpoken)", edge: .trailing)
            }
        }
        .frame(width: NotchState.call.spec.width * notch.width, height: notch.height)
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
                .onChange(of: proxy.size.height) { _, height in onExpandedHeight(height) }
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
