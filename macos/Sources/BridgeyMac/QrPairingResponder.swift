import CryptoKit
import Foundation

// QR PAIRING V1 PHASE 2 - the Mac side (responder) of docs/QR_PAIRING_V1.md §6.0-§6.4 as a state
// machine without transport or UI. PairingCoordinator owns the single instance: it starts offers on a
// local user action, hands it the strictly decoded qrpair.* messages of incoming sessions, performs the
// replies (send, reject + close) and the one pin write at PAIRED. All cryptography is the phase 1 core
// (QrPairingV1); nothing here derives anything of its own.

/// The mode of an offer, chosen by the local user before the offer exists (§6.0). A remote peer can
/// never create, select or change it: it never travels on the wire (R2).
enum QrPairingMode: Equatable {
    case new
    /// The pin the user chose ("Re-pair <device>…"), with its stored name and its key at that moment.
    case repair(target: String, storedName: String, pinnedKey: String)
}

/// A pinned device as the responder sees it (looked up by UUID value, §4.3).
struct QrPinnedDevice: Equatable {
    let deviceID: String
    let name: String
    let identityKey: String
}

/// The one pin write at PAIRED (§6.4, §7.2): `expected` was fixed after M4.
struct QrPinWrite: Equatable {
    let deviceID: String
    let expected: PinExpectation
    let identityKey: String
    let name: String
    /// The authenticated platform of the verified M4 (E5), stored with the pin.
    let verifiedPlatform: String
    let sessionID: String
    let sessionKey: Data
}

/// Names from ID_M / ID_P are shown only for a new pairing (R7); before display they lose control,
/// format and bidirectional characters and are limited in length (N11).
enum QrPairingNames {
    static func display(_ name: String, limit: Int = 40) -> String {
        let cleaned = String(String.UnicodeScalarView(name.unicodeScalars.filter { scalar in
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator: return false
            default: return true
            }
        })).trimmingCharacters(in: .whitespacesAndNewlines)
        let limited = cleaned.count > limit ? String(cleaned.prefix(limit - 1)) + "…" : cleaned
        return limited.isEmpty ? "Android phone" : limited
    }
}

final class QrPairingResponder {
    typealias Q = QrPairingV1

    /// What the Mac window shows (§10.3, §10.4).
    enum Phase: Equatable {
        case idle
        case showing(uri: String, expiresAt: TimeInterval)
        /// LOCKED: a phone proved the code; waiting for its authentication (M4).
        case connecting
        case confirm(Prompt)
        /// Accepted (M5 sent); waiting for the phone's M6 (it may be asking its user to confirm).
        case finishing
        case paired(name: String)
        case ended(Outcome)
    }

    struct Prompt: Equatable {
        enum Kind: Equatable {
            /// A device without a pin here.
            case newPairing
            /// Mode `new`, already pinned with the same key (R5): nothing is replaced.
            case refreshExisting
            /// Mode `repair`, the target with the same key (R5).
            case refreshRepair
            /// Mode `repair`, the target with another key: replaced, settings reset (D6).
            case replace
        }
        let kind: Kind
        /// The stored name for a pinned device (R7), the sanitized peer name otherwise (N11).
        let name: String
        let checkCode: UInt32
    }

    enum Outcome: Equatable {
        case expired
        case cancelled
        case sleep
        case screenLocked
        case tooManyAttempts
        case identityChanged
        case targetForgotten
        case declined
        /// The phone closed the connection or an error ended the handshake.
        case failed
        case timedOut
        /// Mode `new` met a pinned device with another key (R3). `repairable`: E5.
        case alreadyPaired(name: String, repairable: Bool)
        /// A repair offer was scanned by another phone (R4).
        case otherPhone(targetName: String)
        case saveFailed
    }

    enum Invalidation: Equatable {
        case cancelled, sleep, screenLocked, identityChanged, targetForgotten
    }

