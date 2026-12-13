import Foundation

// interfaces.md section 5: failure classes and the reconnect decision. A bad signature never creates a permanent state;
// a permanent state follows only from facts the device itself holds.

public enum TransientReason: Equatable {
    case network, acceptorClosedSilently, acceptorBudget, keyTemporarilyUnavailable
    /// The pin or revocation store could not answer now (CR-2). Fail closed, but retry later: it is not a fact about the peer. Never counts as a key failure.
    case storeUnavailable
}
public enum PermanentReason: Equatable { case noPin, forgotten, revocationPending }

public enum TlsAuthFailure: Equatable {
    case transient(TransientReason)
    /// A wrong signature, a protocol violation or no pin match at one address: block that address:port only.
    case endpointRefused(Endpoint)
    /// USER_INTERACTION_REQUIRED: nothing to retry until the key state changes.
    case keyNeedsUserInteraction
    case keyFailed(PermanentKeyReason)
    case permanent(PermanentReason)
}

public enum ReconnectDecision: Equatable {
    case retry(after: TimeInterval)
    case stop
    case tryOtherEndpoint
    case waitForKeyStateChange
}

public protocol JitterSource { func nextUnit() -> Double }   // a value in 0...1

public protocol ReconnectPlanner {
    func next(after failure: TlsAuthFailure, attempt: Int) -> ReconnectDecision
    /// Resets the key failure counter ONLY here: never on TCP connect, never on a transient failure.
    func authenticated(peer: String)
    /// Unlock, key reload, user action: re-arms a planner that stopped because of the key.
    func keyStateChanged()
}

public final class DefaultReconnectPlanner: ReconnectPlanner {
    private let clock: MonotonicClock
    private let jitter: JitterSource
    private let limits: TlsAuthLimits
    private let lock = NSLock()
    private enum KeyBlock { case none, waitForKeyState, stopped }
    private var consecutiveKeyFailures = 0
    /// The planner, not its callers, remembers that the key is blocked: results of attempts that were already in flight arrive late and must not resume retries.
    private var keyBlock = KeyBlock.none
    private var blocked: [Endpoint: TimeInterval] = [:]

    public init(clock: MonotonicClock, jitter: JitterSource, limits: TlsAuthLimits = TlsAuthLimits()) { self.clock = clock; self.jitter = jitter; self.limits = limits }

    public func next(after failure: TlsAuthFailure, attempt: Int) -> ReconnectDecision {
        lock.lock(); defer { lock.unlock() }
        switch failure {
        case .permanent: return .stop
        case .keyNeedsUserInteraction: keyBlock = .waitForKeyState; return .waitForKeyStateChange
        case .keyFailed: keyBlock = .stopped; return .stop
        case .endpointRefused(let endpoint):
            blocked[endpoint] = clock.now() + limits.endpointBlockDuration
            return .tryOtherEndpoint
        case .transient(let reason):
            if reason == .keyTemporarilyUnavailable {
                switch keyBlock {
                case .waitForKeyState: return .waitForKeyStateChange        // a late result of an attempt that started before the block
                case .stopped: return .stop
                case .none: break
                }
                consecutiveKeyFailures += 1
                if consecutiveKeyFailures >= limits.maxConsecutiveKeyFailures { keyBlock = .stopped; return .stop }   // no unbounded signing requests
            }
            let bounded = max(0, min(attempt, 30))
            let base = min(Double(1 << bounded), 30)                       // the existing min(2^n, 30) s
            let unit = max(0, min(1, jitter.nextUnit()))
            return .retry(after: base + base * 0.25 * unit)
        }
    }

    /// A successful tls.auth proves the key works. Duplicate calls change nothing.
    public func authenticated(peer: String) { lock.lock(); consecutiveKeyFailures = 0; keyBlock = .none; lock.unlock() }
    /// Idempotent: any number of duplicate notifications re-arm the planner exactly once.
    public func keyStateChanged() { lock.lock(); consecutiveKeyFailures = 0; keyBlock = .none; lock.unlock() }

    public func isBlocked(_ endpoint: Endpoint) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let until = blocked[endpoint] else { return false }
        if clock.now() >= until { blocked[endpoint] = nil; return false }
        return true
    }
}
