import CommonCrypto
import CryptoKit
import Foundation
import Security

// A THROW-AWAY TLS LEAF IDENTITY (interfaces.md section 15). A fresh P-256 software key and a self-signed certificate that exist only in this process.
// They carry no authority: the verify policy of the transport accepts any certificate, and the device is authenticated afterwards by tls.auth with the
// long-term identity key. This file has no argument, import or call that touches that long-term key or any persistent store.

@available(macOS 15.0, *)
public enum TlsLeafIdentityError: Error, Equatable {
    case keyGenerationFailed
    case certificateSigningFailed
    case certificateRejected
    case pkcs12ImportFailed(OSStatus)
    case noIdentityInImport
    /// kSecImportToMemoryOnly exists from macOS 15. Without it SecPKCS12Import adds the key to the default keychain, so there is NO fallback: the identity is refused.
    case memoryOnlyImportUnavailable
}

@available(macOS 15.0, *)
public struct TlsLeafIdentity {
    /// An imported identity that lives in memory only (kSecImportToMemoryOnly).
    public let secIdentity: SecIdentity
    public let certificateDER: Data
    /// The leaf's public key as an uncompressed X9.63 point: what the peer sees, and what tls.auth binds into the signed context.
    public let publicKey: Data
    public let notBefore: Date
    public let notAfter: Date
    /// Always false: a throw-away TLS key is a software key and is never presented as a hardware-backed device identity.
    public var isHardwareBacked: Bool { false }
}

@available(macOS 15.0, *)
public enum TlsLeafIdentityFactory {
    /// The pieces around the real work, replaceable in tests to inject failures. `.system` is the real implementation.
    public struct Dependencies {
        public var generateKey: () throws -> P256.Signing.PrivateKey
        public var signTBS: (P256.Signing.PrivateKey, Data) throws -> Data
        public var createCertificate: (Data) -> SecCertificate?
        public var importPKCS12: (Data, String) -> (OSStatus, [[String: Any]]?)
        public var random: (Int) -> Data
        /// False on macOS before 15: the factory then refuses before it generates any key.
        public var memoryOnlyImportAvailable: Bool

        public static let system = Dependencies(
            generateKey: { P256.Signing.PrivateKey() },
            signTBS: { key, tbs in try key.signature(for: tbs).derRepresentation },
            createCertificate: { SecCertificateCreateWithData(nil, $0 as CFData) },
            importPKCS12: { data, password in
                guard #available(macOS 15.0, *) else { return (errSecUnimplemented, nil) }
                var items: CFArray?
                let options: [String: Any] = [kSecImportExportPassphrase as String: password, kSecImportToMemoryOnly as String: true]
                let status = SecPKCS12Import(data as CFData, options as CFDictionary, &items)
                return (status, items as? [[String: Any]])
            },
            random: { n in Data((0..<n).map { _ in UInt8.random(in: 0...255) }) },
            memoryOnlyImportAvailable: { if #available(macOS 15.0, *) { return true } else { return false } }()
        )
    }

