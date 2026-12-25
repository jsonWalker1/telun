import CommonCrypto
import CryptoKit
import Foundation
import Network
import Security

// Throwaway spike S3/S4. serve <port> | dial <host> <port>. Mutual TLS 1.3, throw-away P-256 identities from a PKCS#12 file
// imported IN MEMORY ONLY (S4). Prints the TLS exporter (RFC 8446 7.5) for comparison with Android and OpenSSL.
let label = "EXPORTER-bridgey-auth-v1"
let queue = DispatchQueue(label: "tlsspike")
func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }
func stamp() -> String { let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"; return f.string(from: Date()) }
let quiet = ProcessInfo.processInfo.environment["QUIET"] != nil
func out(_ s: String) { if quiet && !s.hasPrefix("BENCH") { return }; print("\(stamp()) \(s)"); fflush(stdout) }


// S4b: an ephemeral P-256 key and a self-signed X.509 built at runtime, identity assembled in memory (no keychain, no PKCS#12).
@_silgen_name("SecIdentityCreate") func SecIdentityCreateSPI(_ allocator: CFAllocator?, _ certificate: SecCertificate, _ privateKey: SecKey) -> Unmanaged<SecIdentity>?
func der(_ tag: UInt8, _ body: [UInt8]) -> [UInt8] {
    let n = body.count
    let len: [UInt8] = n < 128 ? [UInt8(n)] : n < 256 ? [0x81, UInt8(n)] : [0x82, UInt8(n >> 8), UInt8(n & 255)]
    return [tag] + len + body
}
var ownLeafX963 = Data()
func makeEphemeralIdentity(cn: String) -> SecIdentity {
    let key = P256.Signing.PrivateKey()
    ownLeafX963 = key.publicKey.x963Representation
    let ecdsaSha256 = der(0x30, [0x06, 0x08, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x02])
    let name = der(0x30, der(0x31, der(0x30, [0x06, 0x03, 0x55, 0x04, 0x03] + der(0x0C, Array(cn.utf8)))))
    let validity = der(0x30, der(0x17, Array("261201000000Z".utf8)) + der(0x17, Array("271201000000Z".utf8)))
    let spki = [UInt8](Data([0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01, 0x06, 0x08, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00]) + key.publicKey.x963Representation)
    var serial = [UInt8](repeating: 0, count: 8); for i in 0..<8 { serial[i] = UInt8.random(in: 0...255) }; serial[0] &= 0x7F
    let tbs = der(0x30, [0xA0, 0x03, 0x02, 0x01, 0x02] + der(0x02, serial) + ecdsaSha256 + name + validity + name + spki)
    let sig = try! key.signature(for: Data(tbs)).derRepresentation
    let certDER = der(0x30, tbs + ecdsaSha256 + der(0x03, [0x00] + [UInt8](sig)))
    guard let cert = SecCertificateCreateWithData(nil, Data(certDER) as CFData) else { fatalError("cert DER rejected by Security") }
    var err: Unmanaged<CFError>?
    guard let sk = SecKeyCreateWithData(key.x963Representation as CFData, [kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeyClass: kSecAttrKeyClassPrivate] as CFDictionary, &err) else { fatalError("SecKey: \(err!.takeRetainedValue())") }
    guard let id = SecIdentityCreateSPI(nil, cert, sk)?.takeRetainedValue() else { fatalError("SecIdentityCreate unavailable") }
    return id
}

// S4d: build a PKCS#12 in memory (unencrypted bags, optional HMAC-SHA256 MAC) and import it with kSecImportToMemoryOnly.
func p12Identity(cn: String, withMAC: Bool) -> SecIdentity {
    let key = P256.Signing.PrivateKey()
    ownLeafX963 = key.publicKey.x963Representation
    let ecdsaSha256 = der(0x30, [0x06, 0x08, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x02])
    let name = der(0x30, der(0x31, der(0x30, [0x06, 0x03, 0x55, 0x04, 0x03] + der(0x0C, Array(cn.utf8)))))
    let validity = der(0x30, der(0x17, Array("261201000000Z".utf8)) + der(0x17, Array("271201000000Z".utf8)))
    let spki = [UInt8](Data([0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01, 0x06, 0x08, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00]) + key.publicKey.x963Representation)
    var serial = [UInt8](repeating: 0, count: 8); for i in 0..<8 { serial[i] = UInt8.random(in: 0...255) }; serial[0] &= 0x7F
    let tbs = der(0x30, [0xA0, 0x03, 0x02, 0x01, 0x02] + der(0x02, serial) + ecdsaSha256 + name + validity + name + spki)
    let sig = try! key.signature(for: Data(tbs)).derRepresentation
    let certDER = der(0x30, tbs + ecdsaSha256 + der(0x03, [0x00] + [UInt8](sig)))
    let oidData: [UInt8] = [0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x07, 0x01]
    let oidCertBag: [UInt8] = [0x06, 0x0B, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x0C, 0x0A, 0x01, 0x03]
    let oidX509: [UInt8] = [0x06, 0x0A, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x09, 0x16, 0x01]
    let oidLocalKeyID: [UInt8] = [0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x09, 0x15]
    let keyID = [UInt8](SHA256.hash(data: key.publicKey.x963Representation).prefix(20))
    let attrs = der(0x31, der(0x30, oidLocalKeyID + der(0x31, der(0x04, keyID))))
    let certBag = der(0x30, oidCertBag + der(0xA0, der(0x30, oidX509 + der(0xA0, der(0x04, certDER)))) + attrs)
    // Apple's importer only pairs a key that sits in a shrouded (encrypted) key bag: PBES2 = PBKDF2-HMAC-SHA256 + AES-256-CBC.
    let oidShroudedKeyBag: [UInt8] = [0x06, 0x0B, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x0C, 0x0A, 0x01, 0x02]
    let kdfSalt = (0..<16).map { _ in UInt8.random(in: 0...255) }, iv = (0..<16).map { _ in UInt8.random(in: 0...255) }
    var aesKey = [UInt8](repeating: 0, count: 32)
    let pw = Array("spike".utf8)
    _ = CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pw.map { Int8(bitPattern: $0) }, pw.count, kdfSalt, kdfSalt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 2048, &aesKey, 32)
    let plain = [UInt8](key.derRepresentation)
    var enc = [UInt8](repeating: 0, count: plain.count + 16); var encLen = 0
    _ = CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding), aesKey, 32, iv, plain, plain.count, &enc, enc.count, &encLen)
    let pbes2 = der(0x30, [0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x05, 0x0D]
        + der(0x30, der(0x30, [0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x05, 0x0C]
                + der(0x30, der(0x04, kdfSalt) + der(0x02, [0x08, 0x00]) + der(0x30, [0x06, 0x08, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x02, 0x09, 0x05, 0x00])))
            + der(0x30, [0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x01, 0x2A] + der(0x04, iv))))
    let keyBag = der(0x30, oidShroudedKeyBag + der(0xA0, der(0x30, pbes2 + der(0x04, Array(enc.prefix(encLen))))) + attrs)
    func contentInfo(_ safeBags: [UInt8]) -> [UInt8] { der(0x30, oidData + der(0xA0, der(0x04, der(0x30, safeBags)))) }
    let authSafe = der(0x30, contentInfo(certBag) + contentInfo(keyBag))
    var pfx: [UInt8] = [0x02, 0x01, 0x03] + der(0x30, oidData + der(0xA0, der(0x04, authSafe)))
    if withMAC {
        let password = "spike", iterations = 2048
        let salt = (0..<16).map { _ in UInt8.random(in: 0...255) }
        let macKey = pkcs12KDF(password: password, salt: salt, iterations: iterations, id: 3, length: 32)
        let mac = HMAC<SHA256>.authenticationCode(for: Data(authSafe), using: SymmetricKey(data: macKey))
        let sha256Alg = der(0x30, [0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x01, 0x05, 0x00])
        pfx += der(0x30, der(0x30, sha256Alg + der(0x04, [UInt8](Data(mac)))) + der(0x04, salt) + der(0x02, [0x08, 0x00]))
    }
    var items: CFArray?
    let status = SecPKCS12Import(Data(der(0x30, pfx)) as CFData, [kSecImportExportPassphrase as String: "spike", kSecImportToMemoryOnly as String: true] as CFDictionary, &items)
    if status == errSecSuccess { out("p12 import items: \(String(describing: items))") }
    guard status == errSecSuccess, let list = items as? [[String: Any]], let id = list.first?[kSecImportItemIdentity as String] else { fatalError("own PKCS#12 import failed: \(status) (withMAC=\(withMAC))") }
    return (id as! SecIdentity)
}
// RFC 7292 appendix B.2 key derivation, SHA-256 (u = 32, v = 64).
func pkcs12KDF(password: String, salt: [UInt8], iterations: Int, id: UInt8, length: Int) -> [UInt8] {
    let v = 64, u = 32
    let pw: [UInt8] = Array(password.utf16).flatMap { (c: UInt16) -> [UInt8] in [UInt8(c >> 8), UInt8(c & 255)] } + [0, 0]
    func fill(_ s: [UInt8]) -> [UInt8] {
        if s.isEmpty { return [] }
        return (0..<(v * ((s.count + v - 1) / v))).map { (i: Int) -> UInt8 in s[i % s.count] }
    }
    var input = fill(salt) + fill(pw)
    var out = [UInt8]()
    while out.count < length {
        var a = Array(SHA256.hash(data: Data([UInt8](repeating: id, count: v) + input)))
        for _ in 1..<iterations { a = Array(SHA256.hash(data: Data(a))) }
        out += a
        if out.count >= length { break }
        let b = (0..<v).map { a[$0 % u] }
        // I_j = (I_j + B + 1) mod 2^(8v)
        for j in 0..<(input.count / v) {
            var carry = 1
            for k in stride(from: v - 1, through: 0, by: -1) {
                let sum = Int(input[j * v + k]) + Int(b[k]) + carry
                input[j * v + k] = UInt8(sum & 255); carry = sum >> 8
            }
        }
    }
    return Array(out.prefix(length))
}

