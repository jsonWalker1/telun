import CryptoKit
import Foundation

// C2.4 (L1): the lifecycle of THIS device's identity as the TLS layer sees it (twin of TlsIdentityLifecycle.kt). It exists so that "the identity is being replaced" is a state that
// registration, the use gate and the signer all read, instead of a sequence of steps that other code can interleave with.
//
//                 rotate: begin                 replace + verify + clear marker
//   (C2.6: UNAVAILABLE = a transient read failure, retryable by `refresh`; see the Kotlin twin.)
//   ACTIVE ───────────────────────► ROTATING ──────────────────────────────────────► ACTIVE (epoch + 1, a NEW key)
//      ▲                               │  any failure: the old key may be gone, the new one is not proven
//      │ rotate (explicit)             ▼
//      └────────────────── RECOVERY_REQUIRED ◄── start without a key, or with an interrupted rotation that cannot be resolved
//
// Initial state: ACTIVE when this Mac has a key, RECOVERY_REQUIRED when it has none (the identity is lost: the only way out is the user's explicit Reset Identity, which is
// `rotate`). A failure NEVER goes back to ACTIVE with the old or an unproven identity, and nothing here creates a key on its own.
//
// SERIALIZATION (macOS, C2.6 K1): MacTrustRegistry, MacIdentity and TrustLifecycle are main-thread types. Every entry point of the TLS layer (this lifecycle, the registry, the
// adapters, the signer) runs its body ON THE MAIN THREAD through `MainThreadConfinement.read / perform`: inline when it is already there, otherwise a synchronous hop. That holds in
// release builds too (it is not an assertion), so a callback from a stream queue cannot touch the state concurrently with Forget, and Forget, Reset Identity, registration and
// signing are each one uninterrupted main-thread turn. The price: a caller on another queue waits for the main thread, so the main thread must never wait for such a queue
// (it does not: the existing code hops to main the same way).
//
// LINEARIZATION POINTS: begin (ACTIVE/RECOVERY_REQUIRED -> ROTATING) and commit (ROTATING -> ACTIVE with a verified NEW key). While ROTATING or RECOVERY_REQUIRED
// `liveKeyIfActive()` is nil: the registry rejects every registration and ends every session at its gate, and a signer built for an earlier epoch refuses to sign.
//
// RESTART: the marker is written BEFORE the replacement and removed after the new key was verified. A marker found at start means the rotation was interrupted: the identity is
// ACTIVE again only if a key exists and it is not the one recorded in the marker; otherwise RECOVERY_REQUIRED.

/// C2.7: the main-thread boundary of the TLS layer. MacTrustRegistry, MacIdentity and the registry state are main-thread types.
///  - `perform`: a mutation with no result. Inline on the main thread, otherwise QUEUED on it: the caller never waits, so it cannot take part in a wait cycle. Calls from one thread
///    keep their order (the main queue is FIFO).
///  - `read`: the caller needs an answer. Inline on the main thread, otherwise it waits at most `readTimeout` for the main thread; if the main thread does not answer (it is blocked,
///    possibly waiting for this very thread) the call returns `fallback` (a refusal: fail closed) and the body is NEVER run later. A body that already started is waited for
///    (it runs on the main thread and does not depend on the caller). So a main -> background -> main wait cycle ends after `readTimeout` instead of hanging.
/// Rule: callbacks and effects are never run inside a body while a lock is held; the main thread must not wait on a queue that calls `read` without a timeout of its own.
enum MainThreadConfinement {
    /// Tests lower it; production keeps seconds, long enough for a busy main thread and short enough to end a wait cycle.
    static var readTimeout: TimeInterval = 5

    static func perform(_ body: @escaping () -> Void) {
        if Thread.isMainThread { body() } else { DispatchQueue.main.async(execute: body) }
    }

    private final class Call<T> {
        let lock = NSLock()
        var body: (() -> T)?
        var result: T?
    }

