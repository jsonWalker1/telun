import Foundation

// FIRST-RUN SETUP on the Mac (UX 2026-12-25): one step at a time in the menu bar panel, each explained before the
// system asks. Pure logic and copy here (tested). Every step except pairing can be skipped and is never asked
// again by itself; Settings > Setup guide reopens it.

enum MacSetupStep: String, CaseIterable {
    case welcome, notifications, bluetooth, pair, phone, accessibility, notch, done
}

/// What is true now, read live: a permission can be revoked at any time.
struct MacSetupStatus: Equatable {
    var notifications: Bool
    var bluetooth: Bool
    var paired: Bool
    var accessibility: Bool
    var phoneApps: Bool
    var pairedPhoneCount: Int = 0
    var onlyPhoneName: String?
    /// A request to the phone is open (Phone & Messages), with the phone's name.
    var waitingOnPhone: String?
    /// The QR code was asked for in this guide (the pair step then reads "Pick up your phone").
    var qrShown: Bool = false
    /// "No, I already use Telun on my phone": the short path, the phone is already set up.
    var secondMac: Bool = false
}

struct MacSetupCopy: Equatable {
    let title: String
    let body: String
    let primary: String
    let secondary: String?
    /// A live line under the text ("Waiting for your phone", "Phone paired"), or nil.
    var status: String? = nil
    /// Numbered things to do, shown as a list under the text (empty for most steps).
    var instructions: [String] = []
    /// A closing note in smaller type under the list.
    var note: String? = nil
}

enum MacSetupSteps {
    static let order = MacSetupStep.allCases

    static func isSatisfied(_ step: MacSetupStep, _ s: MacSetupStatus) -> Bool {
        switch step {
        case .welcome, .done, .notch: return false // the notch is a choice, not a permission: always shown
        case .notifications: return s.notifications
        case .bluetooth: return s.bluetooth
        case .pair: return s.paired
        case .accessibility: return s.accessibility
        case .phone: return s.secondMac && s.phoneApps // a first Mac waits for the user's tap; a second Mac moves on when the phone says yes
        }
    }

    /// The hand-off to the phone only makes sense once a phone is paired; a second Mac has no Bluetooth screen (one switch beside the QR code).
    static func applies(_ step: MacSetupStep, _ s: MacSetupStatus) -> Bool {
        if step == .phone && !s.paired { return false }
        if step == .bluetooth && s.secondMac { return false }
        return true
    }

    static func next(after step: MacSetupStep, _ s: MacSetupStatus) -> MacSetupStep {
        var i = (order.firstIndex(of: step) ?? 0) + 1
        while i < order.count - 1, isSatisfied(order[i], s) || !applies(order[i], s) { i += 1 }
        return order[min(i, order.count - 1)]
    }

    static func position(_ step: MacSetupStep) -> (Int, Int)? {
        let middle = order.filter { $0 != .welcome && $0 != .done }
        guard let i = middle.firstIndex(of: step) else { return nil }
        return (i + 1, middle.count)
    }

    /// Steps still open (not the notch: it is a choice), for the Done screen.
    static func open(_ s: MacSetupStatus) -> [MacSetupStep] {
        order.filter { $0 != .welcome && $0 != .done && $0 != .notch && applies($0, s) && !isSatisfied($0, s) }
    }

    static func label(_ step: MacSetupStep) -> String {
        switch step {
        case .notifications: return "notifications"
        case .bluetooth: return "Bluetooth"
        case .pair: return "pairing"
        case .accessibility: return "remote control"
        default: return ""
        }
    }