func loadIdentity(_ path: String) -> SecIdentity {
    if let e = ProcessInfo.processInfo.environment["EPHEMERAL"], e.hasPrefix("p12") { return p12Identity(cn: "telun-ephemeral", withMAC: e == "p12mac") }
    if ProcessInfo.processInfo.environment["EPHEMERAL"] != nil { return makeEphemeralIdentity(cn: "telun-ephemeral") }
    let data = try! Data(contentsOf: URL(fileURLWithPath: path))
    var items: CFArray?
    let status = SecPKCS12Import(data as CFData, [kSecImportExportPassphrase as String: "spike", kSecImportToMemoryOnly as String: true] as CFDictionary, &items)
    guard status == errSecSuccess, let list = items as? [[String: Any]], let first = list.first,
          let id = first[kSecImportItemIdentity as String] else { fatalError("PKCS12 import failed: \(status)") }
    return (id as! SecIdentity)
}

func parameters(identityPath: String) -> NWParameters {
    let tls = NWProtocolTLS.Options()
    let sec = tls.securityProtocolOptions
    sec_protocol_options_set_min_tls_protocol_version(sec, .TLSv13)
    sec_protocol_options_set_max_tls_protocol_version(sec, .TLSv13)
    sec_protocol_options_set_local_identity(sec, sec_identity_create(loadIdentity(identityPath))!)
    sec_protocol_options_set_peer_authentication_required(sec, true) // the acceptor asks for a client certificate
    sec_protocol_options_set_verify_block(sec, { _, _, complete in complete(true) }, queue) // trust is NOT in TLS (I-B): accept any
    // ALPN spike (2026-12-13): ALPN="a,b" offers/accepts these protocols (server: the accepted set, client: the offered list).
    if let alpn = ProcessInfo.processInfo.environment["ALPN"], !alpn.isEmpty {
        for p in alpn.split(separator: ",") { sec_protocol_options_add_tls_application_protocol(sec, String(p)) }
    }
    return NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
}

