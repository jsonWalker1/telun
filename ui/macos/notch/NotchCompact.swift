import AppKit
import SwiftUI

/// Notch island N2: the short moments. `NotchEvents` turns two successive
/// AppStates into what the island should say; `NotchCompactView` draws it in the two wings beside
/// the camera, at notch height.

enum NotchEvent: Equatable {
    /// A device connected: its name and, if known, its battery.
    case arrive(name: String, battery: Int?)
    /// Text from a device landed on this Mac's clipboard ([sensitive]: a 2FA code or password, cleared in a minute).
    case clipboard(from: String, sensitive: SensitiveClipKind? = nil)
    /// A phone notification (a message) alerted here: app and sender, never the text.
    case message(app: String, sender: String)
    /// A transfer finished: sent (outgoing) or received.
    case finished(outgoing: Bool, name: String, peer: String)
    /// A call ended or was missed: "Call ended" / "Missed call" and who.
    case callEnded(title: String, who: String)
}

enum NotchEvents {
    /// Nothing on the first state (launch is not an arrival).
    static func diff(from old: AppState?, to new: AppState) -> [NotchEvent] {
        guard let old else { return [] }
        var events: [NotchEvent] = []
        let before = Set(old.connectedDevices.map(\.id))
        for device in new.connectedDevices where !before.contains(device.id) {
            events.append(.arrive(name: device.item.name, battery: device.battery.current?.level))
        }
        if let arrival = new.clipboardArrival, arrival.count != old.clipboardArrival?.count {
            events.append(.clipboard(from: arrival.deviceName, sensitive: arrival.sensitive))
        }
        // A transfer that ended at full progress finished; a cancelled or failed one says nothing here
        // (the transfer window and notifications say it).
        if let message = new.notificationArrival, message.count != old.notificationArrival?.count {
            events.append(.message(app: message.appName, sender: message.sender))
        }
        if let call = new.finishedCall, call != old.finishedCall {
            events.append(.callEnded(title: finishedRemoteCallTitle(call.outcome),
                                     who: call.caller.isEmpty ? call.applicationName : call.caller))
        }
        // Outgoing: a transfer that ended at full progress was sent. Incoming: a file that was saved
        // (a small file can arrive faster than any progress the island ever sees).
        if let ended = old.activeTransfer, ended.outgoing, new.activeTransfer?.id != ended.id, (ended.percent ?? 0) >= 99 {
            events.append(.finished(outgoing: true, name: ended.name, peer: ended.peerName))
        }
        if let file = new.recentFiles.first, file.at > (old.recentFiles.first?.at ?? .distantPast) {
            // A batch says its count ("12 photos") instead of a name per file (ux 2026-11-22).
            let group = RecentFiles.groups(new.recentFiles).first { $0.files.contains(file) }
            let name = (group?.files.count ?? 1) > 1 ? group!.label : file.name
            events.append(.finished(outgoing: false, name: name, peer: file.from))
        }
        return events
    }
}

/// What the compact wings show right now.
enum NotchCompactContent: Hashable {
    case arrive(name: String, battery: Int?)
    case clipboard(from: String, sensitive: SensitiveClipKind? = nil)
    case message(app: String, sender: String)
    case transfer(name: String, outgoing: Bool, percent: Int?)
    case finished(outgoing: Bool, name: String, peer: String)
    case callEnded(title: String, who: String)
    /// A file is being dragged: where a drop goes (nil: no phone can take files now).
    case dropTarget(name: String?)
    /// N5: the phone plays music (its artwork, if any).
    /// [appIcon]: the Mac's icon of the app that plays (Spotify, …) when the Mac has it.
    case media(artwork: NSImage?, title: String, appIcon: NSImage? = nil)
    /// PROD-10: unread messages in the notch stack.
    case unread
    /// TLS-30: "<device> forgot this Mac" (or how many need attention).
    case attention(text: String)

    var transient: NotchTransient? {
        switch self {
        case .arrive: .arrive
        case .clipboard: .clipboard
        case .message: .message
        case let .finished(outgoing, _, _): outgoing ? .sent : .received
        case .callEnded: .ended
        case .transfer, .dropTarget, .media, .unread, .attention: nil
        }
    }

    /// VoiceOver announcement for the moment.
    var announcement: String {
        switch self {
        case let .arrive(name, _): "\(name) connected"
        case let .clipboard(from, sensitive):
            switch sensitive {
            case .code?: "2FA code from \(from) on the clipboard. Clears in 1 minute."
            case .password?: "Password from \(from) on the clipboard. Clears in 1 minute."
            case nil: "Clipboard from \(from)"
            }
        case let .message(app, sender): "\(app): \(sender)"
        case let .transfer(name, outgoing, _): outgoing ? "Sending \(name)" : "Receiving \(name)"
        case let .finished(outgoing, name, peer): outgoing ? "\(name) sent to \(peer)" : "\(name) received from \(peer)"
        case let .callEnded(title, who): "\(title), \(who)"
        case let .dropTarget(name): name.map { "Drop to send to \($0)" } ?? "No phone can take files now"
        case let .media(_, title, _): "Playing \(title)"
        case .unread: "Unread phone notifications"
        case let .attention(text): text
        }
    }