    /// `body` is a genuinely ESCAPING closure (C2.9, F7): it is handed to the main queue, so ARC owns its lifetime. (The earlier `withoutActuallyEscaping` required the closure to be
    /// uniquely referenced when the scope ended, but the main-thread block still held it while `done.signal()` woke the caller: a runtime trap on the normal path.) The CLAIM under
    /// `call.lock` is the only way the body starts: the main block takes it out of the box, the abandoning caller empties the box. Exactly one of them gets it, so the body runs at
    /// most once and NEVER after the caller returned `fallback` (an abandoned body is dropped with the box, unexecuted).
    static func read<T>(fallback: @autoclosure () -> T, _ body: @escaping () -> T) -> T {
        if Thread.isMainThread { return body() }
        let call = Call<T>()
        call.body = body
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.main.async {
            call.lock.lock(); let claimed = call.body; call.body = nil; call.lock.unlock()
            guard let claimed else { return }                          // abandoned before it started: never run
            let value = claimed()
            call.lock.lock(); call.result = value; call.lock.unlock()
            done.signal()
        }
        if done.wait(timeout: .now() + readTimeout) == .timedOut {
            call.lock.lock(); let notStarted = call.body != nil; call.body = nil; call.lock.unlock()
            if notStarted { return fallback() }
            done.wait()                                                // it is running on the main thread: it will finish
        }
        call.lock.lock(); defer { call.lock.unlock() }
        return call.result!
    }
}

/// An identity READ has four outcomes and they are never conflated: present (a valid P-256 key), absent (the identity is lost), invalid (permanently unusable) and unavailable
/// (the store could not answer NOW: transient). Only absent and invalid are permanent.
enum IdentityRead {
    case present(Data)
    case absent
    case invalid(String)
    case unavailable
}

extension MacIdentity {
    /// The identity as the TLS layer reads it. `.unavailable` (Keychain locked, Secure Enclave busy) is retryable; `.lost`, `.unreadable` and `.conflict` are not.
    func tlsIdentityRead() -> IdentityRead {
        switch status {
        case .available:
            guard let encoded = publicKey, let key = TlsPublicKey.validatedX963(base64: encoded) else { return .invalid("the public key is not a valid P-256 point") }
            return .present(key)
        case .unavailable: return .unavailable
        case .lost: return .absent
        case .unreadable: return .invalid("unreadable")
        case .conflict: return .invalid("conflict")
        }
    }
}

enum TlsIdentityState: Equatable { case active, rotating, unavailable, recoveryRequired }

struct TlsIdentitySnapshot: Equatable {
    let state: TlsIdentityState
    let epoch: UInt64
}

/// What the registry and the signer ask: whether this identity may authorize something now, and with which key.
enum TlsIdentityAuthorization: Equatable {
    case active(key: Data, epoch: UInt64)
    case rotating, unavailable, recoveryRequired
}

/// The durable "a rotation is in progress" marker, with its states kept apart (C2.7, K15): `none` (no rotation is in progress), `inProgress` (the key being replaced, nil when the
/// device had none) and `unreadable` (the store failed or holds something that is not a marker). Unreadable is NEVER read as "none" or as "a different key".
/// `unavailable` is a TEMPORARY failure to read the store (Keychain locked or busy): retryable, decides nothing. `unreadable` is persisted content that is not a marker: fail-closed.
enum TlsRotationMarkerState { case none, inProgress(old: Data?), unreadable, unavailable }

protocol TlsRotationStore: AnyObject {
    func markerState() -> TlsRotationMarkerState
    func markRotating(oldPublicKey: Data?) -> Bool
    func clearMarker() -> Bool
}

/// The marker as a Keychain item: a write succeeds only when the Keychain reports it stored (unlike `UserDefaults.synchronize()`, whose result is no proof of durability).
/// "Cleared" is a tombstone (`{"v":1,"state":"idle"}`) because the Keychain seam has no delete; a missing item is "none" (first run).
final class KeychainRotationStore: TlsRotationStore {
    private let keychain: KeychainItemAccess
    private let service: String
    private let account = "identity-rotation-v1"
    private struct Stored: Codable { let v: Int; let state: String; let old: String? }

    init(service: String = "dev.bridgey.mac.identity.rotation", keychain: KeychainItemAccess = SystemKeychainItem()) { self.service = service; self.keychain = keychain }

