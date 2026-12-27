#!/usr/bin/env python3 -I
"""Generates tls-auth-v3.json: shared test vectors for the `tls.auth` signed context (wire.md draft 3, section 5; draft 2 added `version`, draft 3 the purpose byte).

Run once to (re)create the vectors; the committed JSON is the reference. The context bytes are deterministic. ECDSA signatures are
not (random k), so the signatures in the JSON are fixed once and every implementation must (a) rebuild the context from the listed
components, compare it with `ctx_hex`, and (b) verify the stored signature. The script itself verifies with OpenSSL, an independent
implementation. TEST KEYS ONLY: they are published in the JSON and must never be used for anything else.

usage: generate.py [out.json]   (needs python3 and the openssl CLI; set OPENSSL to override /opt/homebrew/bin/openssl)
"""
import hashlib, json, os, re, struct, subprocess, sys, tempfile

OPENSSL = os.environ.get("OPENSSL", "/opt/homebrew/bin/openssl")


def run(*a, **k):
    return subprocess.run(a, check=True, capture_output=True, **k).stdout


def genkey(tmp, name):
    pem = os.path.join(tmp, name + ".pem")
    run(OPENSSL, "ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", pem)
    text = run(OPENSSL, "ec", "-in", pem, "-text", "-noout").decode()
    priv = re.search(r"priv:\s*((?:[0-9a-f:\s])+?)pub:", text, re.S).group(1)
    priv = re.sub(r"[^0-9a-f]", "", priv).lstrip("0").rjust(64, "0")[-64:]
    pub = re.search(r"pub:\s*((?:[0-9a-f:\s])+?)ASN1", text, re.S).group(1)
    pub = re.sub(r"[^0-9a-f]", "", pub)
    assert len(pub) == 130 and pub.startswith("04")
    return pem, priv, pub


def L(b):  # u32 big endian length prefix
    return struct.pack(">I", len(b)) + b


def H(b):
    return hashlib.sha256(b).digest()


def ctx(role, dialer_id, acceptor_id, leaf_d, leaf_a, ik_d, ik_a, exporter, version=1, purpose=1):
    return (L(b"telun-tls-auth-v1") + L(bytes([version])) + L(bytes([purpose])) + L(role.encode()) + L(dialer_id.encode()) + L(acceptor_id.encode())
            + L(H(leaf_d)) + L(H(leaf_a)) + L(H(ik_d)) + L(H(ik_a)) + L(exporter))


def sign(tmp, pem, data):
    f = os.path.join(tmp, "d.bin"); open(f, "wb").write(data)
    return run(OPENSSL, "dgst", "-sha256", "-sign", pem, f)


def verify(tmp, pem, data, sig):
    f = os.path.join(tmp, "d.bin"); open(f, "wb").write(data)
    s = os.path.join(tmp, "s.bin"); open(s, "wb").write(sig)
    pub = os.path.join(tmp, "pub.pem")
    open(pub, "wb").write(run(OPENSSL, "ec", "-in", pem, "-pubout"))
    r = subprocess.run([OPENSSL, "dgst", "-sha256", "-verify", pub, "-signature", s, f], capture_output=True)
    return r.returncode == 0


def frame(ftype, body):
    return struct.pack(">I", len(body) + 1) + bytes([ftype]) + body