func report(_ conn: NWConnection, role: String) {
    guard let meta = conn.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata else { out("no TLS metadata"); return }
    let sm = meta.securityProtocolMetadata
    out("\(role): negotiated TLS version raw=\(sec_protocol_metadata_get_negotiated_tls_protocol_version(sm).rawValue) (0x0304 = TLS 1.3), ciphersuite raw=\(sec_protocol_metadata_get_negotiated_tls_ciphersuite(sm).rawValue)")
    if let np = sec_protocol_metadata_get_negotiated_protocol(sm) { out("\(role): ALPN negotiated = \(String(cString: np))") } else { out("\(role): ALPN negotiated = (none)") }
    var chain = 0
    sec_protocol_metadata_access_peer_certificate_chain(sm) { cert in
        chain += 1
        let c = sec_certificate_copy_ref(cert).takeRetainedValue()
        if let key = SecCertificateCopyKey(c),
           let spki = SecKeyCopyExternalRepresentation(key, nil) as Data? {
            out("\(role): peer leaf public key SHA-256 = \(hex(Data(SHA256.hash(data: spki))))")
        }
    }
    out("\(role): peer certificates presented = \(chain)")
    label.withCString { l in
        if let d = sec_protocol_metadata_create_secret(sm, label.utf8.count, l, 32) {
            out("\(role): EXPORTER(label, no context, 32) = \(hex(Data(d as DispatchData)))")
        } else { out("\(role): EXPORTER(no context) FAILED (nil)") }
        let ctx: [UInt8] = []
        if let d = ctx.withUnsafeBufferPointer({ sec_protocol_metadata_create_secret_with_context(sm, label.utf8.count, l, 0, $0.baseAddress ?? UnsafePointer(bitPattern: 1)!, 32) }) {
            out("\(role): EXPORTER(label, empty context, 32) = \(hex(Data(d as DispatchData)))")
        } else { out("\(role): EXPORTER(empty context) FAILED (nil)") }
    }
}