    /// What the coordinator does with the session that sent a message.
    enum Reply: Equatable {
        case send([QrPairingMessage])
        /// `qrpair.reject` (if any), then close the connection (§6.3, every reject closes).
        case close(QrPairingMessage.RejectReason?)
        /// Verified M6: write the pin in one step (§7.2), then call `pinWritten(_:)`.
        case write(QrPinWrite)
    }

    private struct Offer {
        let mode: QrPairingMode
        let pid: Data
        let early: Q.EarlySecret
        /// `ps` itself, for pair-v1 over TLS (its keys come from HKDF over ps, pairing-tls.md §3). Memory only, gone with the offer.
        let secret: Data
        let macFingerprint: Data
        let macID: Data
        let createdAt: TimeInterval
        var badBinders = 0
    }

    /// The handshake of the session that locked the offer.
    private struct Handshake {
        enum State { case awaitPhoneAuth, awaitUser, awaitDone }
        let token: ObjectIdentifier
        let hsid: String
        var state: State
        var deadline: TimeInterval
        let context: Data
        let t1: Data
        let t2: Data
        let t3: Data
        let keys: Q.Handshake
        var t4 = Data()
        var th4 = Data()
        var write: QrPinWrite?
    }

    static let offerLifetime: TimeInterval = 120
    static let stepTimeout: TimeInterval = 15
    static let userTimeout: TimeInterval = 120
    static let doneTimeout: TimeInterval = 130
    static let maxBadBinders = 5

    private(set) var phase: Phase = .idle
    private var offer: Offer?
    private var handshake: Handshake?

    private let localDeviceID: String
    private let localName: () -> String
    private let identityKey: () -> Data?
    private let sign: (Data) -> Data?
    private let pinnedDevice: (String) -> QrPinnedDevice?
    private let isRepairable: (String) -> Bool
    private let now: () -> TimeInterval
    private let random: (Int) -> Data?
    /// The Mac's ephemeral ECDH key for one handshake. Production: a fresh key. A test may supply a fixed one.
    private let ephemeralKey: () -> P256.KeyAgreement.PrivateKey

    /// `pinnedDevice` looks a deviceId up by UUID value (§4.3). `now` must count system sleep (N9).
    init(localDeviceID: String, localName: @escaping () -> String, identityKey: @escaping () -> Data?,
         sign: @escaping (Data) -> Data?, pinnedDevice: @escaping (String) -> QrPinnedDevice?,
         isRepairable: @escaping (String) -> Bool,
         now: @escaping () -> TimeInterval = QrPairingResponder.continuousNow,
         random: @escaping (Int) -> Data? = QrPairingResponder.secureRandom,
         ephemeralKey: @escaping () -> P256.KeyAgreement.PrivateKey = { P256.KeyAgreement.PrivateKey() }) {
        self.localDeviceID = localDeviceID
        self.localName = localName
        self.identityKey = identityKey
        self.sign = sign
        self.pinnedDevice = pinnedDevice
        self.isRepairable = isRepairable
        self.now = now
        self.random = random
        self.ephemeralKey = ephemeralKey
    }

    /// Seconds on a clock that keeps counting while the Mac sleeps (CLOCK_MONOTONIC on Darwin is
    /// mach_continuous_time; §6.1 N9, OQ-14).
    static func continuousNow() -> TimeInterval { TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1e9 }

    static func secureRandom(_ count: Int) -> Data? {
        var bytes = [UInt8](repeating: 0, count: count)
        return SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess ? Data(bytes) : nil
    }

    var mode: QrPairingMode? { offer?.mode }

    /// The session (by identity) that locked the offer, if any.
    var lockedSession: ObjectIdentifier? { handshake?.token }

    /// The next moment `tick()` must run (offer expiry or the current step's timeout).
    var deadline: TimeInterval? {
        if let handshake { return handshake.deadline }
        if let tlsHandshake { return tlsHandshake.deadline }
        if let offer, case .showing = phase { return offer.createdAt + Self.offerLifetime }
        return nil
    }

    // MARK: - Local actions (the only way an offer or a mode comes into existence, R1/R2)

