import CryptoKit
import Foundation

/// TLS STEP 4: QR pairing over TLS 1.3 (`pair-v1`, docs/architecture/security/tls13/pairing-tls.md). The pure part: keys, binder,
/// transcript, signed contexts, check code and the accept/done MACs, plus the message codec. No network, no trust store: the
/// offerer (PairTlsOfferer) and the coordinator use these. The vectors in protocol/test-vectors/tls13/pair-v1.json pin every byte.
enum PairTls {
    static let alpn = "telun-pair/1"
    static let exporterLabel = "EXPORTER-telun-pair-v1"
    static let maxLineBytes = 4096

    /// What both ends of one pairing connection know: the QR secret and id, the nonce, both identities and both TLS leaves.
    struct Inputs {
        let ps: Data
        let pid: Data
        let nonce: Data
        let exporter: Data
        let offererID: String
        let scannerID: String
        let offererIdentityKey: Data
        let scannerIdentityKey: Data
        let offererLeaf: Data
        let scannerLeaf: Data
    }

    static func L(_ d: Data) -> Data {
        let n = UInt32(d.count)
        return Data([UInt8(n >> 24), UInt8((n >> 16) & 0xFF), UInt8((n >> 8) & 0xFF), UInt8(n & 0xFF)]) + d
    }
    static func L(_ s: String) -> Data { L(Data(s.utf8)) }
    static func H(_ d: Data) -> Data { Data(SHA256.hash(data: d)) }

