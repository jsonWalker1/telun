import Foundation

// N4 pre-commit cleanup: the small decisions around an unreadable trust state and a failed Forget, kept out of
// PairingCoordinator (which cannot be unit-constructed) so they can be tested on their own.

/// The one status line the UI shows. A message that reports an unresolved SECURITY outcome (a failed Forget) is
/// "sticky": a successful connection of an unrelated device, which clears ordinary transient errors, must not
/// clear it. Assigning nil (an explicit user action) clears everything, and a new message replaces the old one,
/// exactly as before. Only the automatic clear on authentication goes through [clearTransient].
struct FailureSlot: Equatable {
    private(set) var message: String?
    private var isSticky = false

    /// The ordinary assignment: nil clears, a message replaces whatever was shown and is not sticky.
    mutating func assign(_ newValue: String?) {
        message = newValue
        isSticky = false
    }

    /// A message that must survive unrelated successes (until the user acts or a new message replaces it).
    mutating func assignSticky(_ newValue: String) {
        message = newValue
        isSticky = true
    }

    /// What an unrelated successful authentication does: clears a transient error, keeps a sticky one.
    mutating func clearTransient() {
        if !isSticky { message = nil }
    }
}

/// Reset Identity must never run on an unreadable pairing list: "no paired device" would be a guess, the identity
/// would be rotated and the pins that cannot be read would survive and reappear pinned to a key that no longer exists.
enum ResetIdentityGate: Equatable {
    case proceed(paired: Set<String>)
    case refuse(message: String)

    /// `known` is `DeviceRegistry.knownTrustedDeviceIDs`: nil means the trust state is unreadable.
    static func decide(known: Set<String>?) -> ResetIdentityGate {
        guard let known else {
            return .refuse(message: "Paired devices couldn't be read from the Keychain, so nothing was reset. Try again once it is readable.")
        }
        return .proceed(paired: known)
    }
}

enum TrustRetry: Equatable {
    /// The registry was not locked: nothing was read or changed.
    case notLocked
    /// The registry was locked and is readable now; `onRecovered` ran exactly once.
    case recovered
    /// The registry was locked and still is.
    case stillLocked
}

extension DeviceRegistry {
    /// Retries the trust read only while the registry is locked. `onRecovered` runs once, and only after the read
    /// succeeded and every pending removal was applied: it is the place to refresh consumers and tell BLE that the
    /// set of trusted peers changed. It never runs for `.notLocked` or `.stillLocked`, so it cannot repeat.
    @discardableResult
    func recoverTrustIfLocked(onRecovered: () -> Void) -> TrustRetry {
        guard trustLock != nil else { return .notLocked }
        guard retryTrustLoad() else { return .stillLocked }
        onRecovered()
        return .recovered
    }
}