    /// "Pair New Phone…" / "Re-pair <device>…" / "New Code". Any previous offer and its session end
    /// first (the caller closes that session). Nil when this Mac's identity or the RNG is unavailable.
    @discardableResult
    func start(mode: QrPairingMode) -> String? {
        reset()
        guard let key = identityKey(), let pid = random(16), let secret = random(32),
              let macID = Q.uuidBytes(localDeviceID) else { return nil }
        let fingerprint = Data(SHA256.hash(data: key))
        let payload = Q.Payload(pid: pid, secret: secret, macID: macID, macFingerprint: fingerprint)
        let created = now()
        offer = Offer(mode: mode, pid: pid, early: Q.EarlySecret(pairingSecret: secret), secret: secret, macFingerprint: fingerprint,
                      macID: macID, createdAt: created)
        phase = .showing(uri: payload.uri, expiresAt: created + Self.offerLifetime)
        return payload.uri
    }

    /// What an invalidation leaves for the coordinator to do.
    struct Invalidated: Equatable {
        /// The reply for a locked QR v1 session: D4 says it gets `qrpair.reject` before the close.
        let reply: Reply?
        /// A locked pair-v1 connection: it gets `pair.reject` and closes; `rollback` is the pin written at Accept that the phone never
        /// confirmed, to remove again (PV1-1). Nil for Forget of the target: that Forget removes the pin itself.
        let tls: TlsEnded?
    }

    struct TlsEnded: Equatable {
        let token: ObjectIdentifier
        let reply: TlsReply
        let rollback: String?
    }

    /// Cancel, window closed, New Code, sleep, screen lock, identity change or Forget of the target (§6.1, R6).
    /// Nil when there was nothing to end.
    func invalidate(_ reason: Invalidation) -> Invalidated? {
        guard offer != nil || handshake != nil || tlsHandshake != nil else { return nil }
        let lockedReply: Reply? = handshake.map { _ in .close(reason == .cancelled ? .declined : .failed) }
        let tls = tlsHandshake.map {
            TlsEnded(token: $0.token, reply: .close(reason == .cancelled ? "declined" : "failed"),
                     rollback: reason == .targetForgotten ? nil : $0.pinWrittenID)
        }
        let outcome: Outcome
        switch reason {
        case .cancelled: outcome = .cancelled
        case .sleep: outcome = .sleep
        case .screenLocked: outcome = .screenLocked
        case .identityChanged: outcome = .identityChanged
        case .targetForgotten: outcome = .targetForgotten
        }
        end(outcome)
        return Invalidated(reply: lockedReply, tls: tls)
    }

    /// Forget of a device (R6): ends a repair offer for exactly that target.
    func deviceForgotten(_ deviceID: String) -> Invalidated? {
        guard case let .repair(target, _, _)? = offer?.mode, Self.sameUUID(target, deviceID) else { return nil }
        return invalidate(.targetForgotten)
    }

    /// Back to IDLE after the window showed a terminal phase.
    func reset() {
        offer = nil
        handshake = nil
        tlsHandshake = nil
        phase = .idle
    }

    // MARK: - Messages from a session