    init(_ event: NotchEvent) {
        switch event {
        case let .arrive(name, battery): self = .arrive(name: name, battery: battery)
        case let .clipboard(from, sensitive): self = .clipboard(from: from, sensitive: sensitive)
        case let .message(app, sender): self = .message(app: app, sender: sender)
        case let .finished(outgoing, name, peer): self = .finished(outgoing: outgoing, name: name, peer: peer)
        case let .callEnded(title, who): self = .callEnded(title: title, who: who)
        }
    }
}

@MainActor
final class NotchCompactModel: ObservableObject {
    @Published var content: NotchCompactContent?
    /// The shape's current width, so each wing knows its room.
    @Published var width: CGFloat = 0
    /// Bumped on every arrival: the Filament line runs once along the bottom edge.
    @Published var latch = 0
    /// "Received": the file the left wing lets you drag out; a click there opens the overview.
    @Published var receivedFile: URL?
    /// PROD-10 unread dot, also beside the music (owner 2026-11-26: the dot is too good to lose).
    @Published var unread = false
    var onOpen: () -> Void = {}

    /// Arrivals that announce themselves with the latch (not progress, Sent, Call ended or ringing).
    static func latches(_ content: NotchCompactContent) -> Bool {
        switch content {
        case .arrive, .message, .clipboard: true
        case let .finished(outgoing, _, _): !outgoing
        default: false
        }
    }
}

struct NotchCompactView: View {
    @ObservedObject var model: NotchCompactModel
    let notch: NotchGeometry
    let maxWidth: CGFloat
    /// Tall enough for the drop target, which grows below the band.
    var maxHeight: CGFloat = 0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var latchProgress: CGFloat = 0
    @State private var latchOpacity: Double = 0

    /// Each wing: half of what the shape adds to the notch, less 10 pt beside the camera and 14 pt
    /// from the rounded outer edge.
    private var wing: CGFloat { max(0, (model.width - notch.width) / 2 - 20) }

