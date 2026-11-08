#!/usr/bin/env python3
"""Independent reference for QR Pairing v1 (docs/QR_PAIRING_V1.md §3-§5). Python standard library only:
P-256, ECDH, ECDSA (fixed test nonce), AES-256-GCM, HKDF-SHA-256 and the TLV transcript are written out
here, so the shared vectors do not come from either platform's crypto library (CryptoKit, JCA).

    python3 -I protocol/tools/qr_pairing_v1_reference.py > protocol/test-vectors/qr-pairing-v1.json

Never use this code outside test-vector generation: it is not constant time and the ECDSA nonce is fixed.
"""
import base64
import hashlib
import hmac
import json
import sys

# ---------------------------------------------------------------- P-256 (FIPS 186-4 D.1.2.3)
P = 0xFFFFFFFF00000001000000000000000000000000FFFFFFFFFFFFFFFFFFFFFFFF
A = P - 3
B = 0x5AC635D8AA3A93E7B3EBBD55769886BC651D06B0CC53B0F63BCE3C3E27D2604B
N = 0xFFFFFFFF00000000FFFFFFFFFFFFFFFFBCE6FAADA7179E84F3B9CAC2FC632551
G = (0x6B17D1F2E12C4247F8BCE6E563A440F277037D812DEB33A0F4A13945D898C296,
     0x4FE342E2FE1A7F9B8EE7EB4A7C0F9E162BCE33576B315ECECBB6406837BF51F5)


def on_curve(pt):
    x, y = pt
    return 0 <= x < P and 0 <= y < P and (y * y - (x * x * x + A * x + B)) % P == 0


def add(p1, p2):
    if p1 is None:
        return p2
    if p2 is None:
        return p1
    if p1[0] == p2[0] and (p1[1] + p2[1]) % P == 0:
        return None
    if p1 == p2:
        lam = (3 * p1[0] * p1[0] + A) * pow(2 * p1[1], -1, P) % P
    else:
        lam = (p2[1] - p1[1]) * pow(p2[0] - p1[0], -1, P) % P
    x = (lam * lam - p1[0] - p2[0]) % P
    return x, (lam * (p1[0] - x) - p1[1]) % P


def mul(k, pt):
    result = None
    while k:
        if k & 1:
            result = add(result, pt)
        pt = add(pt, pt)
        k >>= 1
    return result


def x963(pt):
    return b"\x04" + pt[0].to_bytes(32, "big") + pt[1].to_bytes(32, "big")


def decode_point(raw):
    """§5.2 point validation: 65 bytes, prefix 0x04, coordinates < p, on the curve (never infinity)."""
    if len(raw) != 65 or raw[0] != 4:
        return None
    pt = (int.from_bytes(raw[1:33], "big"), int.from_bytes(raw[33:], "big"))
    return pt if on_curve(pt) else None