    /// M1 (§6.3). The caller already checked step 1 (incoming, mode `none`, no deviceId, no key) and
    /// decoded the line strictly (step 2).
    func receiveInit(_ message: QrPairingMessage, from token: ObjectIdentifier) -> Reply {
        guard case let .initiate(hsid, pid, phoneKey, phoneNonce, binder) = message else { return .close(.failed) }
        // Step 3: an offer exists and has not expired (sleep-aware clock).
        guard var current = offer, now() - current.createdAt <= Self.offerLifetime else {
            if offer != nil, handshake == nil { end(.expired) }
            return .close(.expiredOrUnknown)
        }
        // Step 4: pid in constant time, before any LOCKED check (N3).
        guard Q.pidEquals(pid, current.pid) else { return .close(.expiredOrUnknown) }
        // Step 5.
        guard handshake == nil, tlsHandshake == nil, case .showing = phase else { return .close(.busy) }
        // Step 6: point validation before the binder.
        guard Q.ephemeralKey(phoneKey) != nil else { return .close(.failed) }
        // Step 7: binder in constant time; five wrong ones invalidate the offer.
        let context = Q.context(pid: current.pid, macID: current.macID, macFingerprint: current.macFingerprint, handshakeID: hsid)
        guard Q.macEquals(current.early.binder(context: context, phoneEphemeralKey: phoneKey, phoneNonce: phoneNonce), binder) else {
            current.badBinders += 1
            offer = current
            if current.badBinders >= Self.maxBadBinders { end(.tooManyAttempts) }
            return .close(.failed)
        }
        // Step 8: LOCKED (the caller sets the session's mode to `qr` and cancels its generic timer).
        // Step 9: eM, nM, keys, M2 and M3.
        let macKey = ephemeralKey()
        guard let macNonce = random(32), let z = Q.sharedSecret(macKey, peer: phoneKey) else {
            end(.failed)
            return .close(.failed)
        }
        let macPublic = macKey.publicKey.x963Representation
        let t1 = Q.item(0x10, phoneKey) + Q.item(0x11, phoneNonce) + Q.item(0x12, binder)
        let t2 = Q.item(0x20, macPublic) + Q.item(0x21, macNonce)
        let keys = current.early.handshake(sharedSecret: z, th2: Q.transcriptHash(context, t1, t2))
        // R3-6: the identity used for M3 must still be the one the QR names.
        guard let ownKey = identityKey(), Data(SHA256.hash(data: ownKey)) == current.macFingerprint else {
            end(.identityChanged)
            return .close(.failed)
        }
        let name = Data(Self.utf8Prefix(localName(), maxBytes: 64).utf8)
        let idM = Q.item(0x30, Data(localDeviceID.utf8)) + Q.item(0x31, name.isEmpty ? Data("Mac".utf8) : name)
            + Q.item(0x32, ownKey)
        guard let signature = sign(Q.signatureInput(mac: true, transcriptHash: Q.transcriptHash(context, t1, t2, idM))) else {
            end(.identityChanged)
            return .close(.failed)
        }
        let sigM = Q.item(0x33, signature)
        let finM = Q.mac(keys.macToPhone.finishedKey, Q.transcriptHash(context, t1, t2, idM, sigM))
        let t3 = idM + sigM + Q.item(0x34, finM)
        guard let record = try? Q.OneShotSealer(keys: keys.macToPhone).seal(t3, aad: Q.macAuthAAD(pid: current.pid)) else {
            end(.failed)
            return .close(.failed)
        }
        offer = current
        handshake = Handshake(token: token, hsid: hsid, state: .awaitPhoneAuth, deadline: now() + Self.stepTimeout,
                              context: context, t1: t1, t2: t2, t3: t3, keys: keys)
        phase = .connecting
        return .send([.response(handshakeID: hsid, ephemeralKey: macPublic, nonce: macNonce),
                      .macAuth(handshakeID: hsid, record: record)])
    }

