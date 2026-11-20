import AppKit
import Security

/// Share ▸ Telun: file URLs are accepted only from Telun's own Share Extension (security review
/// SE-1). Any process can `open -a Telun <path>`, and Telun (not sandboxed) must not offer to send a
/// file that process named. The open event's sender is checked against a code requirement: the
/// extension's identifier, signed by the same team as this app. Unsigned/ad-hoc builds have no team,
/// so the path is closed there.
enum ShareSender {
    static let extensionIdentifier = "dev.bridgey.mac.share"
    /// One share brings at most this many files (the extension's own activation limit).
    static let maximumFiles = 20

    /// The sender of the Apple Event being handled (application(_:open:)) is our Share Extension.
    static func currentEventIsFromShareExtension() -> Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              let token = event.attributeDescriptor(forKeyword: AEKeyword(keySenderAuditTokenAttr))?.data,
              let team = ownTeamIdentifier() else { return false }
        var code: SecCode?
        let attributes = [kSecGuestAttributeAudit: token] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code else { return false }
        let accepted = satisfies(code, requirement(team: team))
        if !accepted { NSLog("FILES share sender rejected: %@", senderIdentifier(code) ?? "unknown") }
        return accepted
    }

    /// For the log only: who sent a rejected open (an identifier, never a path or file name).
    private static func senderIdentifier(_ code: SecCode) -> String? {
        var staticCode: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, [], &info) == errSecSuccess else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoIdentifier as String] as? String
    }

    static func requirement(team: String) -> String {
        "identifier \"\(extensionIdentifier)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
    }

    private static func satisfies(_ code: SecCode, _ text: String) -> Bool {
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    private static func ownTeamIdentifier() -> String? {
        var me: SecCode?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(me, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess
        else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }
}