    /// A new identity. Never reads or writes a keychain; the password of the container is random per identity and never leaves this function.
    public static func make(now: Date = Date(), validity: TimeInterval = 30 * 86400, dependencies: Dependencies = .system) throws -> TlsLeafIdentity {
        guard dependencies.memoryOnlyImportAvailable else { throw TlsLeafIdentityError.memoryOnlyImportUnavailable }
        let key: P256.Signing.PrivateKey
        do { key = try dependencies.generateKey() } catch { throw TlsLeafIdentityError.keyGenerationFailed }
        let publicKey = key.publicKey.x963Representation
        let notBefore = now.addingTimeInterval(-86400), notAfter = now.addingTimeInterval(validity)
        let certificateDER = try buildCertificate(key: key, publicKey: publicKey, notBefore: notBefore, notAfter: notAfter, dependencies: dependencies)
        guard let certificate = dependencies.createCertificate(certificateDER) else { throw TlsLeafIdentityError.certificateRejected }
        _ = certificate
        let password = dependencies.random(24).base64EncodedString()
        let container = PKCS12Builder.build(certificateDER: certificateDER, privateKeyPKCS8: key.derRepresentation, publicKey: publicKey, password: password, random: dependencies.random)
        let (status, items) = dependencies.importPKCS12(container, password)
        guard status == errSecSuccess else { throw TlsLeafIdentityError.pkcs12ImportFailed(status) }
        guard let object = items?.first?[kSecImportItemIdentity as String], CFGetTypeID(object as CFTypeRef) == SecIdentityGetTypeID() else { throw TlsLeafIdentityError.noIdentityInImport }
        return TlsLeafIdentity(secIdentity: unsafeBitCast(object as AnyObject, to: SecIdentity.self), certificateDER: certificateDER, publicKey: publicKey, notBefore: notBefore, notAfter: notAfter)
    }

    private static let ecdsaWithSHA256 = DER.sequence(DER.oid([0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x02]))
    private static let spkiHeader = DER.sequence(DER.oid([0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01]), DER.oid([0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07]))

    private static func buildCertificate(key: P256.Signing.PrivateKey, publicKey: Data, notBefore: Date, notAfter: Date, dependencies: Dependencies) throws -> Data {
        var serial = dependencies.random(8); serial[serial.startIndex] &= 0x7F; if serial.allSatisfy({ $0 == 0 }) { serial[serial.startIndex] = 1 }
        let suffix = dependencies.random(4).map { String(format: "%02x", $0) }.joined()
        let name = DER.sequence(DER.set(DER.sequence(DER.oid([0x55, 0x04, 0x03]), DER.utf8String("telun-tls-" + suffix))))
        let tbs = DER.sequence(
            DER.contextExplicit(0, DER.integer(2)),                       // v3
            DER.integer(bytes: serial),
            ecdsaWithSHA256,
            name,
            DER.sequence(DER.time(notBefore), DER.time(notAfter)),
            name,                                                         // self-signed: subject = issuer
            DER.sequence(spkiHeader, DER.bitString(publicKey))
        )
        let signature: Data
        do { signature = try dependencies.signTBS(key, tbs) } catch { throw TlsLeafIdentityError.certificateSigningFailed }
        return DER.sequence(tbs, ecdsaWithSHA256, DER.bitString(signature))
    }
}

/// PKCS#12 with a MAC (HMAC-SHA256) and a shrouded key bag (PBES2: PBKDF2-HMAC-SHA256 + AES-256-CBC). Apple's importer needs both: without a MAC it fails,
/// and a key in a plain bag is imported without an identity (observed, experiments/tls-exporter-spike/RESULTS.md S4d).
enum PKCS12Builder {
    private static let iterations = 2048

    static func build(certificateDER: Data, privateKeyPKCS8: Data, publicKey: Data, password: String, random: (Int) -> Data) -> Data {
        let oidData = DER.oid([0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x07, 0x01])
        let oidCertBag = DER.oid([0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x0C, 0x0A, 0x01, 0x03])
        let oidShroudedKeyBag = DER.oid([0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x0C, 0x0A, 0x01, 0x02])
        let oidX509 = DER.oid([0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x09, 0x16, 0x01])
        let oidLocalKeyID = DER.oid([0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x09, 0x15])
        let keyID = Data(SHA256.hash(data: publicKey).prefix(20))
        let attributes = DER.set(DER.sequence(oidLocalKeyID, DER.set(DER.octetString(keyID))))
        let certBag = DER.sequence(oidCertBag, DER.contextExplicit(0, DER.sequence(oidX509, DER.contextExplicit(0, DER.octetString(certificateDER)))), attributes)
        let keyBag = DER.sequence(oidShroudedKeyBag, DER.contextExplicit(0, shroud(privateKeyPKCS8, password: password, random: random)), attributes)
        func contentInfo(_ bag: Data) -> Data { DER.sequence(oidData, DER.contextExplicit(0, DER.octetString(DER.sequence(bag)))) }
        let authSafe = DER.sequence(contentInfo(certBag), contentInfo(keyBag))
        let salt = random(16)
        let macKey = pkcs12KDF(password: password, salt: salt, iterations: iterations, id: 3, length: 32)
        let mac = Data(HMAC<SHA256>.authenticationCode(for: authSafe, using: SymmetricKey(data: macKey)))
        let sha256 = DER.sequence(DER.oid([0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x01]), DER.null)
        let macData = DER.sequence(DER.sequence(sha256, DER.octetString(mac)), DER.octetString(salt), DER.integer(bytes: Data([UInt8(iterations >> 8), UInt8(iterations & 0xFF)])))
        return DER.sequence(DER.integer(3), DER.sequence(oidData, DER.contextExplicit(0, DER.octetString(authSafe))), macData)
    }