    /// M4, M6 and anything else on the locked session (§6.2).
    func receive(_ message: QrPairingMessage, from token: ObjectIdentifier) -> Reply {
        guard var current = handshake, current.token == token, message.handshakeID == current.hsid,
              let offer else { return failLocked(token) }
        switch (current.state, message) {
        case let (.awaitPhoneAuth, .phoneAuth(_, record)):
            guard let plaintext = Q.open(record, keys: current.keys.phoneToMac, aad: Q.phoneAuthAAD(pid: offer.pid)),
                  let auth = Q.parseAuthentication(plaintext, mac: false),
                  let phoneKey = Q.identityKey(auth.identityKey) else { return failLocked(token) }
            let sigP = auth.signatureItem
            let signed = Q.signatureInput(mac: false, transcriptHash: Q.transcriptHash(current.context, current.t1, current.t2,
                                                                                       current.t3, auth.identityItems))
            guard let signature = try? P256.Signing.ECDSASignature(derRepresentation: auth.signature),
                  phoneKey.isValidSignature(signature, for: signed),
                  Q.macEquals(Q.mac(current.keys.phoneToMac.finishedKey,
                                    Q.transcriptHash(current.context, current.t1, current.t2, current.t3, auth.identityItems, sigP)),
                              auth.finished) else { return failLocked(token) }
            // §6.4 step 1: not this Mac's own id (by UUID value). Lowercase and "android" are parser rules.
            guard !Self.sameUUID(auth.deviceID, localDeviceID) else { return failLocked(token) }
            let keyText = auth.identityKey.base64EncodedString()
            guard let decision = trustDecision(mode: offer.mode, deviceID: auth.deviceID, keyText: keyText, name: auth.name) else {
                return .close(.failed)
            }
            current.t4 = plaintext
            current.th4 = Q.transcriptHash(current.context, current.t1, current.t2, current.t3, plaintext)
            current.write = QrPinWrite(deviceID: decision.writeID, expected: decision.expected, identityKey: keyText,
                                       name: decision.name, verifiedPlatform: "android", sessionID: current.keys.sessionID(th4: current.th4),
                                       sessionKey: current.keys.sessionKey(th4: current.th4))
            current.state = .awaitUser
            current.deadline = now() + Self.userTimeout
            handshake = current
            phase = .confirm(Prompt(kind: decision.kind, name: decision.name, checkCode: current.keys.checkCode(th4: current.th4)))
            return .send([])
        case let (.awaitDone, .done(_, mac)):
            let doneM = current.keys.doneMac(th4: current.th4)
            let th5 = Q.transcriptHash(current.context, current.t1, current.t2, current.t3, current.t4, Q.item(0x50, doneM))
            guard Q.macEquals(current.keys.donePhone(th4: current.th4, th5: th5), mac), let write = current.write else {
                return failLocked(token)
            }
            return .write(write)
        default:
            // QR_AWAIT_USER accepts nothing; any other message, duplicate or out of order fails.
            return failLocked(token)
        }
    }

    private typealias TrustDecision = (expected: PinExpectation, kind: Prompt.Kind, name: String, writeID: String)

    /// QR §6.4 steps 2-3 and R4/D7: what a verified phone identity may become under this offer. Nil: the attempt ends (the phase
    /// already says why).
    private func trustDecision(mode: QrPairingMode, deviceID: String, keyText: String, name: String) -> TrustDecision? {
        let existing = pinnedDevice(deviceID)
        switch mode {
        case .new:
            if let existing {
                // Step 2: one device, one pin (another spelling of the same UUID fails closed).
                // Step 3 (R3): mode `new` never replaces.
                guard existing.deviceID == deviceID, existing.identityKey == keyText else {
                    end(.alreadyPaired(name: existing.name, repairable: isRepairable(existing.deviceID)))
                    return nil
                }
                return (.key(existing.identityKey), .refreshExisting, existing.name, existing.deviceID)
            }
            return (.absent, .newPairing, QrPairingNames.display(name), deviceID)
        case let .repair(target, storedName, pinnedKey):
            // R4: only the target (by UUID value) can complete; D7: never a new pairing either.
            guard Self.sameUUID(deviceID, target) else {
                end(.otherPhone(targetName: storedName))
                return nil
            }
            return (.key(pinnedKey), keyText == pinnedKey ? .refreshRepair : .replace, storedName, target)
        }
    }

    /// The locked session closed or failed on the transport (§6.2).
    func sessionEnded(_ token: ObjectIdentifier) {
        guard handshake?.token == token else { return }
        switch phase {
        case .paired, .ended: return
        default: end(.failed)
        }
    }

    // MARK: - The Mac user's decision and the write

    /// Accept in the check prompt: M5.
    func accept() -> (token: ObjectIdentifier, reply: Reply)? {
        guard var current = handshake, current.state == .awaitUser, case .confirm = phase else { return nil }
        current.state = .awaitDone
        current.deadline = now() + Self.doneTimeout
        handshake = current
        phase = .finishing
        return (current.token, .send([.done(handshakeID: current.hsid, mac: current.keys.doneMac(th4: current.th4))]))
    }

    /// Decline in the check prompt.
    func decline() -> (token: ObjectIdentifier, reply: Reply)? {
        guard let current = handshake, current.state == .awaitUser else { return nil }
        end(.declined)
        return (current.token, .close(.declined))
    }