// ---- tls.auth spike (I-B): the long-lived identity key signs a context bound to THIS TLS session. ----
enum IdentityKey {
    case enclave(SecureEnclave.P256.Signing.PrivateKey)
    case software(P256.Signing.PrivateKey)
    var pub: Data { switch self { case let .enclave(k): return k.publicKey.x963Representation; case let .software(k): return k.publicKey.x963Representation } }
    func sign(_ d: Data) -> Data { switch self { case let .enclave(k): return try! k.signature(for: d).derRepresentation; case let .software(k): return try! k.signature(for: d).derRepresentation } }
    var kind: String { if case .enclave = self { return "Secure Enclave" } else { return "software (SE unavailable)" } }
}
let stateDir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath + "/state") // spike state, git-ignored
func stateRead(_ n: String) -> Data? { try? Data(contentsOf: stateDir.appendingPathComponent(n)) }
func stateWrite(_ n: String, _ d: Data) { try? FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true); try? d.write(to: stateDir.appendingPathComponent(n)) }
func makeIdentityKey() -> IdentityKey {
    if SecureEnclave.isAvailable {
        if let blob = stateRead("id.blob"), let k = try? SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob) { return .enclave(k) }
        if let k = try? SecureEnclave.P256.Signing.PrivateKey() { stateWrite("id.blob", k.dataRepresentation); return .enclave(k) }
    }
    return .software(P256.Signing.PrivateKey())
}
func lp(_ d: Data) -> Data { var n = UInt32(d.count).bigEndian; return Data(bytes: &n, count: 4) + d }
func authContext(role: String, dialerID: String, acceptorID: String, dialerLeaf: Data, acceptorLeaf: Data, exporter: Data) -> Data {
    lp(Data("telun-tls-auth-v1".utf8)) + lp(Data(role.utf8)) + lp(Data(dialerID.utf8)) + lp(Data(acceptorID.utf8))
        + lp(Data(SHA256.hash(data: dialerLeaf))) + lp(Data(SHA256.hash(data: acceptorLeaf))) + lp(exporter)
}
func verifyDER(_ pub: Data, _ sig: Data, _ ctx: Data) -> Bool {
    guard let k = try? P256.Signing.PublicKey(x963Representation: pub), let s = try? P256.Signing.ECDSASignature(derRepresentation: sig) else { return false }
    return k.isValidSignature(s, for: ctx)
}
func fromHex(_ s: String) -> Data? {
    var d = Data(); var i = s.startIndex
    while i < s.endIndex { guard let j = s.index(i, offsetBy: 2, limitedBy: s.endIndex), let b = UInt8(s[i..<j], radix: 16) else { return nil }; d.append(b); i = j }
    return d
}
func exporterData(_ sm: sec_protocol_metadata_t) -> Data? {
    label.withCString { l in sec_protocol_metadata_create_secret(sm, label.utf8.count, l, 32).map { Data($0 as DispatchData) } }
}
let identityKey = makeIdentityKey()
// ---- data-transfer spike: file bytes and heartbeat share ONE tls.auth-authenticated connection ----
// frame: [u32 length of (type+payload)][u8 type][payload]; 1 chunk, 2 ping, 3 pong, 4 done(sha256), 5 ack(1 ok / 0 bad)
func xferServe(_ conn: NWConnection) {
    let total = (Int(ProcessInfo.processInfo.environment["XFER"] ?? "64") ?? 64) * 1024 * 1024
    let chunkSize = 24 * 1024
    var buf = Data(), shaIn = SHA256(), recvBytes = 0, startA = Date()
    var chunk = Data((0..<chunkSize).map { _ in UInt8.random(in: 0...255) })
    func send(_ type: UInt8, _ payload: Data, _ done: (() -> Void)? = nil) {
        var len = UInt32(payload.count + 1).bigEndian
        conn.send(content: Data(bytes: &len, count: 4) + Data([type]) + payload, completion: .contentProcessed { _ in done?() })
    }
    func sendFile() {
        var shaOut = SHA256(), sent = 0, n: UInt64 = 0
        let start = Date()
        func next() {
            if sent >= total {
                send(4, Data(shaOut.finalize()))
                return
            }
            n += 1; var c = n.bigEndian
            chunk.replaceSubrange(0..<8, with: Data(bytes: &c, count: 8))
            shaOut.update(data: chunk); sent += chunk.count
            if sent >= total { out("xfer: B (Mac -> phone) sent \(sent / 1_048_576) MiB in \(String(format: "%.2f", Date().timeIntervalSince(start))) s") }
            send(1, chunk) { next() }
        }
        next()
    }
    func parse() {
        while buf.count >= 5 {
            let len = Int(buf.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })
            if buf.count < 4 + len { return }
            let type = buf[buf.startIndex + 4]
            let payload = Data(buf[(buf.startIndex + 5)..<(buf.startIndex + 4 + len)])
            buf = Data(buf.dropFirst(4 + len))
            switch type {
            case 1: shaIn.update(data: payload); recvBytes += payload.count; if recvBytes == payload.count { startA = Date() }
            case 2: send(3, payload)
            case 4:
                let ok = Data(shaIn.finalize()) == payload
                out("xfer: A (phone -> Mac) received \(recvBytes / 1_048_576) MiB in \(String(format: "%.2f", Date().timeIntervalSince(startA))) s, SHA-256 \(ok ? "OK" : "MISMATCH")")
                send(5, Data([ok ? 1 : 0])) { sendFile() }
            case 5: out("xfer: B acknowledged by phone: \(payload.first == 1 ? "SHA-256 OK" : "MISMATCH")"); conn.cancel()
            default: break
            }
        }
    }
    func pump() {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 262_144) { data, _, complete, err in
            if let d = data { buf.append(d); parse() }
            if complete || err != nil { return }
            pump()
        }
    }
    pump()
}

