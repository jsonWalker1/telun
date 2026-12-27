// Independent check of tls-auth-v3.json with Swift/CryptoKit. Run: swift check.swift [tls-auth-v3.json]
// For every case: rebuild the context from the components (with the case's overrides), compare it byte for byte with ctx_hex,
// then verify the stored signature with the signer's identity public key and compare with expected_valid.
import CryptoKit
import Foundation

func fromHex(_ s: String) -> Data {
    var d = Data(); var i = s.startIndex
    while i < s.endIndex { let j = s.index(i, offsetBy: 2); d.append(UInt8(s[i..<j], radix: 16)!); i = j }
    return d
}
func L(_ d: Data) -> Data { var n = UInt32(d.count).bigEndian; return Data(bytes: &n, count: 4) + d }
func H(_ d: Data) -> Data { Data(SHA256.hash(data: d)) }
func str(_ s: String) -> Data { Data(s.utf8) }

let path = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("tls-auth-v3.json").path
let doc = try! JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as! [String: Any]
let inputs = doc["inputs"] as! [String: String]
let base: [String: Data] = [
    "exporter": fromHex(inputs["exporter_hex"]!), "leaf_d": fromHex(inputs["leaf_dialer_pub_hex"]!), "leaf_a": fromHex(inputs["leaf_acceptor_pub_hex"]!),
    "ik_d": fromHex(inputs["ik_dialer_pub_hex"]!), "ik_a": fromHex(inputs["ik_acceptor_pub_hex"]!),
]

func context(role: String, overrides: [String: String]) -> Data {
    var v = base
    for (k, val) in overrides where k != "dialer_id" && k != "acceptor_id" && k != "version" && k != "purpose" { v[k] = fromHex(val) }
    let version = UInt8(overrides["version"] ?? "1")!
    let purpose = UInt8(overrides["purpose"] ?? "1")!
    let dialerID = overrides["dialer_id"] ?? inputs["dialer_id"]!, acceptorID = overrides["acceptor_id"] ?? inputs["acceptor_id"]!
    let head: Data = L(str("telun-tls-auth-v1")) + L(Data([version])) + L(Data([purpose])) + L(str(role)) + L(str(dialerID)) + L(str(acceptorID))
    let keys: Data = L(H(v["leaf_d"]!)) + L(H(v["leaf_a"]!)) + L(H(v["ik_d"]!)) + L(H(v["ik_a"]!))
    return head + keys + L(v["exporter"]!)
}

var failures = 0, total = 0
func check(_ c: [String: Any], checkedRole: String) {
    total += 1
    let name = c["name"] as! String, signer = c["signer_role"] as! String
    let ctx = context(role: checkedRole, overrides: (c["overrides"] as? [String: String]) ?? [:])
    let expectedCtx = fromHex(c["ctx_hex"] as! String)
    let pub = try! P256.Signing.PublicKey(x963Representation: fromHex(inputs[signer == "acceptor" ? "ik_acceptor_pub_hex" : "ik_dialer_pub_hex"]!))
    let sig = try! P256.Signing.ECDSASignature(derRepresentation: fromHex(c["signature_hex"] as! String))
    let valid = pub.isValidSignature(sig, for: expectedCtx)
    let ok = ctx == expectedCtx && valid == (c["expected_valid"] as! Bool)
    if !ok { failures += 1 }
    print("\(ok ? "PASS" : "FAIL")  \(name)  ctxMatches=\(ctx == expectedCtx) signatureValid=\(valid) expected=\(c["expected_valid"]!)")
}
for c in doc["positive"] as! [[String: Any]] { check(c, checkedRole: c["signer_role"] as! String) }
for c in doc["negative"] as! [[String: Any]] { check(c, checkedRole: c["checked_role"] as! String) }
// the stored private keys must match the stored public keys (a vector with an inconsistent key pair would be useless)
for (priv, pub) in [("ik_dialer_priv_hex", "ik_dialer_pub_hex"), ("ik_acceptor_priv_hex", "ik_acceptor_pub_hex")] {
    total += 1
    let k = try! P256.Signing.PrivateKey(rawRepresentation: fromHex(inputs[priv]!))
    let ok = k.publicKey.x963Representation == fromHex(inputs[pub]!)
    if !ok { failures += 1 }
    print("\(ok ? "PASS" : "FAIL")  \(priv) matches \(pub)")
}
print("\(total - failures)/\(total) passed")
exit(failures == 0 ? 0 : 1)