    /// The result of the coordinator's `replacePin` for the write returned on M6.
    func pinWritten(_ result: PinWriteResult) -> Bool {
        guard let write = handshake?.write else { return false }
        switch result {
        case .failed:
            end(.saveFailed)
            return false
        case .created, .refreshed, .replaced:
            offer = nil
            handshake = nil
            phase = .paired(name: write.name)
            return true
        }
    }

    /// Timers (§6.1, §6.2): offer expiry while SHOWING, the step timeouts of a locked session.
    func tick() -> (token: ObjectIdentifier, reply: Reply)? {
        let time = now()
        if let current = handshake {
            guard time >= current.deadline else { return nil }
            end(.timedOut)
            return (current.token, .close(.failed))
        }
        if let offer, case .showing = phase, time - offer.createdAt > Self.offerLifetime { end(.expired) }
        return nil
    }

    // MARK: - pair-v1: the same offer over TLS (docs/architecture/security/tls13/pairing-tls.md)

    /// One locked pairing over TLS. Unlike QR v1 the Mac writes the pin at the user's Accept, before `pair.accept` (no tentative pin):
    /// `pinWrittenID` is set from then on, and a missing or invalid `pair.done` makes the coordinator remove that pin again.
    private struct TlsHandshake {
        enum State { case awaitScanner, awaitUser, awaitPinWrite, awaitDone }
        let token: ObjectIdentifier
        var state: State
        var deadline: TimeInterval
        let inputs: PairTls.Inputs
        let transcript: Data
        let doneKey: Data
        var write: QrPinWrite?
        var pinWrittenID: String?
    }

    /// What the coordinator does with the TLS pairing connection.
    enum TlsReply: Equatable {
        case send(PairTls.Message)
        /// `pair.reject` with the reason (if any), then close.
        case close(String?)
        /// Nothing to send (a step that waits for the user).
        case wait
    }

    private var tlsHandshake: TlsHandshake?
    static let tlsDoneTimeout: TimeInterval = 30

    /// The TLS connection that locked the offer, if any.
    var lockedTlsSession: ObjectIdentifier? { tlsHandshake?.token }

    /// `pair.bind` (§4 row 1) on a TLS pairing connection. pid and binder are checked before anything is disclosed; a wrong one closes
    /// only this connection and the offer survives (owner decision; per-source limits are a later step).
    func receiveTlsBind(pid: Data, nonce: Data, scannerID: String, scannerKey: Data, scannerName: String, binder: Data,
                        exporter: Data, offererLeaf: Data, scannerLeaf: Data, from token: ObjectIdentifier) -> TlsReply {
        guard let current = offer, now() - current.createdAt <= Self.offerLifetime else {
            if offer != nil, handshake == nil, tlsHandshake == nil { end(.expired) }
            return .close("expired")
        }
        guard PairTls.equal(pid, current.pid), let ownKey = identityKey() else { return .close(nil) }
        // PV1-5: both deviceIds enter the transcript in their canonical form, lowercase UUID text (the phone derives idO from `mid`).
        let offererID = localDeviceID.lowercased()
        let inputs = PairTls.Inputs(ps: current.secret, pid: pid, nonce: nonce, exporter: exporter, offererID: offererID, scannerID: scannerID,
                                    offererIdentityKey: ownKey, scannerIdentityKey: scannerKey, offererLeaf: offererLeaf, scannerLeaf: scannerLeaf)
        let expected = PairTls.binder(inputs)
        guard PairTls.equal(expected, binder) else { return .close(nil) }
        guard handshake == nil, tlsHandshake == nil, case .showing = phase else { return .close("busy") }
        // R3-6: the identity that signs must still be the one the QR names.
        guard Data(SHA256.hash(data: ownKey)) == current.macFingerprint else {
            end(.identityChanged)
            return .close("failed")
        }
        guard PairTls.isValidPoint(scannerKey), PairTls.isCanonicalID(scannerID), !Self.sameUUID(scannerID, localDeviceID) else { return .close("failed") }
        let transcript = PairTls.transcript(inputs, binder: binder)
        guard let signature = sign(PairTls.context(.offerer, transcript: transcript)) else {
            end(.identityChanged)
            return .close("failed")
        }
        // The phone may ask its user to confirm a replacement before it sends pair.scanner (PV1-2): the user's time, not a step's.
        tlsHandshake = TlsHandshake(token: token, state: .awaitScanner, deadline: now() + Self.userTimeout, inputs: inputs, transcript: transcript,
                                    doneKey: PairTls.doneKey(ps: current.secret, exporter: exporter), write: nil, pinWrittenID: nil)
        pendingScannerName = scannerName
        phase = .connecting
        let name = Self.utf8Prefix(localName(), maxBytes: 64)
        return .send(.offerer(offererID: offererID, offererKey: ownKey, offererName: name.isEmpty ? "Mac" : name, signature: signature))
    }

