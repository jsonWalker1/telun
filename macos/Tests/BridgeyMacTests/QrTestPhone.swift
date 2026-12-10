import CryptoKit
import Foundation
@testable import BridgeyMac

/// The phone side of §6.5 from the phase 1 core only.
final class QrTestPhone {
    typealias Q = QrPairingV1
    let deviceID: String
    let name: String
    let key: P256.Signing.PrivateKey
    let payload: Q.Payload
    let hsid = UUID().uuidString.lowercased()
    private let ephemeral = P256.KeyAgreement.PrivateKey()
    private let nonce = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
    private var context = Data(), t1 = Data(), t2 = Data(), t3 = Data(), t4 = Data(), th4 = Data()
    private var keys: Q.Handshake?
    private(set) var checkCode: UInt32?
    private(set) var macName: String?
    private(set) var sessionID: String?
    private(set) var sessionKey: Data?

    init(uri: String, deviceID: String = UUID().uuidString.lowercased(), name: String = "Pixel",
         key: P256.Signing.PrivateKey = P256.Signing.PrivateKey(), secretOverride: Data? = nil) {
        guard case let .payload(scanned) = Q.scan(uri) else { fatalError("bad uri") }
        payload = secretOverride.map { Q.Payload(pid: scanned.pid, secret: $0, macID: scanned.macID, macFingerprint: scanned.macFingerprint) } ?? scanned
        self.deviceID = deviceID
        self.name = name
        self.key = key
    }

    func m1() -> QrPairingMessage {
        context = Q.context(pid: payload.pid, macID: payload.macID, macFingerprint: payload.macFingerprint, handshakeID: hsid)
        let eP = ephemeral.publicKey.x963Representation
        let binder = Q.EarlySecret(pairingSecret: payload.secret).binder(context: context, phoneEphemeralKey: eP, phoneNonce: nonce)
        t1 = Q.item(0x10, eP) + Q.item(0x11, nonce) + Q.item(0x12, binder)
        return .initiate(handshakeID: hsid, pid: payload.pid, ephemeralKey: eP, nonce: nonce, binder: binder)
    }

    /// What a test makes wrong in an otherwise valid M4 (the record stays valid AEAD, so the Mac gets
    /// past decryption and reaches the checks that follow it).
    enum M4Fault: Equatable {
        case none
        case signatureByAnotherKey
        case signatureOverAnotherTranscript
        case wrongFinished
        case uppercaseDeviceID
        case platform(String)
    }

    /// M2 + M3 → M4 (nil when M3 does not verify).
    func m4(_ replies: [QrPairingMessage], fault: M4Fault = .none) -> QrPairingMessage? {
        guard replies.count == 2, case let .response(_, eM, nM) = replies[0], case let .macAuth(_, record) = replies[1],
              let z = Q.sharedSecret(ephemeral, peer: eM) else { return nil }
        t2 = Q.item(0x20, eM) + Q.item(0x21, nM)
        let hs = Q.EarlySecret(pairingSecret: payload.secret).handshake(sharedSecret: z, th2: Q.transcriptHash(context, t1, t2))
        keys = hs
        guard let plain = Q.open(record, keys: hs.macToPhone, aad: Q.macAuthAAD(pid: payload.pid)),
              let auth = Q.parseAuthentication(plain, mac: true), Q.uuidBytes(auth.deviceID) == payload.macID,
              Data(SHA256.hash(data: auth.identityKey)) == payload.macFingerprint,
              let ik = try? P256.Signing.PublicKey(x963Representation: auth.identityKey),
              let sig = try? P256.Signing.ECDSASignature(derRepresentation: auth.signature),
              ik.isValidSignature(sig, for: Q.signatureInput(mac: true, transcriptHash: Q.transcriptHash(context, t1, t2, auth.identityItems))),
              Q.macEquals(Q.mac(hs.macToPhone.finishedKey, Q.transcriptHash(context, t1, t2, auth.identityItems, auth.signatureItem)), auth.finished)
        else { return nil }
        macName = auth.name
        t3 = plain
        let sentID = fault == .uppercaseDeviceID ? deviceID.uppercased() : deviceID
        var platform = "android"
        if case let .platform(value) = fault { platform = value }
        let idP = Q.item(0x40, Data(sentID.utf8)) + Q.item(0x41, Data(name.utf8)) + Q.item(0x42, key.publicKey.x963Representation)
            + Q.item(0x45, Data(platform.utf8))
        let signingKey = fault == .signatureByAnotherKey ? P256.Signing.PrivateKey() : key
        let signedTranscript = fault == .signatureOverAnotherTranscript
            ? Q.transcriptHash(context, t1, t2, t3) : Q.transcriptHash(context, t1, t2, t3, idP)
        let sigP = Q.item(0x43, try! signingKey.signature(for: Q.signatureInput(mac: false, transcriptHash: signedTranscript)).derRepresentation)
        let finP = Q.item(0x44, fault == .wrongFinished ? Data(count: 32)
                          : Q.mac(hs.phoneToMac.finishedKey, Q.transcriptHash(context, t1, t2, t3, idP, sigP)))
        t4 = idP + sigP + finP
        th4 = Q.transcriptHash(context, t1, t2, t3, t4)
        checkCode = hs.checkCode(th4: th4)
        sessionID = hs.sessionID(th4: th4)
        sessionKey = hs.sessionKey(th4: th4)
        return .phoneAuth(handshakeID: hsid, record: try! Q.OneShotSealer(keys: hs.phoneToMac).seal(t4, aad: Q.phoneAuthAAD(pid: payload.pid)))
    }

    /// M5 → M6 (nil when M5 does not verify).
    func m6(_ m5: QrPairingMessage) -> QrPairingMessage? {
        guard case let .done(_, mac) = m5, let keys, Q.macEquals(keys.doneMac(th4: th4), mac) else { return nil }
        let th5 = Q.transcriptHash(context, t1, t2, t3, t4, Q.item(0x50, mac))
        return .done(handshakeID: hsid, mac: keys.donePhone(th4: th4, th5: th5))
    }
}
