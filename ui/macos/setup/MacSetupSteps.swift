import Foundation

// FIRST-RUN SETUP on the Mac (UX 2026-12-25): one step at a time in the menu bar panel, each explained before the
// system asks. Pure logic and copy here (tested). Every step except pairing can be skipped and is never asked
// again by itself; Settings > Setup guide reopens it.

enum MacSetupStep: String, CaseIterable {
    case welcome, notifications, bluetooth, pair, accessibility, notch, phoneApps, done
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
}

struct MacSetupCopy: Equatable {
    let title: String
    let body: String
    let primary: String
    let secondary: String?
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
        case .phoneApps: return s.phoneApps
        }
    }

    /// Phone & Messages is about a paired phone, so it is only offered once one is paired.
    static func applies(_ step: MacSetupStep, _ s: MacSetupStatus) -> Bool { step != .phoneApps || s.paired }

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
        case .phoneApps: return "Phone & Messages"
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
                    + "The next steps explain each permission before macOS asks for it. You can skip any of them except pairing, and change your mind later in Settings.",
                primary: "Start", secondary: nil)
        case .notifications:
            return MacSetupCopy(
                title: "Let \(app) alert you",
                body: "Without this, \(app) cannot show you anything: not a call, not a pairing request, not a message from your phone. Requests simply pass by silently. It only shows alerts about your own devices.",
                primary: "Allow notifications", secondary: "Not now")
        case .bluetooth:
            return MacSetupCopy(
                title: "Keep \(app) working without Wi-Fi",
                body: "Bluetooth lets your phone and Mac stay connected when there is no shared Wi-Fi, so notifications and controls keep working. "
                    + "The link is authenticated with the same pairing as Wi-Fi. It is still one more way for a device within a few metres to try to reach \(app). "
                    + "If you only use \(app) at home on Wi-Fi, you may not need it. It is your choice, and you can change it any time in Settings.",
                primary: "Turn on Bluetooth", secondary: "Not now")
        case .pair:
            return MacSetupCopy(
                title: "Pair with your phone",
                body: "This shows a QR code. Open \(app) on your phone and scan it. Pairing is what makes the two devices trust each other; nothing works before it.",
                primary: "Show QR code", secondary: "Pair later")
        case .accessibility:
            return MacSetupCopy(
                title: "Control this Mac from your phone",
                body: "Lets your phone move the pointer and type on this Mac, and lets \(app) read the media keys. macOS sends you to Privacy & Security \u{2192} Accessibility, where you switch \(app) on yourself. "
                    + "\(app) uses it only for the features you turn on.",
                primary: "Open Accessibility settings", secondary: "Not now")
        case .notch:
            return MacSetupCopy(
                title: "The notch island",
                body: "\(app) shows calls, music and transfers around the notch, or as a small drop at the top of the screen on a display without one. It is on now. You can turn it off here or later in Settings.",
                primary: "Keep it on", secondary: "Turn it off")
        case .phoneApps:
            let phone = s.onlyPhoneName ?? "your phone"
            if s.pairedPhoneCount > 1 {
                return MacSetupCopy(
                    title: "Phone & Messages",
                    body: "This Mac can show a phone's contacts, recent calls and texts, and send texts through it. You have several phones paired, so you choose which one in Settings \u{2192} Labs. The phone then asks its owner to allow it.",
                    primary: "Continue", secondary: nil)
            }
            if let waiting = s.waitingOnPhone {
                return MacSetupCopy(
                    title: "Waiting for \(waiting)",
                    body: "Open \(app) on \(waiting) and tap Allow. If you see no notification there, open the app: the question is waiting inside.",
                    primary: "Waiting\u{2026}", secondary: "Not now")
            }
            return MacSetupCopy(
                title: "Phone & Messages with \(phone)",
                body: "Shows \(phone)'s contacts, recent calls and texts in Phone and Messages windows on this Mac, and sends texts through it. "
                    + "Your phone decides: it asks its owner to allow it, with one tap, and can turn it off any time.",
                primary: "Ask \(phone)", secondary: "Not now")
        case .done:
            let open = open(s)
            return MacSetupCopy(
                title: "You're set",
                body: open.isEmpty ? "Everything is on. You can reopen this guide any time in Settings."
                    : "Still off: " + open.map(label).joined(separator: ", ") + ". Nothing will ask you again; turn them on in Settings whenever you like.",
                primary: "Done", secondary: nil)
        }
    }
}