    static func hkdf(_ ikm: Data, salt: Data, info: String) -> Data {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: ikm), salt: salt, info: Data(info.utf8), outputByteCount: 32)
            .withUnsafeBytes { Data($0) }
    }
    static func mac(_ key: Data, _ data: Data) -> Data { Data(HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key))) }

    static func bindKey(ps: Data, pid: Data) -> Data { hkdf(ps, salt: pid, info: "telun-pair-v1 binder") }
    static func doneKey(ps: Data, exporter: Data) -> Data { hkdf(ps, salt: exporter, info: "telun-pair-v1 done") }

    /// The binder covers the scanner identity, pid, nonce, both leaves and the exporter (not the offerer identity: it is sent later).
    static func binder(_ i: Inputs) -> Data {
        let head = L("telun-pair-v1 bind") + L(i.pid) + L(i.nonce) + L(i.scannerID) + L(H(i.scannerIdentityKey))
        return mac(bindKey(ps: i.ps, pid: i.pid), head + L(H(i.scannerLeaf)) + L(H(i.offererLeaf)) + L(i.exporter))
    }

    static func transcript(_ i: Inputs, binder: Data) -> Data {
        let ids = L(i.pid) + L(i.nonce) + L(binder) + L(i.offererID) + L(i.scannerID)
        let keys = L(H(i.offererIdentityKey)) + L(H(i.scannerIdentityKey)) + L(H(i.offererLeaf)) + L(H(i.scannerLeaf))
        return ids + keys + L(i.exporter)
    }

    enum Role: String { case offerer, scanner }
    static func context(_ role: Role, transcript: Data) -> Data { L("telun-pair-v1") + L(role.rawValue) + transcript }

    static func code(doneKey: Data, transcript: Data) -> String {
        let m = mac(doneKey, L("code") + transcript)
        let value = (UInt32(m[0]) << 24 | UInt32(m[1]) << 16 | UInt32(m[2]) << 8 | UInt32(m[3])) % 1_000_000
        return String(format: "%06u", value)
    }
    static func offererMac(doneKey: Data, transcript: Data) -> Data { mac(doneKey, L("offerer accept") + transcript) }
    static func scannerMac(doneKey: Data, transcript: Data) -> Data { mac(doneKey, L("scanner done") + transcript) }

    /// Constant-time equality of two MACs or ids.
    static func equal(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for (x, y) in zip(a, b) { diff |= x ^ y }
        return diff == 0
    }

    static func verify(publicKey: Data, message: Data, signature: Data) -> Bool {
        guard let key = try? P256.Signing.PublicKey(x963Representation: publicKey),
              let sig = try? P256.Signing.ECDSASignature(derRepresentation: signature) else { return false }
        return key.isValidSignature(sig, for: message)
    }
    /// `idO` and `idS` are lowercase UUID text, the form both transcripts use (PV1-5).
    static func isCanonicalID(_ id: String) -> Bool { UUID(uuidString: id) != nil && id == id.lowercased() }
    static func isValidPoint(_ key: Data) -> Bool { key.count == 65 && (try? P256.Signing.PublicKey(x963Representation: key)) != nil }

    /// Bad binders per source address for one offer (pairing-tls.md §4 row 1): a wrong binder closes only its connection and the offer
    /// survives, but a source that keeps sending wrong ones is refused before TLS work for the rest of that offer. Not a security boundary
    /// (a LAN attacker can change address): it bounds the work one source can cause. The limit is a working value, **[MĚŘIT]**.
    struct SourceLimit {
        static let maxBadBinders = 5
        private var bad: [String: Int] = [:]
        mutating func reset() { bad = [:] }
        mutating func recordBadBinder(from source: String?) { bad[source ?? "?", default: 0] += 1 }
        func allows(_ source: String?) -> Bool { bad[source ?? "?", default: 0] < Self.maxBadBinders }
    }

    /// pair-v1 connections that have not sent `pair.bind` yet (PV1-3): each has `bindTimeout` to send it, at most `maxTotal` exist and
    /// `maxPerSource` per remote host (a new one evicts the oldest of its source, else of the busiest one, as QR v1 §7.3), and all go when
    /// the offer ends. The connection that locked the offer is not one of them. Oldest first.
    struct IdleChannels<Channel: AnyObject> {
        static var bindTimeout: TimeInterval { 15 }
        static var maxTotal: Int { 16 }
        static var maxPerSource: Int { 4 }
        private(set) var entries: [(channel: Channel, source: String?, deadline: TimeInterval)] = []

        /// Admits `channel`; returns the one to close to make room, if any.
        mutating func admit(_ channel: Channel, source: String?, now: TimeInterval) -> Channel? {
            let index = QrSessionRules.evictionIndex(idleHosts: entries.map(\.source), newHost: source, maxTotal: Self.maxTotal,
                                                     maxPerAddress: Self.maxPerSource)
            let evicted = index.map { entries.remove(at: $0).channel }
            entries.append((channel, source, now + Self.bindTimeout))
            return evicted
        }

        /// `pair.bind` arrived or the connection closed: no longer idle. False when it was not idle.
        @discardableResult
        mutating func remove(_ channel: Channel) -> Bool {
            guard let index = entries.firstIndex(where: { $0.channel === channel }) else { return false }
            entries.remove(at: index)
            return true
        }

        /// The connections whose time to bind is over, to close.
        mutating func expired(now: TimeInterval) -> [Channel] {
            let gone = entries.filter { now >= $0.deadline }.map(\.channel)
            entries.removeAll { now >= $0.deadline }
            return gone
        }

        /// The offer ended: every idle connection, to close.
        mutating func removeAll() -> [Channel] {
            defer { entries = [] }
            return entries.map(\.channel)
        }
    }

    // MARK: messages (one JSON object per line)

    enum Message: Equatable {
        case bind(pid: Data, nonce: Data, scannerID: String, scannerKey: Data, scannerName: String, platform: String, binder: Data)
        case offerer(offererID: String, offererKey: Data, offererName: String, signature: Data)
        case scanner(signature: Data)
        case accept(mac: Data)
        case done(mac: Data)
        case reject(reason: String)
    }

    static func encode(_ message: Message) -> Data {
        var o: [String: Any] = ["v": 1]
        func b(_ d: Data) -> String { d.base64EncodedString() }
        switch message {
        case let .bind(pid, nonce, id, key, name, platform, binder):
            o.merge(["kind": "pair.bind", "pid": b(pid), "nonce": b(nonce), "idS": id, "ikS": b(key), "nameS": name, "platform": platform,
                     "binder": b(binder)]) { $1 }
        case let .offerer(id, key, name, sig): o.merge(["kind": "pair.offerer", "idO": id, "ikO": b(key), "nameO": name, "sig": b(sig)]) { $1 }
        case let .scanner(sig): o.merge(["kind": "pair.scanner", "sig": b(sig)]) { $1 }
        case let .accept(mac): o.merge(["kind": "pair.accept", "mac": b(mac)]) { $1 }
        case let .done(mac): o.merge(["kind": "pair.done", "mac": b(mac)]) { $1 }
        case let .reject(reason): o.merge(["kind": "pair.reject", "reason": reason]) { $1 }
        }
        let json = (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])) ?? Data()
        return json + Data([0x0A])
    }

    /// One line without its newline; nil for anything malformed, oversized or of another version.
    static func decode(_ line: Data) -> Message? {
        guard line.count <= maxLineBytes, let o = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              o["v"] as? Int == 1, let kind = o["kind"] as? String else { return nil }
        func bin(_ k: String, _ n: Int? = nil) -> Data? {
            guard let s = o[k] as? String, let d = Data(base64Encoded: s), n == nil || d.count == n else { return nil }
            return d
        }
        func text(_ k: String, max: Int = 64) -> String? {
            guard let s = o[k] as? String, !s.isEmpty, s.utf8.count <= max else { return nil }
            return s
        }
        switch kind {
        case "pair.bind":
            guard let pid = bin("pid", 16), let nonce = bin("nonce", 32), let id = text("idS"), let key = bin("ikS", 65),
                  let name = text("nameS"), let platform = text("platform", max: 16), let binder = bin("binder", 32) else { return nil }
            return .bind(pid: pid, nonce: nonce, scannerID: id, scannerKey: key, scannerName: name, platform: platform, binder: binder)
        case "pair.offerer":
            guard let id = text("idO"), let key = bin("ikO", 65), let name = text("nameO"), let sig = bin("sig") else { return nil }
            return .offerer(offererID: id, offererKey: key, offererName: name, signature: sig)
        case "pair.scanner": return bin("sig").map { .scanner(signature: $0) }
        case "pair.accept": return bin("mac", 32).map { .accept(mac: $0) }
        case "pair.done": return bin("mac", 32).map { .done(mac: $0) }
        case "pair.reject": return text("reason", max: 16).map { .reject(reason: $0) }
        default: return nil
        }
    }
}