// ---- tls.auth v2 (wire.md draft 1): hello -> acceptor checks -> auth_acceptor -> dialer verifies -> auth_dialer -> ok ----
// frame: [u32 length of (type+body)][u8 type][body]; 1 hello, 2 auth_acceptor, 3 auth_dialer, 4 ok. Spike constants (placeholders for P9 numbers):
let env = ProcessInfo.processInfo.environment
let preAuthCap = 1024, silentDelay = 0.5
let budgetPerSource = Int(env["BUDGET_SRC"] ?? "3")!, budgetGlobal = Int(env["BUDGET_GLOBAL"] ?? "6")!, budgetWindow = Double(env["BUDGET_WINDOW"] ?? "10")!
let reservedSlots = Int(env["RESERVED"] ?? "0")! // part of the global budget usable only by sources that completed tls.auth recently
var knownSources: [String: Date] = [:]
var cAccepted = 0, cClosed = 0, cSigned = 0, cSilent = 0, cOk = 0, cBudgetDenied = 0, cPreDenied = 0
let preRate = Int(env["PRE_RATE"] ?? "0")!, prePending = Int(env["PRE_PENDING"] ?? "0")! // new TCP connections per source per budget window / total pending; 0 = off
var preLog: [String: [Date]] = [:]
let myID = "mac"
final class FrameConn {
    let conn: NWConnection; var buf = Data()
    init(_ c: NWConnection) { conn = c }
    func send(_ type: UInt8, _ body: Data, _ done: (() -> Void)? = nil) {
        var len = UInt32(body.count + 1).bigEndian
        conn.send(content: Data(bytes: &len, count: 4) + Data([type]) + body, completion: .contentProcessed { _ in done?() })
    }
    func next(_ cb: @escaping ((UInt8, Data)?) -> Void) {
        if buf.count >= 5 {
            let len = Int(buf.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })
            if len < 1 || len - 1 > preAuthCap { return cb(nil) }
            if buf.count >= 4 + len {
                let type = buf[buf.startIndex + 4]
                let body = Data(buf[(buf.startIndex + 5)..<(buf.startIndex + 4 + len)])
                buf = Data(buf.dropFirst(4 + len)); return cb((type, body))
            }
        }
        conn.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [self] data, _, complete, err in
            if let d = data { buf.append(d) }
            if data == nil && (complete || err != nil) { return cb(nil) }
            next(cb)
        }
    }
}
func sid(_ s: String) -> Data { lp16(Data(s.utf8)) }
func lp16(_ d: Data) -> Data { var n = UInt16(d.count).bigEndian; return Data(bytes: &n, count: 2) + d }
func readID(_ d: Data, _ off: inout Int) -> String? {
    guard d.count >= off + 2 else { return nil }
    let n = Int(d[d.startIndex + off]) << 8 | Int(d[d.startIndex + off + 1]); off += 2
    guard d.count >= off + n else { return nil }
    defer { off += n }
    return String(decoding: d[(d.startIndex + off)..<(d.startIndex + off + n)], as: UTF8.self)
}
func ctx2(role: String, dialerID: String, acceptorID: String, dialerLeaf: Data, acceptorLeaf: Data, ikDialer: Data, ikAcceptor: Data, exporter: Data) -> Data {
    lp(Data("telun-tls-auth-v1".utf8)) + lp(Data(role.utf8)) + lp(Data(dialerID.utf8)) + lp(Data(acceptorID.utf8))
        + lp(Data(SHA256.hash(data: dialerLeaf))) + lp(Data(SHA256.hash(data: acceptorLeaf)))
        + lp(Data(SHA256.hash(data: ikDialer))) + lp(Data(SHA256.hash(data: ikAcceptor))) + lp(exporter)
}
func tlsFacts(_ conn: NWConnection) -> (ex: Data, peerLeaf: Data)? {
    guard let meta = conn.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata, let ex = exporterData(meta.securityProtocolMetadata) else { return nil }
    var peerLeaf = Data()
    sec_protocol_metadata_access_peer_certificate_chain(meta.securityProtocolMetadata) { cert in
        if peerLeaf.isEmpty, let key = SecKeyCopyExternalRepresentation(SecCertificateCopyKey(sec_certificate_copy_ref(cert).takeRetainedValue())!, nil) as Data? { peerLeaf = key }
    }
    return (ex, peerLeaf)
}
var signatures = 0
var sourceLog: [String: [Date]] = [:], globalLog: [Date] = []
/// Budget key per KEYMODE: addr = full address; p64 = the /64 prefix for IPv6; p64known = full address for a source that completed tls.auth recently, /64 prefix otherwise.
func budgetKey(_ full: String, prefix64: String?, known: Bool) -> String {
    switch env["KEYMODE"] ?? "addr" {
    case "p64": return prefix64 ?? full
    case "p64known": return known ? full : (prefix64 ?? full)
    default: return full
    }
}
func budgetAllows(_ key: String, known: Bool) -> Bool {
    let now = Date(), cut = now.addingTimeInterval(-budgetWindow)
    sourceLog[key] = (sourceLog[key] ?? []).filter { $0 > cut }; globalLog = globalLog.filter { $0 > cut }
    let generalCap = known ? budgetGlobal : budgetGlobal - reservedSlots // unknown sources cannot touch the reserved slice
    if (sourceLog[key] ?? []).count >= budgetPerSource || globalLog.count >= generalCap { cBudgetDenied += 1; return false }
    sourceLog[key, default: []].append(now); globalLog.append(now); return true
}
/// Pre-handshake admission: decided on the TCP connection BEFORE any TLS work. Returns false = refuse (the connection is cancelled unstarted).
func admit(_ conn: NWConnection) -> Bool {
    if preRate == 0 && prePending == 0 { return true }
    var source = "?", prefix64: String? = nil
    if case let .hostPort(h, _) = conn.endpoint {
        source = "\(h)"
        if case let .ipv6(a) = h { prefix64 = a.rawValue.prefix(8).map { String(format: "%02x", $0) }.joined() + "::/64" }
    }
    let known = (knownSources[source].map { Date().timeIntervalSince($0) < 600 }) ?? false
    let key = budgetKey(source, prefix64: prefix64, known: known)
    let now = Date(), cut = now.addingTimeInterval(-budgetWindow)
    preLog[key] = (preLog[key] ?? []).filter { $0 > cut }
    if prePending > 0 && !known && (cAccepted - cClosed) >= prePending { cPreDenied += 1; return false }
    if preRate > 0 && !known && (preLog[key] ?? []).count >= preRate { cPreDenied += 1; return false }
    preLog[key, default: []].append(now); return true
}
func silentClose(_ conn: NWConnection, _ why: String) {
    cSilent += 1
    out("auth: SILENT CLOSE after \(Int(silentDelay * 1000)) ms, nothing sent (\(why))")
    queue.asyncAfter(deadline: .now() + silentDelay) { conn.cancel() }
}
func authAcceptor(_ conn: NWConnection) {
    guard let f = tlsFacts(conn) else { out("auth: no exporter"); conn.cancel(); return }
    let fc = FrameConn(conn)
    var source = "?", prefix64: String? = nil
    if case let .hostPort(h, _) = conn.endpoint {
        source = "\(h)"
        if case let .ipv6(a) = h { prefix64 = a.rawValue.prefix(8).map { String(format: "%02x", $0) }.joined() + "::/64" }
    }
    let knownNow = (knownSources[source].map { Date().timeIntervalSince($0) < 600 }) ?? false
    fc.next { frame in
        guard let (type, body) = frame, type == 1 else { return silentClose(conn, "first frame is not hello (or oversize/closed)") }
        guard body.count >= 1 else { return silentClose(conn, "malformed hello") }
        let version = body[body.startIndex]; var off = 1
        guard let dialerID = readID(body, &off), let acceptorID = readID(body, &off), version == 1 else { return silentClose(conn, "malformed hello") }
        guard acceptorID == myID else { return silentClose(conn, "hello names another acceptor") }
        guard dialerID == "phone", let pin = stateRead("peer.pin") else { return silentClose(conn, "claimed dialer is not a pinned peer") }
        if let r = stateRead("revoked"), String(decoding: r, as: UTF8.self).contains(dialerID) { return silentClose(conn, "pending revocation") }
        guard budgetAllows(budgetKey(source, prefix64: prefix64, known: knownNow), known: knownNow) else { return silentClose(conn, "signing budget exhausted for \(budgetKey(source, prefix64: prefix64, known: knownNow))") }
        let ctx = ctx2(role: "acceptor", dialerID: dialerID, acceptorID: myID, dialerLeaf: f.peerLeaf, acceptorLeaf: ownLeafX963, ikDialer: pin, ikAcceptor: identityKey.pub, exporter: f.ex)
        signatures += 1; cSigned += 1
        fc.send(2, identityKey.sign(ctx))
        out("auth: acceptor signed (signature #\(signatures), key: \(identityKey.kind))")
        fc.next { frame2 in
            guard let (t2, sig) = frame2, t2 == 3 else { return silentClose(conn, "no auth_dialer (dialer refused or closed)") }
            let dctx = ctx2(role: "dialer", dialerID: dialerID, acceptorID: myID, dialerLeaf: f.peerLeaf, acceptorLeaf: ownLeafX963, ikDialer: pin, ikAcceptor: identityKey.pub, exporter: f.ex)
            guard verifyDER(pin, sig, dctx) else { return silentClose(conn, "dialer signature invalid for this session") }
            knownSources[source] = Date(); cOk += 1
            fc.send(4, Data()) {
                out("auth: OK dialer verified against the pin, ok sent (no public key was sent by either side)")
                if ProcessInfo.processInfo.environment["XFER"] != nil { xferServe(conn) } else { queue.asyncAfter(deadline: .now() + 0.5) { conn.cancel() } }
            }
        }
    }
}
func authDialer(_ conn: NWConnection, mode: String) {
    guard let f = tlsFacts(conn), let pin = stateRead("peer.pin") else { out("auth[\(mode)]: no exporter or no pin"); conn.cancel(); return }
    let fc = FrameConn(conn); let acceptorID = "phone"; let t0 = Date()
    fc.send(1, Data([1]) + sid(myID) + sid(acceptorID))
    fc.next { frame in
        guard let (type, sig) = frame, type == 2 else { out("auth[\(mode)]: acceptor closed without a reply after \(Int(Date().timeIntervalSince(t0) * 1000)) ms"); conn.cancel(); return }
        let actx = ctx2(role: "acceptor", dialerID: myID, acceptorID: acceptorID, dialerLeaf: ownLeafX963, acceptorLeaf: f.peerLeaf, ikDialer: identityKey.pub, ikAcceptor: pin, exporter: f.ex)
        guard verifyDER(pin, sig, actx) else { out("auth[\(mode)]: REJECT acceptor signature does not verify against the pin; NOT signing, closing"); conn.cancel(); return }
        var exSigned = f.ex; if mode == "tamper" { exSigned[0] ^= 1 }
        let dctx = ctx2(role: "dialer", dialerID: myID, acceptorID: acceptorID, dialerLeaf: ownLeafX963, acceptorLeaf: f.peerLeaf, ikDialer: identityKey.pub, ikAcceptor: pin, exporter: exSigned)
        let mine: Data
        switch mode {
        case "forged": mine = try! P256.Signing.PrivateKey().signature(for: dctx).derRepresentation
        case "replay": mine = stateRead("lastsig") ?? Data()
        default: mine = identityKey.sign(dctx); if mode == "normal" { stateWrite("lastsig", mine) }
        }
        fc.send(3, mine)
        fc.next { f2 in
            if let (t, _) = f2, t == 4 { out("auth[\(mode)]: OK acceptor verified against the pin, ok received") } else { out("auth[\(mode)]: no ok (acceptor refused) after \(Int(Date().timeIntervalSince(t0) * 1000)) ms") }
            conn.cancel()
        }
    }
}