    private static func shroud(_ plain: Data, password: String, random: (Int) -> Data) -> Data {
        let salt = random(16), iv = random(16)
        var key = [UInt8](repeating: 0, count: 32)
        let passwordBytes = Array(password.utf8)
        _ = CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), passwordBytes.map { Int8(bitPattern: $0) }, passwordBytes.count, [UInt8](salt), salt.count,
                                 CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(iterations), &key, 32)
        var encrypted = [UInt8](repeating: 0, count: plain.count + kCCBlockSizeAES128); var length = 0
        let status = CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding), key, 32, [UInt8](iv), [UInt8](plain), plain.count, &encrypted, encrypted.count, &length)
        precondition(status == kCCSuccess, "AES-CBC over a few hundred bytes cannot fail")
        let pbes2 = DER.sequence(
            DER.oid([0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x05, 0x0D]),
            DER.sequence(
                DER.sequence(DER.oid([0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x05, 0x0C]),
                             DER.sequence(DER.octetString(salt), DER.integer(bytes: Data([UInt8(iterations >> 8), UInt8(iterations & 0xFF)])),
                                          DER.sequence(DER.oid([0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x02, 0x09]), DER.null))),
                DER.sequence(DER.oid([0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x01, 0x2A]), DER.octetString(iv))))
        return DER.sequence(pbes2, DER.octetString(Data(encrypted.prefix(length))))
    }

    /// RFC 7292 appendix B.2 with SHA-256 (u = 32, v = 64); the password is a BMPString with a trailing null.
    static func pkcs12KDF(password: String, salt: Data, iterations: Int, id: UInt8, length: Int) -> Data {
        let v = 64, u = 32
        let pw: [UInt8] = Array(password.utf16).flatMap { (c: UInt16) -> [UInt8] in [UInt8(c >> 8), UInt8(c & 0xFF)] } + [0, 0]
        func fill(_ s: [UInt8]) -> [UInt8] { s.isEmpty ? [] : (0..<(v * ((s.count + v - 1) / v))).map { (i: Int) -> UInt8 in s[i % s.count] } }
        var input = fill([UInt8](salt)) + fill(pw)
        var out = [UInt8]()
        while out.count < length {
            var a = Array(SHA256.hash(data: Data([UInt8](repeating: id, count: v) + input)))
            for _ in 1..<iterations { a = Array(SHA256.hash(data: Data(a))) }
            out += a
            if out.count >= length { break }
            let b = (0..<v).map { a[$0 % u] }
            for j in 0..<(input.count / v) {
                var carry = 1
                for k in stride(from: v - 1, through: 0, by: -1) {
                    let sum = Int(input[j * v + k]) + Int(b[k]) + carry
                    input[j * v + k] = UInt8(sum & 0xFF); carry = sum >> 8
                }
            }
        }
        return Data(out.prefix(length))
    }
}