    static func copy(_ step: MacSetupStep, _ s: MacSetupStatus) -> MacSetupCopy {
        let app = ProductName.display
        switch step {
        case .welcome:
            return MacSetupCopy(
                title: "Welcome to \(app)",
                body: "\(app) connects this Mac to your phone over your own network: notifications, clipboard, files, calls. Nothing goes through a server. "
                    + "The next steps explain each permission before macOS asks for it. You can skip any step and change your mind later in Settings. Pairing is needed before anything works.\n\n"
                    + "Is this your first Mac with \(app)?",
                primary: "Yes, set up \(app)", secondary: "No, I already use \(app) on my phone")
        case .notifications:
            return MacSetupCopy(
                title: "Let \(app) alert you",
                body: "Without this, \(app) cannot show you anything: not a call, not a pairing request, not a message from your phone. Requests simply pass by silently.",
                primary: "Allow notifications", secondary: "Not now")
        case .bluetooth:
            return MacSetupCopy(
                title: "Let \(app) use Bluetooth",
                body: "Keep Bluetooth on as usual: this only lets \(app) use it to reach your phone when there is no shared Wi-Fi. It uses the same pairing as Wi-Fi, "
                    + "but it is one more way for a nearby device to try to reach \(app). If you only use \(app) at home on Wi-Fi, you may not need it. It is your choice.",
                primary: "Allow \(app) to use Bluetooth", secondary: "Not now")
        case .pair:
            if s.qrShown {
                return MacSetupCopy(
                    title: "Pick up your phone",
                    body: "Open \(app) on your phone and scan the code on this Mac. This step finishes by itself once the phone is paired. The code is only for this scan.",
                    primary: "Show the code again", secondary: "Pair later",
                    status: s.paired ? "Phone paired" : "Waiting for your phone to connect\u{2026}")
            }
            return MacSetupCopy(
                title: "Pair with your phone",
                body: "This shows a QR code. Open \(app) on your phone and scan it, and this step finishes by itself. Pairing makes the two devices trust each other.",
                primary: "Show QR code", secondary: "Pair later")
        case .phone:
            let phone = s.onlyPhoneName ?? "your phone"
            if s.secondMac {
                return MacSetupCopy(
                    title: "Your phone is ready",
                    body: "Allow Phone & Messages for this Mac in the notification on \(phone). Nothing else to set up there.",
                    primary: s.waitingOnPhone == nil ? "Ask \(phone)" : "Ask again", secondary: "Skip",
                    status: s.phoneApps ? "Connected" : (s.waitingOnPhone == nil ? "Not asked yet" : "Waiting for \(phone)\u{2026} If you see no notification, open \(app) on the phone."))
            }
            return MacSetupCopy(
                title: "Finish on \(phone)",
                body: "Your phone is asking for a few permissions: notifications, running in the background, Phone & Messages. Keep it in your hand and follow it. "
                    + "When it says \"Back to your Mac\", continue here. Two steps are left on this Mac.",
                primary: "Continue on this Mac", secondary: "Skip phone steps",
                status: s.phoneApps ? "Phone & Messages: allowed on your phone" : "Phone & Messages: not allowed yet")
        case .accessibility:
            return MacSetupCopy(
                title: "Control this Mac from your phone",
                body: "This lets your phone move the pointer and type on this Mac, and lets \(app) read your Mac's media keys. "
                    + "macOS keeps it behind a switch that only you can turn on.",
                primary: "Open Accessibility settings", secondary: "Not now",
                status: s.accessibility ? "Accessibility is on" : "Waiting for you to switch \(app) on\u{2026}",
                instructions: [
                    "Click \u{201C}Open Accessibility settings\u{201D} below. macOS opens Privacy & Security \u{2192} Accessibility.",
                    "\(app) is usually in the list already, because it asked for this: just switch it on. Not there? Click + at the bottom, choose \(app) in Applications, and switch it on.",
                    "If macOS asks for your password or Touch ID, enter it.",
                    "If macOS offers to Quit & Reopen \(app), accept: this guide comes back to this step. Otherwise come back here; this step finishes by itself.",
                ],
                note: "Later, the first time you control a music player (Music or Spotify) from your phone, macOS asks whether \(app) may control that app. It asks separately for each app, and the answer is yours; if you say no, only that feature does not work.")
        case .notch:
            return MacSetupCopy(
                title: "The notch island",
                body: "\(app) shows calls, music and transfers around the notch, or as a small drop at the top of the screen on a display without one. It is on now. You can turn it off here or later in Settings.",
                primary: "Keep it on", secondary: "Turn it off")
        case .done:
            let open = open(s)
            return MacSetupCopy(
                title: "You're set",
                body: (open.isEmpty ? "Everything is on" + (s.phoneApps ? ", and Phone & Messages is allowed on your phone" : "") + ". You can reopen this guide any time in Settings."
                    : "Still off: " + open.map(label).joined(separator: ", ") + ". Nothing will ask you again; turn them on in Settings whenever you like.")
                    + (s.secondMac ? "\n\nNotifications and calls may appear on both of your Macs. You can change this in Settings." : ""),
                primary: "Done", secondary: nil)
        }
    }
}
