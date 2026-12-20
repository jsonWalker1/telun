import AppKit
import Foundation

/// A phone number reduced to an optional leading "+" and digits, or nil. Only the usual formatting is accepted (spaces,
/// dashes, dots, parentheses, one leading "+"), and 3 to 15 digits: nothing that dials a code or an extension.
func normalizedPhoneNumber(_ value: String) -> String? {
    let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
    let plus = text.hasPrefix("+")
    let rest = plus ? String(text.dropFirst()) : text
    let formatting: Set<Character> = ["-", "(", ")", ".", " "]
    guard rest.allSatisfy({ ("0"..."9").contains($0) || formatting.contains($0) }) else { return nil }
    let digits = rest.filter { ("0"..."9").contains($0) }
    guard (3...15).contains(digits.count) else { return nil }
    return (plus ? "+" : "") + digits
}

/// A number from a phone link or the clipboard waits for the phone: it goes out once the session is up and the
/// phone's feature state is known.
func pendingPhoneCallCanDispatch(isConnected: Bool, featureStateReceived: Bool) -> Bool {
    isConnected && featureStateReceived
}

@MainActor
final class CallServiceProvider: NSObject {
    private let onCall: (String) -> Void

    init(onCall: @escaping (String) -> Void) {
        self.onCall = onCall
    }

    @objc func callWithBridgey(
        _ pasteboard: NSPasteboard,
        userData: String,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        guard let value = pasteboard.string(forType: .string), normalizedPhoneNumber(value) != nil else {
            error.pointee = "The selected text is not a supported phone number."
            return
        }
        onCall(value)
    }
}