def lp16(b):
    return struct.pack(">H", len(b)) + b


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(os.path.abspath(__file__)), "tls-auth-v3.json")
    with tempfile.TemporaryDirectory() as tmp:
        ikd_pem, ikd_priv, ikd_pub = genkey(tmp, "ik_dialer")
        ika_pem, ika_priv, ika_pub = genkey(tmp, "ik_acceptor")
        _, _, leafd_pub = genkey(tmp, "leaf_dialer")
        _, _, leafa_pub = genkey(tmp, "leaf_acceptor")
        # fixed, recognisable, not random: 32 bytes counting up
        exporter = bytes(range(0x20))
        base = dict(dialer_id="phone-0001", acceptor_id="mac-0001",
                    leaf_d=bytes.fromhex(leafd_pub), leaf_a=bytes.fromhex(leafa_pub),
                    ik_d=bytes.fromhex(ikd_pub), ik_a=bytes.fromhex(ika_pub), exporter=exporter)

        def c(role, **over):
            p = dict(base); p.update(over)
            return ctx(role, p["dialer_id"], p["acceptor_id"], p["leaf_d"], p["leaf_a"], p["ik_d"], p["ik_a"], p["exporter"], p.get("version", 1), p.get("purpose", 1))

        ctx_acc, ctx_dia = c("acceptor"), c("dialer")
        sig_acc, sig_dia = sign(tmp, ika_pem, ctx_acc), sign(tmp, ikd_pem, ctx_dia)
        assert verify(tmp, ika_pem, ctx_acc, sig_acc) and verify(tmp, ikd_pem, ctx_dia, sig_dia)

        flip = lambda b: bytes([b[0] ^ 1]) + b[1:]
        mutations = [  # (name, role the stored signature belongs to, mutated context override)
            ("wrong_role_acceptor_signature_checked_as_dialer", "acceptor", dict(role="dialer")),
            ("wrong_role_dialer_signature_checked_as_acceptor", "dialer", dict(role="acceptor")),
            ("exporter_one_bit", None, dict(exporter=flip(exporter))),
            ("version_changed", None, dict(version=2)),
            ("purpose_changed", None, dict(purpose=2)),
            ("dialer_id_changed", None, dict(dialer_id="phone-0002")),
            ("acceptor_id_changed", None, dict(acceptor_id="mac-0002")),
            ("leaf_dialer_changed", None, dict(leaf_d=bytes.fromhex(leafa_pub))),
            ("leaf_acceptor_changed", None, dict(leaf_a=bytes.fromhex(leafd_pub))),
            ("ik_dialer_changed", None, dict(ik_d=bytes.fromhex(ika_pub))),
            ("ik_acceptor_changed", None, dict(ik_a=bytes.fromhex(ikd_pub))),
        ]
        negatives = []
        for name, only, over in mutations:
            for role, sig in (("acceptor", sig_acc), ("dialer", sig_dia)):
                if only and only != role:
                    continue
                o = dict(over); r = o.pop("role", role)
                data = c(r, **o)
                assert not verify(tmp, ika_pem if role == "acceptor" else ikd_pem, data, sig), name
                negatives.append(dict(name=f"{name}/{role}_signature", signer_role=role, checked_role=r,
                                      overrides={k: (v.hex() if isinstance(v, bytes) else str(v) if isinstance(v, int) else v) for k, v in o.items()},
                                      ctx_hex=data.hex(), signature_hex=sig.hex(), expected_valid=False))

        doc = dict(
            format="telun tls.auth test vectors", version=3, spec="docs/architecture/security/tls13/wire.md draft 3 section 5",
            warning="TEST KEYS ONLY. Never use these keys or signatures for anything else.",
            encoding=dict(purpose="1 byte; 1 = control (the only value of the first release)", L="u32 big endian length followed by the bytes", H="SHA-256", point="uncompressed X9.63 04||X||Y",
                          signature="DER ECDSA P-256 over SHA-256 of the context bytes (randomised; verify, do not compare)",
                          ctx="L('telun-tls-auth-v1') L(version) L(purpose) L(role) L(dialerId) L(acceptorId) L(H(leaf_dialer)) L(H(leaf_acceptor)) L(H(IK_dialer)) L(H(IK_acceptor)) L(exporter)"),
            inputs=dict(dialer_id=base["dialer_id"], acceptor_id=base["acceptor_id"], exporter_hex=exporter.hex(),
                        leaf_dialer_pub_hex=leafd_pub, leaf_acceptor_pub_hex=leafa_pub,
                        ik_dialer_priv_hex=ikd_priv, ik_dialer_pub_hex=ikd_pub, ik_acceptor_priv_hex=ika_priv, ik_acceptor_pub_hex=ika_pub),
            frames=dict(
                hello_hex=frame(1, bytes([1]) + lp16(base["dialer_id"].encode()) + lp16(base["acceptor_id"].encode())).hex(),
                auth_acceptor_hex=frame(2, sig_acc).hex(), auth_dialer_hex=frame(3, sig_dia).hex(), ok_hex=frame(4, b"").hex(),
                note="frame = u32 length of (type+body) || u8 type || body; hello body = version(1) || u16-prefixed dialerId || u16-prefixed acceptorId"),
            positive=[dict(name="acceptor_signature", signer_role="acceptor", ctx_hex=ctx_acc.hex(), signature_hex=sig_acc.hex(), expected_valid=True),
                      dict(name="dialer_signature", signer_role="dialer", ctx_hex=ctx_dia.hex(), signature_hex=sig_dia.hex(), expected_valid=True)],
            negative=negatives)
        open(out, "w").write(json.dumps(doc, indent=2) + "\n")
        print(f"wrote {out}: 2 positive, {len(negatives)} negative cases, verified with {OPENSSL}")


if __name__ == "__main__":
    main()