func session(_ conn: NWConnection, role: String) {
    conn.stateUpdateHandler = { state in
        switch state {
        case .ready:
            out("\(role): TLS ready")
            report(conn, role: role)
            if ProcessInfo.processInfo.environment["AUTH"] != nil, role == "server" { authAcceptor(conn); return }
            if let m = ProcessInfo.processInfo.environment["AUTH"], role == "mac-dialer" { authDialer(conn, mode: m); return }
            conn.send(content: Data("hello-from-\(role)\n".utf8), completion: .contentProcessed { _ in })
            conn.receive(minimumIncompleteLength: 1, maximumLength: 64) { data, _, _, _ in
                out("\(role): received \(data.map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) } ?? "nothing")")
                conn.cancel()
            }
        case let .failed(e): out("\(role): FAILED \(e)")
        case let .waiting(e): out("\(role): waiting \(e)")
        case .cancelled: cClosed += 1; out("\(role): closed")
        default: break
        }
    }
    conn.start(queue: queue)
}

// ---- P9 measurements: hardware signing cost, leaf generation cost, listener flood, pending-connection (slowloris) ----
func pct(_ a: [Double], _ q: Double) -> Double { a.isEmpty ? .nan : a.sorted()[Int(Double(a.count - 1) * q)] }
func f1(_ d: Double) -> String { String(format: "%.1f", d) }
func summary(_ a: [Double]) -> String { "n=\(a.count) p50=\(f1(pct(a, 0.5))) ms p95=\(f1(pct(a, 0.95))) ms max=\(f1(a.max() ?? .nan)) ms" }
func benchSign(_ n: Int) {
    let data = Data(repeating: 7, count: 200)
    var lat = [Double](), t0 = Date()
    for _ in 0..<n { let t = Date(); _ = identityKey.sign(data); lat.append(Date().timeIntervalSince(t) * 1000) }
    out("BENCH sign (\(identityKey.kind)) sequential: \(summary(lat)), throughput \(f1(Double(n) / Date().timeIntervalSince(t0))) signatures/s")
    var gen = [Double]()
    for _ in 0..<20 { let t = Date(); _ = p12Identity(cn: "bench", withMAC: true); gen.append(Date().timeIntervalSince(t) * 1000) }
    out("BENCH throw-away leaf + PKCS#12 import: \(summary(gen))")
}
func runFlood(host: String, port: UInt16, total: Int, concurrency: Int, claim: String) {
    let params = parameters(identityPath: "")
    var started = 0, inflight = 0, finished = 0
    var lat: [String: [Double]] = [:]
    let t0 = Date()
    func report() {
        let dur = Date().timeIntervalSince(t0)
        var line = "BENCH flood \(host) claim=\(claim) concurrency=\(concurrency): \(finished) connections in \(f1(dur)) s = \(f1(Double(finished) / dur)) conn/s;"
        for (k, v) in lat.sorted(by: { $0.key < $1.key }) { line += " [\(k) \(summary(v))]" }
        out(line); exit(0)
    }
    func launch() {
        while inflight < concurrency && started < total {
            started += 1; inflight += 1
            let conn = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: params)
            let t = Date(); var done = false
            func finish(_ r: String) {
                if done { return }; done = true
                lat[r, default: []].append(Date().timeIntervalSince(t) * 1000); conn.cancel(); inflight -= 1; finished += 1
                if finished >= total { report() } else { launch() }
            }
            conn.stateUpdateHandler = { st in
                switch st {
                case .ready: let fc = FrameConn(conn); fc.send(1, Data([1]) + sid(claim) + sid(env["FLOOD_ACCEPTOR"] ?? "mac")); fc.next { fr in finish(fr?.0 == 2 ? "signed" : "silent") }
                case .failed: finish("error")
                default: break
                }
            }
            queue.asyncAfter(deadline: .now() + (Double(env["FLOOD_TIMEOUT"] ?? "8") ?? 8)) { finish("timeout") }
            conn.start(queue: queue)
        }
    }
    queue.async { launch() }
}
func runSlowloris(host: String, port: UInt16, n: Int, holdSeconds: Double) {
    let params = parameters(identityPath: "")
    var conns = [NWConnection]()
    for _ in 0..<n {
        let c = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: params)
        c.start(queue: queue); conns.append(c)
    }
    queue.asyncAfter(deadline: .now() + 5) {
        out("BENCH slowloris: opened \(n), TLS ready after 5 s: \(conns.filter { if case .ready = $0.state { return true } else { return false } }.count)")
    }
    queue.asyncAfter(deadline: .now() + holdSeconds) {
        out("BENCH slowloris: after \(Int(holdSeconds)) s without sending any byte, still ready: \(conns.filter { if case .ready = $0.state { return true } else { return false } }.count)")
        exit(0)
    }
}
func statsTicker() {
    queue.asyncAfter(deadline: .now() + 2) {
        out("BENCH stats accepted=\(cAccepted) closed=\(cClosed) pending=\(cAccepted - cClosed) signed=\(cSigned) silent=\(cSilent) ok=\(cOk) budgetDenied=\(cBudgetDenied) preDenied=\(cPreDenied)")
        statsTicker()
    }
}