    /// The scanner's name from `pair.bind`, used once its signature is verified.
    private var pendingScannerName = ""

    /// `pair.scanner` (§4 row 3): the phone's signature, then the trust rules of QR §6.4; the Mac shows Accept with the check code.
    func receiveTlsScanner(signature: Data, from token: ObjectIdentifier) -> TlsReply {
        guard var current = tlsHandshake, current.token == token, current.state == .awaitScanner, let offer else { return failTls(token) }
        guard PairTls.verify(publicKey: current.inputs.scannerIdentityKey, message: PairTls.context(.scanner, transcript: current.transcript),
                             signature: signature) else { return failTls(token) }
        let keyText = current.inputs.scannerIdentityKey.base64EncodedString()
        guard let decision = trustDecision(mode: offer.mode, deviceID: current.inputs.scannerID, keyText: keyText, name: pendingScannerName) else {
            return .close("failed")
        }
        current.write = QrPinWrite(deviceID: decision.writeID, expected: decision.expected, identityKey: keyText, name: decision.name,
                                   verifiedPlatform: "android", sessionID: "", sessionKey: Data())
        current.state = .awaitUser
        current.deadline = now() + Self.userTimeout
        tlsHandshake = current
        let code = UInt32(PairTls.code(doneKey: current.doneKey, transcript: current.transcript)) ?? 0
        phase = .confirm(Prompt(kind: decision.kind, name: decision.name, checkCode: code))
        return .wait
    }

    /// Accept in the check prompt: the coordinator writes the pin now (compare-and-set) and then calls `tlsPinWritten(_:)`.
    func acceptTls() -> (token: ObjectIdentifier, write: QrPinWrite)? {
        guard var current = tlsHandshake, current.state == .awaitUser, case .confirm = phase, let write = current.write else { return nil }
        current.state = .awaitPinWrite
        tlsHandshake = current
        phase = .finishing
        return (current.token, write)
    }

    /// Decline in the check prompt.
    func declineTls() -> (token: ObjectIdentifier, reply: TlsReply)? {
        guard let current = tlsHandshake, current.state == .awaitUser else { return nil }
        end(.declined)
        return (current.token, .close("declined"))
    }

    /// The pin write of `acceptTls()`: on success `pair.accept` goes out and the Mac waits for `pair.done`.
    func tlsPinWritten(_ result: PinWriteResult) -> TlsReply {
        guard var current = tlsHandshake, current.state == .awaitPinWrite else { return .close("failed") }
        switch result {
        case .failed:
            end(.saveFailed)
            return .close("failed")
        case let .created(id), let .refreshed(id), let .replaced(id):
            // Only a pin this pairing created or replaced is removed again when the phone never confirms; a refresh changed nothing.
            if case .refreshed = result { current.pinWrittenID = nil } else { current.pinWrittenID = id }
            current.state = .awaitDone
            current.deadline = now() + Self.tlsDoneTimeout
            tlsHandshake = current
            return .send(.accept(mac: PairTls.offererMac(doneKey: current.doneKey, transcript: current.transcript)))
        }
    }

