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
}

struct MacSetupCopy: Equatable {
    let title: String
    let body: String
    let primary: String
    let secondary: String?
    /// A live line under the text ("Waiting for your phone", "Phone paired"), or nil.
    var status: String? = nil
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
        case .phone: return false // the user taps "Continue on this Mac" when the phone says it is done
        }
    }

    /// The hand-off to the phone only makes sense once a phone is paired.
    static func applies(_ step: MacSetupStep, _ s: MacSetupStatus) -> Bool { step != .phone || s.paired }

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
                    + "The next steps explain each permission before macOS asks for it. You can skip any step and change your mind later in Settings. Pairing is needed before anything works.",
                primary: "Start", secondary: nil)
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
            return MacSetupCopy(
                title: "Finish on \(phone)",
                body: "Your phone is asking for a few permissions: notifications, Phone & Messages, running in the background. Keep it in your hand and follow it. "
                    + "When it says \"Back to your Mac\", continue here. Two steps are left on this Mac.",
                primary: "Continue on this Mac", secondary: "Skip phone steps",
                status: s.phoneApps ? "Phone & Messages: allowed on your phone" : "Phone & Messages: not allowed yet")
        case .accessibility:
            return MacSetupCopy(
                title: "Control this Mac from your phone",
                body: "Lets your phone move the pointer and type on this Mac, and lets \(app) read the media keys. macOS opens Privacy & Security \u{2192} Accessibility. Switch \(app) on there, then click the \(app) icon in the menu bar to come back here. "
                    + "\(app) uses it for remote input and to read your Mac's media keys.",
                primary: "Open Accessibility settings", secondary: "Not now")
        case .notch:
            return MacSetupCopy(
                title: "The notch island",
                body: "\(app) shows calls, music and transfers around the notch, or as a small drop at the top of the screen on a display without one. It is on now. You can turn it off here or later in Settings.",
                primary: "Keep it on", secondary: "Turn it off")
        case .done:
            let open = open(s)
            return MacSetupCopy(
                title: "You're set",
                body: open.isEmpty ? "Everything is on" + (s.phoneApps ? ", and Phone & Messages is allowed on your phone" : "") + ". You can reopen this guide any time in Settings."
                    : "Still off: " + open.map(label).joined(separator: ", ") + ". Nothing will ask you again; turn them on in Settings whenever you like.",
                primary: "Done", secondary: nil)
        }
    }
}
