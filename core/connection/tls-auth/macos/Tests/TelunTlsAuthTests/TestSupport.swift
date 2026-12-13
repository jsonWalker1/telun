import CryptoKit
import Foundation
@testable import TelunTlsAuth

// Deterministic test doubles: no network, no real timers, no hardware keys.

final class FakeClock: MonotonicClock {
    var current: TimeInterval = 1000
    func now() -> TimeInterval { current }
    func advance(_ seconds: TimeInterval) { current += seconds }
}

final class FakeTimerHandle: TimerHandle {
    var cancelled = false
    func cancel() { cancelled = true }
}

/// Timers fire only when the test advances time; they never use a thread or the wall clock.
final class FakeTimers: TimerPort {
    private let clock: FakeClock
    private var pending: [(due: TimeInterval, handle: FakeTimerHandle, fire: () -> Void)] = []
    init(clock: FakeClock) { self.clock = clock }
    func schedule(after: TimeInterval, _ fire: @escaping () -> Void) -> TimerHandle {
        let handle = FakeTimerHandle()
        pending.append((clock.now() + after, handle, fire))
        return handle
    }
    var count: Int { pending.filter { !$0.handle.cancelled }.count }
    /// Advances the clock and fires every timer that is due, in order.
    func advance(_ seconds: TimeInterval) {
        clock.advance(seconds)
        while let i = pending.indices.filter({ pending[$0].due <= clock.now() && !pending[$0].handle.cancelled }).min(by: { pending[$0].due < pending[$1].due }) {
            let timer = pending.remove(at: i)
            timer.fire()
        }
    }
}

/// One end of an in-memory byte pipe. `deliver` is explicit so a test controls ordering and pipelining.
final class FakeStream: ByteStream {
    var onBytes: ((Data) -> Void)?
    var onClosed: (() -> Void)?
    private(set) var written: [Data] = []
    private(set) var closed = false
    weak var peer: FakeStream?
    func write(_ bytes: Data) { written.append(bytes); peer?.receive(bytes) }
    func close() { if closed { return }; closed = true; peer?.remoteClosed() }
    func receive(_ bytes: Data) { if !closed { onBytes?(bytes) } }
    func remoteClosed() { if !closed { onClosed?() } }
    static func pair() -> (FakeStream, FakeStream) {
        let a = FakeStream(), b = FakeStream()
        a.peer = b; b.peer = a
        return (a, b)
    }
}

/// A signer with a real P-256 key and a scripted outcome; counts calls and records the interaction mode.
final class TestSigner: IdentitySigner {
    let key = P256.Signing.PrivateKey()
    var publicKey: Data { key.publicKey.x963Representation }
    var outcome: SignOutcome?
    private(set) var calls = 0
    private(set) var interactions: [SignInteraction] = []
    func sign(_ message: Data, interaction: SignInteraction) -> SignOutcome {
        calls += 1; interactions.append(interaction)
        if let outcome { return outcome }
        return .signed(der: try! key.signature(for: message).derRepresentation)
    }
}

final class TestPins: PinDirectory {
    var peers: [String: PinnedPeer] = [:]
    /// The store cannot answer now (CR-2): `lookup` says unavailable, as a production adapter does.
    var unavailable = false
    func pinnedPeer(deviceID: String) -> PinnedPeer? { peers[deviceID] }
    func lookup(deviceID: String) -> PinLookup { unavailable ? .unavailable : (peers[deviceID].map(PinLookup.pinned) ?? .absent) }
}

final class TestRevocations: RevocationView {
    var pending: Set<String> = []
    var unavailable = false
    func isRevocationPending(_ deviceID: String) -> Bool { pending.contains(deviceID) }
    func status(_ deviceID: String) -> RevocationStatus { unavailable ? .unavailable : (pending.contains(deviceID) ? .pending : .clear) }
}

/// A scenario: one acceptor device and one dialer device that have pinned each other.
final class Pair {
    let clock = FakeClock()
    let limits: TlsAuthLimits
    let acceptorSigner = TestSigner(), dialerSigner = TestSigner()
    let acceptorPins = TestPins(), dialerPins = TestPins()
    let acceptorRevocations = TestRevocations(), dialerRevocations = TestRevocations()
    let acceptorID = "mac-0001", dialerID = "phone-0001"
    let known: KnownSources
    let budget: SigningBudget
    let admission: ListenerAdmission
    let address = RemoteAddress.ipv4([192, 168, 0, 72])
    let exporter = Data((0..<32).map { UInt8($0) })
    let acceptorLeaf = P256.Signing.PrivateKey().publicKey.x963Representation
    let dialerLeaf = P256.Signing.PrivateKey().publicKey.x963Representation

    init(limits: TlsAuthLimits = TlsAuthLimits()) {
        self.limits = limits
        known = KnownSources(limits: limits, clock: clock)
        budget = SigningBudget(limits: limits, clock: clock, known: known)
        admission = ListenerAdmission(limits: limits, clock: clock, known: known)
        acceptorPins.peers[dialerID] = PinnedPeer(deviceID: dialerID, identityKey: dialerSigner.publicKey)
        dialerPins.peers[acceptorID] = PinnedPeer(deviceID: acceptorID, identityKey: acceptorSigner.publicKey)
    }

    var acceptorEnvironment: TlsAuthEnvironment {
        TlsAuthEnvironment(ownDeviceID: acceptorID, ownIdentityKey: acceptorSigner.publicKey, pins: acceptorPins,
                           revocations: acceptorRevocations, budget: budget, limits: limits, clock: clock)
    }
    var dialerEnvironment: TlsAuthEnvironment {
        TlsAuthEnvironment(ownDeviceID: dialerID, ownIdentityKey: dialerSigner.publicKey, pins: dialerPins,
                           revocations: dialerRevocations, budget: SigningBudget(limits: limits, clock: clock, known: KnownSources(limits: limits, clock: clock)),
                           limits: limits, clock: clock)
    }
    /// The TLS facts as seen by the acceptor and by the dialer for one connection.
    func acceptorFacts(port: UInt16 = 50001) -> TlsFacts {
        TlsFacts(exporter: exporter, ownLeafPublicKey: acceptorLeaf, peerLeafPublicKey: dialerLeaf, remote: Endpoint(address: address, port: port))
    }
    func dialerFacts(port: UInt16 = 42900) -> TlsFacts {
        TlsFacts(exporter: exporter, ownLeafPublicKey: dialerLeaf, peerLeafPublicKey: acceptorLeaf, remote: Endpoint(address: RemoteAddress.ipv4([192, 168, 0, 221]), port: port))
    }
}

func hello(version: UInt8 = 1, dialer: String, acceptor: String) -> Data {
    TlsAuthCodec.encode(.hello(Hello(version: version, dialerID: dialer, acceptorID: acceptor)))
}

func actionsContain(_ actions: [MachineAction], _ predicate: (MachineAction) -> Bool) -> Bool { actions.contains(where: predicate) }

/// Locates a file of the repository from this source file.
func repositoryFile(_ relative: String, file: String = #filePath) -> URL {
    var url = URL(fileURLWithPath: file)
    while url.path != "/" {
        url.deleteLastPathComponent()
        let candidate = url.appendingPathComponent(relative)
        if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
    }
    fatalError("repository file not found: \(relative)")
}
