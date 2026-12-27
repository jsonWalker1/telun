import Foundation

// interfaces.md section 4.4. Charge on signature, release on success; the known-sources set lives in memory only and is empty after a restart.

/// Addresses that completed tls.auth in this run. An address is never an identity and never carries an unlimited privilege.
/// There is deliberately no way to load or save this set.
public final class KnownSources {
    private let limits: TlsAuthLimits
    private let clock: MonotonicClock
    private let lock = NSLock()
    private var seen: [RemoteAddress: TimeInterval] = [:]

    public init(limits: TlsAuthLimits, clock: MonotonicClock) { self.limits = limits; self.clock = clock }

    public func markAuthenticated(_ address: RemoteAddress) {
        lock.lock(); defer { lock.unlock() }
        seen[address] = clock.now()
    }

    public func isKnown(_ address: RemoteAddress) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let at = seen[address] else { return false }
        if clock.now() - at > limits.knownSourceTTL { seen[address] = nil; return false }
        return true
    }
}

/// A charge taken when the acceptor decides to sign. Settled as authenticated it is released and the address becomes known;
/// in every other outcome (including being dropped) the charge stays until the window expires.
public final class SigningPermit {
    private let budget: SigningBudget
    private let id: UInt64
    private let address: RemoteAddress
    private let lock = NSLock()
    private var settled = false

    fileprivate init(budget: SigningBudget, id: UInt64, address: RemoteAddress) { self.budget = budget; self.id = id; self.address = address }

    public func settle(authenticated: Bool) {
        lock.lock(); let first = !settled; settled = true; lock.unlock()
        guard first, authenticated else { return }
        budget.release(id)
        budget.known.markAuthenticated(address)
    }
}

public final class SigningBudget {
    fileprivate struct Charge { let id: UInt64; let key: SourceKey; let at: TimeInterval }
    private let limits: TlsAuthLimits
    private let clock: MonotonicClock
    fileprivate let known: KnownSources
    private let lock = NSLock()
    private var charges: [Charge] = []
    private var nextID: UInt64 = 0

    public init(limits: TlsAuthLimits, clock: MonotonicClock, known: KnownSources) { self.limits = limits; self.clock = clock; self.known = known }

    /// nil = refused (the acceptor then closes silently without signing).
    public func reserve(_ address: RemoteAddress) -> SigningPermit? {
        let isKnown = known.isKnown(address)
        let key = SourceKey.make(address, known: known)
        lock.lock(); defer { lock.unlock() }
        let now = clock.now()
        charges.removeAll { now - $0.at >= limits.window }
        let perSource = isKnown ? limits.knownPerSource : limits.unknownPerSource
        // Unknown sources may use only the general part of the global pool; the reserved part is for sources that authenticated in this run.
        let globalCap = isKnown ? limits.globalSignatures : limits.globalSignatures - limits.reservedForKnown
        if charges.filter({ $0.key == key }).count >= perSource || charges.count >= globalCap { return nil }
        nextID += 1
        charges.append(Charge(id: nextID, key: key, at: now))
        return SigningPermit(budget: self, id: nextID, address: address)
    }

    fileprivate func release(_ id: UInt64) {
        lock.lock(); defer { lock.unlock() }
        charges.removeAll { $0.id == id }
    }
}

public enum AdmissionRefusal: Equatable { case rate, pendingPerSource, pendingTotal }

public final class AdmissionTicket: Equatable {
    private let admission: ListenerAdmission
    fileprivate let key: SourceKey
    private let lock = NSLock()
    private var released = false
    fileprivate init(admission: ListenerAdmission, key: SourceKey) { self.admission = admission; self.key = key }
    public static func == (a: AdmissionTicket, b: AdmissionTicket) -> Bool { a === b }

    /// Idempotent. Call when the connection has resolved (authenticated, refused or closed).
    public func release() {
        lock.lock(); let first = !released; released = true; lock.unlock()
        if first { admission.release(key) }
    }
}

public enum AdmissionDecision: Equatable {
    case admit(AdmissionTicket)
    case refuseBeforeTLS(AdmissionRefusal)
}

/// Decided by the adapter on the TCP connection BEFORE any TLS work (P9 round 3). A known source gets a higher but finite limit.
public final class ListenerAdmission {
    private let limits: TlsAuthLimits
    private let clock: MonotonicClock
    private let known: KnownSources
    private let lock = NSLock()
    private var recent: [SourceKey: [TimeInterval]] = [:]
    private var pendingBySource: [SourceKey: Int] = [:]
    private var pendingTotal = 0

    public init(limits: TlsAuthLimits, clock: MonotonicClock, known: KnownSources) { self.limits = limits; self.clock = clock; self.known = known }

    public func admit(_ address: RemoteAddress) -> AdmissionDecision {
        let isKnown = known.isKnown(address)
        let key = SourceKey.make(address, known: known)
        lock.lock(); defer { lock.unlock() }
        let now = clock.now()
        recent[key] = (recent[key] ?? []).filter { now - $0 < limits.window }
        pruneIdle(now)
        // Review L-1: the last reservedPendingForKnown slots are for sources that authenticated before, so a flood of unknown
        // sources (8 addresses x 8 pending, held to the 15 s deadline) cannot keep the paired device out.
        let totalCap = isKnown ? limits.maxPending : limits.maxPending - limits.reservedPendingForKnown
        if pendingTotal >= totalCap { return .refuseBeforeTLS(.pendingTotal) }
        if (pendingBySource[key] ?? 0) >= limits.maxPendingPerSource { return .refuseBeforeTLS(.pendingPerSource) }
        let rateLimit = isKnown ? limits.admissionPerKnownSource : limits.admissionPerUnknownSource
        if (recent[key] ?? []).count >= rateLimit { return .refuseBeforeTLS(.rate) }
        recent[key, default: []].append(now)
        pendingBySource[key, default: 0] += 1
        pendingTotal += 1
        return .admit(AdmissionTicket(admission: self, key: key))
    }

    fileprivate func release(_ key: SourceKey) {
        lock.lock(); defer { lock.unlock() }
        if let n = pendingBySource[key] { pendingBySource[key] = n > 1 ? n - 1 : nil }   // review L-2: no empty entries
        if pendingTotal > 0 { pendingTotal -= 1 }
    }

    /// Review L-2: sources seen once are forgotten when their window passed (a key per new address used to stay for the run).
    private func pruneIdle(_ now: TimeInterval) {
        guard recent.count > Self.pruneAbove else { return }
        recent = recent.filter { key, times in (pendingBySource[key] ?? 0) > 0 || times.contains { now - $0 < limits.window } }
    }

    /// The number of sources remembered now (tests).
    var rememberedSources: Int { lock.lock(); defer { lock.unlock() }; return recent.count }

    private static let pruneAbove = 256
}