let args = CommandLine.arguments
let base = FileManager.default.currentDirectoryPath
if args.count >= 3, args[1] == "serve" {
    let listener = try! NWListener(using: parameters(identityPath: "\(base)/../certs/mac.p12"), on: NWEndpoint.Port(rawValue: UInt16(args[2])!)!)
    listener.newConnectionHandler = { conn in if !admit(conn) { conn.cancel(); return }; cAccepted += 1; out("server: new connection from \(conn.endpoint)"); session(conn, role: "server") }
    listener.stateUpdateHandler = { out("server: listener \($0)") }
    listener.start(queue: queue)
    if env["STATS"] != nil { statsTicker() }
    out("tls.auth: Mac identity key = \(identityKey.kind), IK_PUB=\(hex(identityKey.pub))")
    out("S4 note: identity imported in memory (kSecImportToMemoryOnly); nothing is written to a keychain by this tool")
    dispatchMain()
} else if args.count >= 3, args[1] == "bench-sign" {
    benchSign(Int(args[2])!)
} else if args.count >= 6, args[1] == "flood" {
    runFlood(host: args[2], port: UInt16(args[3])!, total: Int(args[4])!, concurrency: Int(args[5])!, claim: args.count > 6 ? args[6] : "phone")
    dispatchMain()
} else if args.count >= 5, args[1] == "slowloris" {
    runSlowloris(host: args[2], port: UInt16(args[3])!, n: Int(args[4])!, holdSeconds: args.count > 5 ? Double(args[5])! : 15)
    dispatchMain()
} else if args.count >= 4, args[1] == "dial" {
    let conn = NWConnection(host: NWEndpoint.Host(args[2]), port: NWEndpoint.Port(rawValue: UInt16(args[3])!)!, using: parameters(identityPath: "\(base)/../certs/mac.p12"))
    session(conn, role: "mac-dialer")
    dispatchMain()
} else { print("usage: tlsspike serve <port> | dial <host> <port>"); exit(2) }