    /// `pair.done` (§4 row 5): the phone wrote the Mac's pin. Nil `rollback`: complete. A device id: the pin written at Accept must be
    /// removed again (the phone never confirmed).
    func receiveTlsDone(mac: Data, from token: ObjectIdentifier) -> (reply: TlsReply, rollback: String?) {
        guard let current = tlsHandshake, current.token == token, current.state == .awaitDone else {
            let rollback = takeRollback(token)
            return (failTls(token), rollback)
        }
        guard PairTls.equal(PairTls.scannerMac(doneKey: current.doneKey, transcript: current.transcript), mac) else {
            let id = current.pinWrittenID
            end(.failed)
            return (.close("failed"), id)
        }
        let name = current.write?.name ?? ""
        offer = nil
        tlsHandshake = nil
        phase = .paired(name: name)
        return (.close(nil), nil)
    }

    /// The TLS pairing connection closed. A device id: the pin written at Accept must be removed again.
    func tlsSessionEnded(_ token: ObjectIdentifier) -> String? {
        guard tlsHandshake?.token == token else { return nil }
        let rollback = takeRollback(token)
        switch phase {
        case .paired, .ended: break
        default: end(.failed)
        }
        return rollback
    }

    /// Step timeouts of the TLS pairing. `rollback`: the pin written at Accept, to remove again.
    func tlsTick() -> (token: ObjectIdentifier, reply: TlsReply, rollback: String?)? {
        guard let current = tlsHandshake, now() >= current.deadline, current.state != .awaitPinWrite else { return nil }
        let rollback = current.pinWrittenID
        end(.timedOut)
        return (current.token, .close("failed"), rollback)
    }

    private func takeRollback(_ token: ObjectIdentifier) -> String? {
        guard let current = tlsHandshake, current.token == token, current.state == .awaitDone else { return nil }
        return current.pinWrittenID
    }

    private func failTls(_ token: ObjectIdentifier) -> TlsReply {
        if tlsHandshake?.token == token, tlsHandshake?.state != .awaitDone { end(.failed) }
        return .close("failed")
    }

    // MARK: - Helpers

    private func failLocked(_ token: ObjectIdentifier) -> Reply {
        if handshake?.token == token { end(.failed) }
        return .close(.failed)
    }

    private func end(_ outcome: Outcome) {
        offer = nil
        handshake = nil
        tlsHandshake = nil
        phase = .ended(outcome)
    }

    /// At most `maxBytes` of UTF-8, cut at a character boundary (ID_M names are 1...64 bytes, §4.3).
    static func utf8Prefix(_ text: String, maxBytes: Int) -> String {
        var result = ""
        for character in text {
            guard result.utf8.count + String(character).utf8.count <= maxBytes else { break }
            result.append(character)
        }
        return result
    }

        static func sameUUID(_ a: String, _ b: String) -> Bool {
        guard let left = UUID(uuidString: a), let right = UUID(uuidString: b) else { return false }
        return left == right
    }
}

/// The session rules PairingCoordinator applies around the responder (pure, tested).
enum QrSessionRules {
    /// §7.1: M1 starts a QR handshake only on an incoming session in mode `none` that has not identified
    /// and has no key; everything else that is qrpair.* closes the session.
    static func acceptsInit(qrMode: Bool, initiatedLocally: Bool, identified: Bool, hasKey: Bool) -> Bool {
        !qrMode && !initiatedLocally && !identified && !hasKey
    }

    /// §7.3 (N4): the idle incoming session (oldest first) to evict before admitting one from `host`, or nil.
    static func evictionIndex(idleHosts: [String?], newHost: String?, maxTotal: Int, maxPerAddress: Int) -> Int? {
        let sameHost = idleHosts.indices.filter { idleHosts[$0] == newHost }
        if sameHost.count >= maxPerAddress { return sameHost.first }
        guard idleHosts.count >= maxTotal else { return nil }
        var counts: [String?: Int] = [:]
        idleHosts.forEach { counts[$0, default: 0] += 1 }
        let busiest = counts.max { $0.value < $1.value }?.key
        return idleHosts.firstIndex { $0 == busiest }
    }
}