def point_with_small_x():
    """The valid point with the smallest x (x = 0 on P-256): x + p still fits in 32 bytes."""
    x = 0
    while True:
        rhs = (x * x * x + A * x + B) % P
        y = pow(rhs, (P + 1) // 4, P)  # p = 3 (mod 4)
        if y * y % P == rhs:
            return x, y
        x += 1


def point_with_small_y():
    """A valid point with a small y, so y + p still fits in 32 bytes. For y = 1, 2, ... it takes the cubic
    x^3 + ax + (b - y^2) and returns its root when gcd(f, x^p - x) has degree 1 (exactly one root)."""
    def trim(a):
        while a and a[-1] == 0:
            a.pop()
        return a

    def reduce(a, f):
        a = a[:]
        while len(a) >= len(f):
            c, shift = a[-1] * pow(f[-1], -1, P) % P, len(a) - len(f)
            for i, fi in enumerate(f):
                a[shift + i] = (a[shift + i] - c * fi) % P
            trim(a)
        return a

    def mulmod(a, b, f):
        r = [0] * (len(a) + len(b) - 1) if a and b else []
        for i, ai in enumerate(a):
            for j, bj in enumerate(b):
                r[i + j] = (r[i + j] + ai * bj) % P
        return reduce(trim(r), f)

    y = 1
    while True:
        f = [(B - y * y) % P, A, 0, 1]
        g, base, e = [1], [0, 1], P
        while e:
            if e & 1:
                g = mulmod(g, base, f)
            base, e = mulmod(base, base, f), e >> 1
        g = g + [0] * (2 - len(g))
        g[1] = (g[1] - 1) % P
        a, b = f, trim(g)
        while b:
            a, b = b, reduce(a, b)
        if len(a) == 2:
            x = -a[0] * pow(a[1], -1, P) % P
            assert on_curve((x, y))
            return x, y
        y += 1


def ecdh_x(private, peer_raw):
    peer = decode_point(peer_raw)
    assert peer is not None
    shared = mul(private, peer)
    assert shared is not None
    z = shared[0].to_bytes(32, "big")
    assert z != bytes(32)
    return z


def der_int(v):
    raw = v.to_bytes((v.bit_length() + 7) // 8 or 1, "big")
    if raw[0] & 0x80:
        raw = b"\x00" + raw
    return b"\x02" + bytes([len(raw)]) + raw


def ecdsa_sign_fixed_k(private, message, k):
    """ECDSA-P256-SHA256 with a FIXED nonce: deterministic test signatures only."""
    h = int.from_bytes(hashlib.sha256(message).digest(), "big")
    r = mul(k, G)[0] % N
    s = pow(k, -1, N) * (h + r * private) % N
    if s > N // 2:  # low-S form, accepted by every verifier
        s = N - s
    body = der_int(r) + der_int(s)
    return b"\x30" + bytes([len(body)]) + body


def ecdsa_verify(public_raw, message, der):
    pub = decode_point(public_raw)
    assert der[0] == 0x30 and der[1] == len(der) - 2
    rl = der[3]
    r = int.from_bytes(der[4:4 + rl], "big")
    s = int.from_bytes(der[4 + rl + 2:], "big")
    h = int.from_bytes(hashlib.sha256(message).digest(), "big")
    w = pow(s, -1, N)
    pt = add(mul(h * w % N, G), mul(r * w % N, pub))
    return pt is not None and pt[0] % N == r


# ---------------------------------------------------------------- AES-256-GCM (FIPS 197, SP 800-38D)
SBOX = [0] * 256


def _init_sbox():
    p = q = 1
    while True:
        p = p ^ ((p << 1) & 0xFF) ^ (0x1B if p & 0x80 else 0)
        q ^= q << 1
        q ^= q << 2
        q ^= q << 4
        q &= 0xFF
        if q & 0x80:
            q ^= 0x09
        x = q ^ (q << 1 | q >> 7) ^ (q << 2 | q >> 6) ^ (q << 3 | q >> 5) ^ (q << 4 | q >> 4)
        SBOX[p] = (x ^ 0x63) & 0xFF
        if p == 1:
            break
    SBOX[0] = 0x63


_init_sbox()


def xtime(b):
    return ((b << 1) ^ 0x1B) & 0xFF if b & 0x80 else b << 1


def expand_key(key):
    words = [list(key[i:i + 4]) for i in range(0, 32, 4)]
    rcon = 1
    for i in range(8, 60):
        t = list(words[i - 1])
        if i % 8 == 0:
            t = [SBOX[b] for b in t[1:] + t[:1]]
            t[0] ^= rcon
            rcon = xtime(rcon)
        elif i % 8 == 4:
            t = [SBOX[b] for b in t]
        words.append([a ^ b for a, b in zip(words[i - 8], t)])
    return [sum(words[r * 4:r * 4 + 4], []) for r in range(15)]


def aes_block(round_keys, block):
    s = [b ^ k for b, k in zip(block, round_keys[0])]
    for r in range(1, 15):
        s = [SBOX[b] for b in s]
        s = [s[(i + 4 * (i % 4)) % 16] for i in range(16)]  # ShiftRows (column-major state)
        if r != 14:
            mixed = []
            for c in range(4):
                a = s[4 * c:4 * c + 4]
                e = a[0] ^ a[1] ^ a[2] ^ a[3]
                mixed += [a[i] ^ e ^ xtime(a[i] ^ a[(i + 1) % 4]) for i in range(4)]
            s = mixed
        s = [b ^ k for b, k in zip(s, round_keys[r])]
    return bytes(s)


def gf_mul(x, y):
    r = 0x00
    R = 0xE1 << 120
    for i in range(127, -1, -1):
        if (y >> i) & 1:
            r ^= x
        x = (x >> 1) ^ R if x & 1 else x >> 1
    return r


def ghash(h, aad, ct):
    def blocks(d):
        d = d + bytes(-len(d) % 16)
        return [int.from_bytes(d[i:i + 16], "big") for i in range(0, len(d), 16)]
    y = 0
    for b in blocks(aad) + blocks(ct) + [(len(aad) * 8 << 64) | len(ct) * 8]:
        y = gf_mul(y ^ b, h)
    return y


def aes_gcm_seal(key, iv, aad, plaintext):
    assert len(key) == 32 and len(iv) == 12
    rk = expand_key(key)
    h = int.from_bytes(aes_block(rk, bytes(16)), "big")
    j0 = iv + b"\x00\x00\x00\x01"
    out = bytearray()
    for i in range(0, len(plaintext), 16):
        ctr = iv + (2 + i // 16).to_bytes(4, "big")
        ks = aes_block(rk, ctr)
        out += bytes(a ^ b for a, b in zip(plaintext[i:i + 16], ks))
    s = ghash(h, aad, bytes(out))
    tag = (s ^ int.from_bytes(aes_block(rk, j0), "big")).to_bytes(16, "big")
    return bytes(out) + tag


# ---------------------------------------------------------------- §4.2 transcript, §5 key schedule
LABEL = b"bridgey-qr1"


def item(tag, value):
    assert len(value) <= 0xFFFF
    return bytes([tag]) + len(value).to_bytes(2, "big") + value


def sha(*parts):
    return hashlib.sha256(b"".join(parts)).digest()


def hkdf_extract(salt, ikm):
    return hmac.new(salt, ikm, hashlib.sha256).digest()


def hkdf_expand(prk, info, length):
    out, t, i = b"", b"", 1
    while len(out) < length:
        t = hmac.new(prk, t + info + bytes([i]), hashlib.sha256).digest()
        out += t
        i += 1
    return out[:length]


def expand_label(secret, label, context, length):
    full = LABEL + b" " + label.encode()
    info = length.to_bytes(2, "big") + bytes([len(full)]) + full + bytes([len(context)]) + context
    return hkdf_expand(secret, info, length)


def derive_secret(secret, label, th):
    return expand_label(secret, label, th, 32)


EMPTY = sha(b"")


def mac(key, data):
    return hmac.new(key, data, hashlib.sha256).digest()


def b64(d):
    return base64.b64encode(d).decode()


def b64url(d):
    return base64.urlsafe_b64encode(d).rstrip(b"=").decode()


def uuid_bytes(s):
    return bytes.fromhex(s.replace("-", ""))


def main():
    # Fixed inputs (test only).
    ps = bytes(range(0x10, 0x30))
    pid = bytes(range(0xA0, 0xB0))
    hsid = "3f2c9e1a-7b4d-4c8e-9a21-5d6e7f809a1b"
    mac_id = "ff185f1a-3937-46c7-af02-a48265daecbf"
    phone_id = "25b15cab-0d4e-4b7a-8c3f-1a2b3c4d5e6f"
    mac_name = "MacBook Air".encode()
    phone_name = "Galaxy S23 Ultra".encode()
    sk_m = 0x1F2E3D4C5B6A79880F1E2D3C4B5A69788796A5B4C3D2E1F00112233445566778
    sk_p = 0x2A3B4C5D6E7F8091A2B3C4D5E6F708192A3B4C5D6E7F8091A2B3C4D5E6F70819
    e_p = 0x0102030405060708090A0B0C0D0E0F101112131415161718191A1B1C1D1E1F20
    e_m = 0x2122232425262728292A2B2C2D2E2F303132333435363738393A3B3C3D3E3F40
    k_sig_m = 0x5555555555555555555555555555555555555555555555555555555555555555
    k_sig_p = 0x6666666666666666666666666666666666666666666666666666666666666666
    n_p = bytes(range(0x40, 0x60))
    n_m = bytes(range(0x60, 0x80))

    ik_m, ik_p = x963(mul(sk_m, G)), x963(mul(sk_p, G))
    ep_pub, em_pub = x963(mul(e_p, G)), x963(mul(e_m, G))
    mid = uuid_bytes(mac_id)
    mfp = sha(ik_m)

    uri = f"bridgey://pair?v=1&p={b64url(pid)}&s={b64url(ps)}&m={b64url(mid)}&f={b64url(mfp)}"

    ctx = item(0x01, LABEL) + item(0x02, b"\x01") + item(0x03, pid) + item(0x04, mid) + item(0x05, mfp) \
        + item(0x06, hsid.encode())

    es = hkdf_extract(bytes(32), ps)
    binder_key = derive_secret(es, "init binder", EMPTY)
    binder_fin = expand_label(binder_key, "finished", b"", 32)
    t1_prime = item(0x10, ep_pub) + item(0x11, n_p)
    binder = mac(binder_fin, sha(ctx, t1_prime))
    t1 = t1_prime + item(0x12, binder)

    z = ecdh_x(e_m, ep_pub)
    assert z == ecdh_x(e_p, em_pub)
    hs = hkdf_extract(derive_secret(es, "derived", EMPTY), z)
    t2 = item(0x20, em_pub) + item(0x21, n_m)
    th2 = sha(ctx, t1, t2)
    keys = {}
    for d in ("m2p", "p2m"):
        secret = derive_secret(hs, f"{d} hs", th2)
        keys[d] = {
            "hs": secret,
            "key": expand_label(secret, "key", b"", 32),
            "iv": expand_label(secret, "iv", b"", 12),
            "finished": expand_label(secret, "finished", b"", 32),
        }
    ms = hkdf_extract(derive_secret(hs, "derived", EMPTY), bytes(32))

    id_m = item(0x30, mac_id.encode()) + item(0x31, mac_name) + item(0x32, ik_m)
    sig_m_input = b"bridgey-qr1 mac signature\x00" + sha(ctx, t1, t2, id_m)
    sig_m_der = ecdsa_sign_fixed_k(sk_m, sig_m_input, k_sig_m)
    assert ecdsa_verify(ik_m, sig_m_input, sig_m_der)
    sig_m = item(0x33, sig_m_der)
    fin_m = mac(keys["m2p"]["finished"], sha(ctx, t1, t2, id_m, sig_m))
    t3 = id_m + sig_m + item(0x34, fin_m)
    record_m3 = aes_gcm_seal(keys["m2p"]["key"], keys["m2p"]["iv"], b"bridgey-qr1 mac_auth" + pid, t3)

    id_p = item(0x40, phone_id.encode()) + item(0x41, phone_name) + item(0x42, ik_p) + item(0x45, b"android")
    sig_p_input = b"bridgey-qr1 phone signature\x00" + sha(ctx, t1, t2, t3, id_p)
    sig_p_der = ecdsa_sign_fixed_k(sk_p, sig_p_input, k_sig_p)
    assert ecdsa_verify(ik_p, sig_p_input, sig_p_der)
    sig_p = item(0x43, sig_p_der)
    fin_p = mac(keys["p2m"]["finished"], sha(ctx, t1, t2, t3, id_p, sig_p))
    t4 = id_p + sig_p + item(0x44, fin_p)
    record_m4 = aes_gcm_seal(keys["p2m"]["key"], keys["p2m"]["iv"], b"bridgey-qr1 phone_auth" + pid, t4)

    th4 = sha(ctx, t1, t2, t3, t4)
    done_m = mac(derive_secret(ms, "m2p done", th4), th4)
    t5 = item(0x50, done_m)
    done_p = mac(derive_secret(ms, "p2m done", th4), sha(ctx, t1, t2, t3, t4, t5))
    check = int.from_bytes(expand_label(ms, "display check", th4, 4), "big") % 1_000_000
    session_key = derive_secret(ms, "v1 session key", th4)
    sid = bytearray(expand_label(ms, "v1 session id", th4, 16))
    sid[6] = (sid[6] & 0x0F) | 0x40
    sid[8] = (sid[8] & 0x3F) | 0x80
    sh = sid.hex()
    session_id = f"{sh[:8]}-{sh[8:12]}-{sh[12:16]}-{sh[16:20]}-{sh[20:]}"

    # A known-answer check of the AES-GCM written here (SP 800-38D / McGrew-Viega test case 16 key).
    kat_key = bytes.fromhex("feffe9928665731c6d6a8f9467308308feffe9928665731c6d6a8f9467308308")
    kat = aes_gcm_seal(kat_key, bytes.fromhex("cafebabefacedbaddecaf888"), bytes.fromhex(
        "feedfacedeadbeeffeedfacedeadbeefabaddad2"), bytes.fromhex(
        "d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a721c3c0c95956809532fcf0e2449a6b525"
        "b16aedf5aa0de657ba637b39"))
    assert kat[-16:].hex() == "76fc6ece0f4e1768cddf8853bb2d551b", "AES-GCM known answer failed"

    p = (G[0], G[1])
    off_curve = x963((p[0], (p[1] + 1) % P))
    invalid_points = {
        "offCurve": b64(off_curve),
        "xNotReduced": b64(b"\x04" + P.to_bytes(32, "big") + p[1].to_bytes(32, "big")),
        "compressed": b64(b"\x02" + p[0].to_bytes(32, "big")),
        "wrongPrefix": b64(b"\x05" + x963(p)[1:]),
        "short": b64(x963(p)[:64]),
        "allZero": b64(bytes(65)),
    }
    # B-1: valid points whose coordinate is sent as c + p. Only a range check (x, y < p) rejects these;
    # the reduced twins below are on the curve and must be accepted.
    small_x, small_y = point_with_small_x(), point_with_small_y()
    reduced_twins = {"xPlusP": b64(x963(small_x)), "yPlusP": b64(x963(small_y))}
    invalid_points["xPlusP"] = b64(b"\x04" + (small_x[0] + P).to_bytes(32, "big") + small_x[1].to_bytes(32, "big"))
    invalid_points["yPlusP"] = b64(b"\x04" + small_y[0].to_bytes(32, "big") + (small_y[1] + P).to_bytes(32, "big"))
    for raw in invalid_points.values():
        assert decode_point(base64.b64decode(raw)) is None
    for raw in reduced_twins.values():
        assert decode_point(base64.b64decode(raw)) is not None

    vector = {
        "description": "QR Pairing v1 shared vector (docs/QR_PAIRING_V1.md §3-§5). Generated by "
                       "protocol/tools/qr_pairing_v1_reference.py, Python stdlib only. Signatures use a fixed "
                       "test nonce; implementations verify them and recompute everything else.",
        "inputs": {
            "ps": b64(ps), "pid": b64(pid), "hsid": hsid, "macDeviceId": mac_id, "phoneDeviceId": phone_id,
            "macName": mac_name.decode(), "phoneName": phone_name.decode(),
            "macIdentityKey": b64(ik_m), "phoneIdentityKey": b64(ik_p),
            "phoneEphemeralPrivate": b64(e_p.to_bytes(32, "big")),
            "macEphemeralPrivate": b64(e_m.to_bytes(32, "big")),
            "phoneNonce": b64(n_p), "macNonce": b64(n_m),
            "macSignature": b64(sig_m_der), "phoneSignature": b64(sig_p_der),
        },
        "expected": {
            "uri": uri, "mid": b64(mid), "mfp": b64(mfp),
            "phoneEphemeralKey": b64(ep_pub), "macEphemeralKey": b64(em_pub),
            "ctx": b64(ctx), "es": b64(es), "binderKey": b64(binder_key), "binder": b64(binder),
            "t1": b64(t1), "z": b64(z), "hs": b64(hs), "t2": b64(t2), "th2": b64(th2),
            "m2pHandshakeSecret": b64(keys["m2p"]["hs"]), "p2mHandshakeSecret": b64(keys["p2m"]["hs"]),
            "m2pKey": b64(keys["m2p"]["key"]), "m2pIv": b64(keys["m2p"]["iv"]),
            "m2pFinishedKey": b64(keys["m2p"]["finished"]),
            "p2mKey": b64(keys["p2m"]["key"]), "p2mIv": b64(keys["p2m"]["iv"]),
            "p2mFinishedKey": b64(keys["p2m"]["finished"]),
            "ms": b64(ms),
            "macSignatureInput": b64(sig_m_input), "t3": b64(t3), "macAuthRecord": b64(record_m3),
            "phoneSignatureInput": b64(sig_p_input), "t4": b64(t4), "phoneAuthRecord": b64(record_m4),
            "th4": b64(th4), "doneMac": b64(done_m), "donePhone": b64(done_p),
            "checkCode": check, "sessionKey": b64(session_key), "sessionId": session_id,
        },
        "invalidPoints": invalid_points,
        "reducedTwins": reduced_twins,
    }
    json.dump(vector, sys.stdout, indent=2)
    sys.stdout.write("\n")


if __name__ == "__main__":
    main()
