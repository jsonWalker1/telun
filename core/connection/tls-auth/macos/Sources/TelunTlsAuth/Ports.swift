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

/// Byte-exact lookup; nil when the device is not pinned or is blocked.
public protocol PinDirectory { func pinnedPeer(deviceID: String) -> PinnedPeer? }
/// Durable Forget: read at every decision point, never cached.
public protocol RevocationView { func isRevocationPending(_ deviceID: String) -> Bool }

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