    func markerState() -> TlsRotationMarkerState {
        switch keychain.read(service: service, account: account) {
        case .notFound: return .none
        case .failure: return .unavailable                       // an access failure says nothing about the content (F1)
        case let .found(data):
            guard let stored = try? JSONDecoder().decode(Stored.self, from: data), stored.v == 1 else { return .unreadable }
            switch stored.state {
            case "idle": return .none
            case "rotating":
                guard let old = stored.old else { return .inProgress(old: nil) }
                guard let bytes = Data(base64Encoded: old), !bytes.isEmpty else { return .unreadable }
                return .inProgress(old: bytes)
            default: return .unreadable
            }
        }
    }
    func markRotating(oldPublicKey: Data?) -> Bool { write(Stored(v: 1, state: "rotating", old: oldPublicKey?.base64EncodedString())) }
    func clearMarker() -> Bool { write(Stored(v: 1, state: "idle", old: nil)) }
    private func write(_ stored: Stored) -> Bool {
        guard let data = try? JSONEncoder().encode(stored) else { return false }
        return keychain.write(service: service, account: account, data: data)
    }
}

/// A new identity is not proven by "a key exists and it differs": it must sign a fresh random challenge and the signature must verify under the public key that is about to be
/// published.
enum IdentityProof {
    /// `unavailable`: the signer could not run now (locked, busy, needs the user): retryable. `failed`: it ran and the signature does not verify, or the key is unusable.
    enum Outcome: Equatable { case proven, unavailable, failed }

    static func check(publicKey: Data, sign: (Data) -> IdentitySignOutcome) -> Outcome {
        let challenge = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
        switch sign(challenge) {
        case .signed(let der):
            guard let key = try? P256.Signing.PublicKey(x963Representation: publicKey),
                  let signature = try? P256.Signing.ECDSASignature(derRepresentation: der), key.isValidSignature(signature, for: challenge) else { return .failed }
            return .proven
        case .userInteractionRequired, .temporarilyUnavailable: return .unavailable
        case .permanentFailure: return .failed
        }
    }
    static func roundTrip(publicKey: Data, sign: (Data) -> IdentitySignOutcome) -> Bool { check(publicKey: publicKey, sign: sign) == .proven }
}

final class TlsIdentityLifecycle {
    enum Result: Equatable { case completed, alreadyRotating, notStarted, failed }

    private struct Cell { let snapshot: TlsIdentitySnapshot; let key: Data? }

    private let read: () -> IdentityRead
    private let store: TlsRotationStore?
    /// The proof that a key found after an interrupted rotation really works. Without it an interrupted rotation can never resolve to ACTIVE (F6).
    private let prove: ((Data) -> IdentityProof.Outcome)?
    private var cell: Cell

    /// `read` is one read of this device's identity NOW. It is called at construction and from `refresh`, never from the use gate.
    init(read: @escaping () -> IdentityRead, store: TlsRotationStore?, prove: ((Data) -> IdentityProof.Outcome)? = nil) {
        self.read = read; self.store = store; self.prove = prove
        cell = Cell(snapshot: TlsIdentitySnapshot(state: .recoveryRequired, epoch: 1), key: nil)
        cell = resolve(read(), epoch: 1)
    }

    /// The state after a read, when nothing is being rotated. A marker means an interrupted rotation: resolved only when the evidence is unambiguous.
    private func resolve(_ r: IdentityRead, epoch: UInt64) -> Cell {
        let marker = store?.markerState() ?? .none
        switch r {
        case .present(let key):
            switch marker {
            case .none: return Cell(snapshot: .init(state: .active, epoch: epoch), key: key)
            case .unreadable: return Cell(snapshot: .init(state: .recoveryRequired, epoch: epoch), key: nil)        // corrupt content: ambiguous, never inferred
            case .unavailable: return Cell(snapshot: .init(state: .unavailable, epoch: epoch), key: nil)             // the store could not be read now: retry, decide nothing
            case .inProgress(let old):
                // An interrupted or unconfirmed rotation. A different key is only a candidate: it becomes ACTIVE after a fresh signing proof, and the marker is cleared only after that.
                guard old == nil || key != old, let prove else { return Cell(snapshot: .init(state: .recoveryRequired, epoch: epoch), key: nil) }
                switch prove(key) {
                case .failed: return Cell(snapshot: .init(state: .recoveryRequired, epoch: epoch), key: nil)
                case .unavailable: return Cell(snapshot: .init(state: .unavailable, epoch: epoch), key: nil)
                case .proven:
                    if store?.clearMarker() == true { return Cell(snapshot: .init(state: .active, epoch: epoch), key: key) }
                    return Cell(snapshot: .init(state: .unavailable, epoch: epoch), key: nil)                       // proven, but the marker could not be cleared: retry (the proof repeats)
                }
            }
        case .unavailable: return Cell(snapshot: .init(state: .unavailable, epoch: epoch), key: nil)        // retryable: nothing is decided
        case .absent, .invalid: return Cell(snapshot: .init(state: .recoveryRequired, epoch: epoch), key: nil)
        }
    }

