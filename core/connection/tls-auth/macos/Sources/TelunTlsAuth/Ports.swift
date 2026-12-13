import Foundation

// Ports: everything the core needs from the outside. Adapters implement them; the core has no sockets, timers, clocks or key stores of its own.

public protocol MonotonicClock { func now() -> TimeInterval }

public protocol TimerHandle { func cancel() }
public protocol TimerPort { func schedule(after: TimeInterval, _ fire: @escaping () -> Void) -> TimerHandle }

/// Decrypted TLS bytes of one connection. `onClosed` covers EOF, close_notify, half-close and errors.
public protocol ByteStream: AnyObject {
    func write(_ bytes: Data)
    func close()
    var onBytes: ((Data) -> Void)? { get set }
    var onClosed: (() -> Void)? { get set }
}

public struct PinnedPeer: Equatable {
    public let deviceID: String
    /// The pinned identity public key as an uncompressed X9.63 point.
    public let identityKey: Data
    public init(deviceID: String, identityKey: Data) { self.deviceID = deviceID; self.identityKey = identityKey }
}

/// The answer of a pin lookup. `unavailable` means the store could not answer NOW (a timeout, an unreadable record): it is NOT evidence that the device is not pinned.
public enum PinLookup: Equatable {
    case pinned(PinnedPeer)
    /// The store answered: the device is not pinned (or is blocked, or its stored key is invalid). A fact the device itself holds.
    case absent
    case unavailable
}

/// The answer of a revocation read. `unavailable` is a transient read problem; `pending` is a recorded Forget (or a record known to be lost); `clear` only after a successful read.
public enum RevocationStatus: Equatable { case clear, pending, unavailable }

/// Byte-exact lookup; nil when the device is not pinned or is blocked.
///
/// COMPATIBILITY (CR-2): `lookup` is what the core calls. Its DEFAULT derives it from `pinnedPeer`, which can only say pinned or absent: it can NEVER report `unavailable`, so a
/// storage problem would be taken for an absent pin (a permanent failure). The default exists for test doubles only. A PRODUCTION adapter MUST implement `lookup` itself and
/// return true from `reportsStoreUnavailability`; the adapters' tests assert it. (A protocol extension default cannot be detected at run time, hence the explicit flag.)
public protocol PinDirectory {
    func pinnedPeer(deviceID: String) -> PinnedPeer?
    func lookup(deviceID: String) -> PinLookup
    var reportsStoreUnavailability: Bool { get }
}
public extension PinDirectory {
    func lookup(deviceID: String) -> PinLookup { pinnedPeer(deviceID: deviceID).map(PinLookup.pinned) ?? .absent }
    var reportsStoreUnavailability: Bool { false }
}

/// Durable Forget: read at every decision point, never cached.
///
/// COMPATIBILITY (CR-2): `status` is what the core calls. Its DEFAULT derives it from `isRevocationPending` (pending or clear only, never `unavailable`): for test doubles only.
/// A PRODUCTION adapter MUST implement `status` itself and return true from `reportsStoreUnavailability`.
public protocol RevocationView {
    func isRevocationPending(_ deviceID: String) -> Bool
    func status(_ deviceID: String) -> RevocationStatus
    var reportsStoreUnavailability: Bool { get }
}
public extension RevocationView {
    func status(_ deviceID: String) -> RevocationStatus { isRevocationPending(deviceID) ? .pending : .clear }
    var reportsStoreUnavailability: Bool { false }
}

public enum SignInteraction: Equatable { case forbidden, allowed }
public enum TemporaryKeyReason: Equatable { case keyStoreLocked, hardwareBusy, notYetAvailable }
public enum PermanentKeyReason: Equatable { case keyMissing, keyInvalidated, signatureError }

public enum SignOutcome: Equatable {
    case signed(der: Data)
    /// USER_INTERACTION_REQUIRED: refused because the key would need the user and the request was non-interactive.
    case userInteractionRequired
    case temporarilyUnavailable(TemporaryKeyReason)
    case permanentFailure(PermanentKeyReason)
}

/// One signing attempt per call; never loops, never falls back to another key.
public protocol IdentitySigner {
    /// The identity public key as an uncompressed X9.63 point.
    var publicKey: Data { get }
    func sign(_ message: Data, interaction: SignInteraction) -> SignOutcome
}
