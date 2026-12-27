#!/usr/bin/env python3 -I
"""Generates pair-v1.json: shared test vectors for QR pairing over TLS (pairing-tls.md draft 1, section 3).

Everything except the ECDSA signatures is deterministic; the signatures in the JSON are fixed once and every implementation must
(a) rebuild every value from the listed inputs and compare it, and (b) verify the stored signatures. The script verifies with
OpenSSL. TEST KEYS ONLY: they are published in the JSON and must never be used for anything else.

usage: generate_pair.py [out.json]   (python3 and the openssl CLI; OPENSSL overrides /opt/homebrew/bin/openssl)
"""
import hashlib, hmac, json, os, sys, tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from generate import genkey, sign, verify, L, H  # noqa: E402  (same helpers and test-key handling as tls-auth vectors)

OPENSSL = os.environ.get("OPENSSL", "/opt/homebrew/bin/openssl")


def hkdf(ikm, salt, info, length=32):
    prk = hmac.new(salt, ikm, hashlib.sha256).digest()
    out, block, counter = b"", b"", 1
    while len(out) < length:
        block = hmac.new(prk, block + info + bytes([counter]), hashlib.sha256).digest()
        out += block
        counter += 1
    return out[:length]


def mac(key, data):
    return hmac.new(key, data, hashlib.sha256).digest()


def compute(p):
    k_bind = hkdf(p["ps"], p["pid"], b"telun-pair-v1 binder")
    b = (L(b"telun-pair-v1 bind") + L(p["pid"]) + L(p["nonce"]) + L(p["idS"].encode()) + L(H(p["ikS"])) + L(H(p["leafS"]))
         + L(H(p["leafO"])) + L(p["exp"]))
    binder = mac(k_bind, b)
    t = (L(p["pid"]) + L(p["nonce"]) + L(binder) + L(p["idO"].encode()) + L(p["idS"].encode()) + L(H(p["ikO"])) + L(H(p["ikS"]))
         + L(H(p["leafO"])) + L(H(p["leafS"])) + L(p["exp"]))
    ctx_o = L(b"telun-pair-v1") + L(b"offerer") + t
    ctx_s = L(b"telun-pair-v1") + L(b"scanner") + t
    k_done = hkdf(p["ps"], p["exp"], b"telun-pair-v1 done")
    code = int.from_bytes(mac(k_done, L(b"code") + t)[:4], "big") % 1_000_000
    return dict(k_bind=k_bind, binder=binder, transcript=t, ctx_offerer=ctx_o, ctx_scanner=ctx_s, k_done=k_done, code=code,
                mac_offerer=mac(k_done, L(b"offerer accept") + t), mac_scanner=mac(k_done, L(b"scanner done") + t))


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(os.path.abspath(__file__)), "pair-v1.json")
    with tempfile.TemporaryDirectory() as tmp:
        iko_pem, iko_priv, iko_pub = genkey(tmp, "ik_offerer")
        iks_pem, iks_priv, iks_pub = genkey(tmp, "ik_scanner")
        _, _, leafo_pub = genkey(tmp, "leaf_offerer")
        _, _, leafs_pub = genkey(tmp, "leaf_scanner")
        base = dict(ps=bytes(range(0x40, 0x60)), pid=bytes(range(0x10, 0x20)), nonce=bytes(range(0xA0, 0xC0)), exp=bytes(range(0x20)),
                    idO="11111111-1111-4111-8111-111111111111", idS="22222222-2222-4222-8222-222222222222",
                    ikO=bytes.fromhex(iko_pub), ikS=bytes.fromhex(iks_pub), leafO=bytes.fromhex(leafo_pub), leafS=bytes.fromhex(leafs_pub))
        v = compute(base)
        sig_o, sig_s = sign(tmp, iko_pem, v["ctx_offerer"]), sign(tmp, iks_pem, v["ctx_scanner"])
        assert verify(tmp, iko_pem, v["ctx_offerer"], sig_o) and verify(tmp, iks_pem, v["ctx_scanner"], sig_s)
        assert not verify(tmp, iko_pem, v["ctx_scanner"], sig_o), "role separation"

        flip = lambda x: bytes([x[0] ^ 1]) + x[1:]
        negatives = []
        for name, over in [("ps", dict(ps=flip(base["ps"]))), ("pid", dict(pid=flip(base["pid"]))), ("nonce", dict(nonce=flip(base["nonce"]))),
                           ("exporter", dict(exp=flip(base["exp"]))), ("idS", dict(idS="33333333-3333-4333-8333-333333333333")),
                           ("idO", dict(idO="44444444-4444-4444-8444-444444444444")), ("ikS", dict(ikS=bytes.fromhex(iko_pub))),
                           ("ikO", dict(ikO=bytes.fromhex(iks_pub))), ("leafS", dict(leafS=bytes.fromhex(leafo_pub))),
                           ("leafO", dict(leafO=bytes.fromhex(leafs_pub)))]:
            p = dict(base); p.update(over)
            w = compute(p)
            assert w["binder"] != v["binder"] or name in ("ikO", "idO"), name   # the binder does not cover the offerer identity
            assert not verify(tmp, iko_pem, w["ctx_offerer"], sig_o) and not verify(tmp, iks_pem, w["ctx_scanner"], sig_s), name
            assert w["mac_offerer"] != v["mac_offerer"] and w["mac_scanner"] != v["mac_scanner"], name
            negatives.append(dict(name=name, overrides={k: (x.hex() if isinstance(x, bytes) else x) for k, x in over.items()},
                                  binder_hex=w["binder"].hex(), transcript_hex=w["transcript"].hex(), mac_offerer_hex=w["mac_offerer"].hex(),
                                  offerer_signature_valid=False, scanner_signature_valid=False))

        doc = dict(
            format="telun pair-v1 test vectors", version=1, spec="docs/architecture/security/tls13/pairing-tls.md draft 1 section 3",
            warning="TEST KEYS ONLY. Never use these keys or signatures for anything else.",
            inputs=dict(ps_hex=base["ps"].hex(), pid_hex=base["pid"].hex(), nonce_hex=base["nonce"].hex(), exporter_hex=base["exp"].hex(),
                        id_offerer=base["idO"], id_scanner=base["idS"], ik_offerer_pub_hex=iko_pub, ik_offerer_priv_hex=iko_priv,
                        ik_scanner_pub_hex=iks_pub, ik_scanner_priv_hex=iks_priv, leaf_offerer_pub_hex=leafo_pub, leaf_scanner_pub_hex=leafs_pub),
            expected=dict(k_bind_hex=v["k_bind"].hex(), binder_hex=v["binder"].hex(), transcript_hex=v["transcript"].hex(),
                          ctx_offerer_hex=v["ctx_offerer"].hex(), ctx_scanner_hex=v["ctx_scanner"].hex(), k_done_hex=v["k_done"].hex(),
                          code="%06d" % v["code"], mac_offerer_hex=v["mac_offerer"].hex(), mac_scanner_hex=v["mac_scanner"].hex(),
                          sig_offerer_hex=sig_o.hex(), sig_scanner_hex=sig_s.hex()),
            negative=negatives)
        open(out, "w").write(json.dumps(doc, indent=2) + "\n")
        print(f"wrote {out}: code {doc['expected']['code']}, {len(negatives)} negative cases, verified with {OPENSSL}")


if __name__ == "__main__":
    main()