    func snapshot() -> TlsIdentitySnapshot { MainThreadConfinement.read(fallback: TlsIdentitySnapshot(state: .unavailable, epoch: 0)) { [self] in cell.snapshot } }

    func authorization() -> TlsIdentityAuthorization {
        MainThreadConfinement.read(fallback: .unavailable) { [self] in
            switch cell.snapshot.state {
            case .active: return .active(key: cell.key!, epoch: cell.snapshot.epoch)
            case .rotating: return .rotating
            case .unavailable: return .unavailable
            case .recoveryRequired: return .recoveryRequired
            }
        }
    }

    /// The cached public key while ACTIVE, else nil. No Keychain access.
    func liveKeyIfActive() -> Data? { if case .active(let key, _) = authorization() { return key }; return nil }

    /// Re-reads the identity. UNAVAILABLE is retried (a successful read makes it ACTIVE, a permanent one RECOVERY_REQUIRED); an ACTIVE identity stays ACTIVE through a failed read,
    /// and a key that changed behind the lifecycle's back (not through `rotate`) ends it in RECOVERY_REQUIRED. Never runs during a rotation.
    @discardableResult
    func refresh() -> TlsIdentityState {
        MainThreadConfinement.read(fallback: .unavailable) { [self] in
            // The whole refresh is ONE main-thread turn, like `rotate`: a rotation cannot run between the read and its use (no stale read, C2.9 N3). Under ROTATING or
            // RECOVERY_REQUIRED nothing is read at all: only an explicit rotation leaves them.
            let c = cell
            if c.snapshot.state == .rotating || c.snapshot.state == .recoveryRequired { return c.snapshot.state }
            let fresh = read()
            switch c.snapshot.state {
            case .rotating, .recoveryRequired: break
            case .active:
                switch fresh {
                case .present(let key): if key != c.key { cell = Cell(snapshot: .init(state: .recoveryRequired, epoch: c.snapshot.epoch + 1), key: nil) }
                case .unavailable: break
                default: cell = Cell(snapshot: .init(state: .recoveryRequired, epoch: c.snapshot.epoch + 1), key: nil)
                }
            case .unavailable: cell = resolve(fresh, epoch: c.snapshot.epoch + 1)
            }
            return cell.snapshot.state
        }
    }

    /// The whole rotation. `abortSessions` ends every TLS handshake and session (it runs right after the state flipped, so nothing new can start). `replace` performs the
    /// replacement and returns the READ of the new identity; nothing is published before it is verified. `publish` runs inside the commit with the verified new key. Any
    /// failure ends in RECOVERY_REQUIRED, never back in ACTIVE. A second request (even from inside `replace`) returns `.alreadyRotating` and calls nothing.
    func rotate(abortSessions: @escaping () -> Void, replace: @escaping () -> IdentityRead, prove: @escaping (Data) -> Bool, publish: @escaping (Data) -> Void = { _ in }) -> Result {
        MainThreadConfinement.read(fallback: .notStarted) { [self] in
            let c = cell
            if c.snapshot.state == .rotating { return .alreadyRotating }
            let oldKey = c.key
            if let store, !store.markRotating(oldPublicKey: oldKey) { return .notStarted }          // the intent could not be recorded: nothing changed
            cell = Cell(snapshot: .init(state: .rotating, epoch: c.snapshot.epoch + 1), key: nil)
            abortSessions()
            guard case .present(let newKey) = replace(), oldKey == nil || newKey != oldKey, prove(newKey) else { fail(); return .failed }   // the old key may be gone, the new one is not proven (a signing round-trip)
            if let store, !store.clearMarker() { fail(); return .failed }                           // the marker stays: a restart resolves it (the key differs from the recorded one)
            publish(newKey)
            cell = Cell(snapshot: .init(state: .active, epoch: cell.snapshot.epoch + 1), key: newKey)
            return .completed
        }
    }

    private func fail() { cell = Cell(snapshot: .init(state: .recoveryRequired, epoch: cell.snapshot.epoch + 1), key: nil) }
}