    private var isDrop: Bool { if case .dropTarget = model.content { return true }; return false }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .bottom) {
                if !isDrop {
                    HStack(spacing: 0) {
                        left.frame(width: wing, alignment: .leading)
                        Color.clear.frame(width: notch.width + 16)
                        right.frame(width: wing, alignment: .trailing)
                    }
                    .frame(width: model.width, height: notch.height)
                    // Readable at a glance: 13 pt, Ink on black, shrink a little before truncating.
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Ink.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .id(model.content)
                    .transition(.opacity)
                }

                // The Filament latch: one line along the bottom edge on arrival.
                Rectangle()
                    .fill(Ink.filament)
                    .frame(width: max(0, model.width - 24) * latchProgress, height: 1.5)
                    .opacity(latchOpacity)
            }
            .frame(width: maxWidth, height: notch.height)
            if case let .dropTarget(name) = model.content {
                dropBody(name)
            }
        }
        .frame(width: maxWidth, height: max(maxHeight, notch.height), alignment: .top)
        .animation(.easeInOut(duration: 0.15), value: model.content)
        .environment(\.colorScheme, .dark)
        .onChange(of: model.latch) { runLatch() }
        .accessibilityHidden(true)
    }

    /// The drop target's body, below the band: large and centred, nothing at the screen edge.
    private func dropBody(_ name: String?) -> some View {
        VStack(spacing: 4) {
            Image(systemName: name == nil ? "xmark.circle" : "arrow.down.circle")
                .font(.system(size: 20, weight: .medium))
            Text(name == nil ? "No phone can take files" : "Drop to send")
                .font(.system(size: 14, weight: .semibold))
            Text(name ?? "Files need Wi‑Fi")
                .font(.system(size: 12))
                .foregroundStyle(Ink.muted)
        }
        .foregroundStyle(Ink.ink)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .frame(width: max(0, model.width - 32))
        .padding(.top, 8)
        .transition(.opacity)
    }

    private func runLatch() {
        guard !reduceMotion else {
            // No sweep: the full line fades in, holds and fades out.
            latchProgress = 1
            latchOpacity = 0
            withAnimation(.easeIn(duration: 0.15)) { latchOpacity = 1 }
            withAnimation(.easeOut(duration: 0.5).delay(0.75)) { latchOpacity = 0 }
            return
        }
        latchProgress = 0
        latchOpacity = 1
        withAnimation(.timingCurve(0.3, 0.7, 0.2, 1, duration: 0.6)) { latchProgress = 1 }
        withAnimation(.easeOut(duration: 0.5).delay(0.6)) { latchOpacity = 0 }
    }

    @ViewBuilder private var left: some View {
        switch model.content {
        case let .arrive(name, _):
            Label(name, systemImage: "smartphone")
        case let .clipboard(from, sensitive):
            Label(from, systemImage: sensitive == nil ? "doc.on.clipboard" : "key.fill")
        case let .message(_, sender):
            Label(sender, systemImage: "bubble.left.fill")
        case let .transfer(name, outgoing, _):
            Label(name, systemImage: outgoing ? "arrow.up" : "arrow.down").truncationMode(.middle)
        case let .finished(outgoing, _, _):
            if !outgoing, let file = model.receivedFile {
                // The file icon is a drag source: drop it on the desktop, in Mail, anywhere.
                HStack(spacing: 6) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: file.path))
                        .resizable()
                        .frame(width: 20, height: 20)
                    Text("Received")
                }
                .contentShape(Rectangle())
                .overlay(FileDragSource(url: file, onClick: model.onOpen))
                .help("Drag the file out, or click for more")
            } else {
                Label(outgoing ? "Sent" : "Received", systemImage: "checkmark")
            }
        case let .callEnded(title, _):
            Label(title, systemImage: "phone.down")
        case let .dropTarget(name):
            Label(name == nil ? "Can't send" : "Drop to send", systemImage: name == nil ? "xmark" : "arrow.down.to.line")
        case let .media(artwork, title, appIcon):
            // User 2026-11-25: what plays and from which app, at a glance, without opening the notch.
            HStack(spacing: 6) {
                Group {
                    if let icon = appIcon ?? artwork {
                        Image(nsImage: icon).resizable().aspectRatio(contentMode: appIcon == nil ? .fill : .fit)
                    } else {
                        Image(systemName: "music.note").font(.system(size: 10, weight: .semibold))
                            .frame(maxWidth: .infinity, maxHeight: .infinity).background(Ink.chip)
                    }
                }
                .frame(width: 18, height: 18)
                .clipShape(RoundedRectangle(cornerRadius: appIcon == nil ? 5 : 0, style: .continuous))
                Text(title).truncationMode(.tail)
            }
        case let .attention(text):
            Text(text).truncationMode(.tail)
        case .unread, nil:
            EmptyView()
        }
    }

    @ViewBuilder private var right: some View {
        switch model.content {
        case let .arrive(_, battery):
            HStack(spacing: 5) {
                InkStatusDot(status: .connected)
                Text(battery.map { "\($0) %" } ?? "Connected").foregroundStyle(Ink.muted)
            }
        case let .clipboard(_, sensitive):
            // Never the code itself (screen sharing, recordings): what it is and that it leaves in a minute.
            switch sensitive {
            case .code?: Text("Code · ⌘V · 1 min").foregroundStyle(Ink.muted)
            case .password?: Text("Password · ⌘V · 1 min").foregroundStyle(Ink.muted)
            case nil: Text("⌘V").foregroundStyle(Ink.muted)
            }
        case let .message(app, _):
            Text(app).foregroundStyle(Ink.muted)
        case let .transfer(_, _, percent):
            HStack(spacing: 6) {
                Text(percent.map { "\($0) %" } ?? "…").monospacedDigit().foregroundStyle(Ink.muted)
                ZStack {
                    Circle().stroke(Ink.line, lineWidth: 2)
                    Circle().trim(from: 0, to: CGFloat(percent ?? 0) / 100)
                        .stroke(Ink.filament, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 13, height: 13)
            }
        case let .finished(_, name, _):
            Text(name).foregroundStyle(Ink.muted).truncationMode(.middle)
        case let .callEnded(_, who):
            Text(who).foregroundStyle(Ink.muted)
        case let .dropTarget(name):
            Text(name ?? "Needs Wi‑Fi").foregroundStyle(Ink.muted)
        case .media:
            HStack(spacing: 6) {
                if model.unread {
                    Circle().fill(Ink.filament).frame(width: 6, height: 6)
                        .accessibilityLabel("Unread phone notifications")
                }
                NotchEqualiser()
            }
        case .unread:
            Circle().fill(Ink.filament).frame(width: 6, height: 6)
                .accessibilityLabel("Unread phone notifications")
        case .attention:
            Circle().fill(Color(nsColor: .systemOrange)).frame(width: 6, height: 6).accessibilityHidden(true)
        case nil:
            EmptyView()
        }
    }
}

/// The compact content never takes a click: the shape underneath does (a click opens the overview).
final class NotchPassthroughHostingView<Content: View>: NSHostingView<Content> {
    /// The one region that takes the mouse (the received file's icon); everything else falls through.
    var interactiveRect: (() -> CGRect?)?

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let rect = interactiveRect?(), rect.contains(convert(point, from: superview)) else { return nil }
        return super.hitTest(point)
    }
}

/// N5: three bars that move while the phone plays (still under Reduce Motion).
struct NotchEqualiser: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 12, paused: reduceMotion)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0..<3) { bar in
                    let phase = reduceMotion ? 0.6 : 0.35 + 0.65 * abs(sin(t * (3.1 + Double(bar) * 1.7) + Double(bar)))
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Ink.filament)
                        .frame(width: 3, height: 14 * phase)
                }
            }
            .frame(width: 13, height: 14, alignment: .bottom)
        }
    }
}
