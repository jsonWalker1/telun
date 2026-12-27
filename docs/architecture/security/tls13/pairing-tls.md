# QR pairing over TLS 1.3 (`pair-v1`, draft 1, 2026-12-13)

Status: **implemented** (TLS-only since the clean cut; the developer switch is gone), owner decisions of 2026-12-13 (QR over TLS, exporter plus
application authentication, shared port with ALPN, pin lifecycle without a tentative pin). It replaced the QR v1 SIGMA-I
handshake of the removed V1 transport ([../../../QR_PAIRING_V1.md](../../../QR_PAIRING_V1.md), whose QR payload and trust rules still apply) and refines [pairing.md](pairing.md) §3.2.
**A new cryptographic composition: it needs the human cryptographic review before wider use** (decisions.md, M12).

## 1. What stays from QR v1

The QR payload is unchanged: `pid` (16 B), `ps` (32 B one-time secret), `mid` (the Mac's deviceId), `mfp = SHA-256(Mac identity
public key, X9.63)`. The offer lifecycle is unchanged: one active offer per Mac, in memory, 120 s, cancelled by sleep, screen lock,
identity change and Forget of a repair target; `ps` never leaves memory and is never logged. The trust rules of QR §6.4 (who may
pair, repair of a phone, compare-and-set pin write) are unchanged.

## 2. Transport

TLS 1.3 to the Mac's TLS port, ALPN **`telun-pair/1`**, required after the handshake (a Conscrypt acceptor completes without a
protocol when nothing matches). Both ends use throw-away leaves and accept any certificate: **TLS authenticates nothing here**.
The Mac accepts `telun-pair/1` only while an offer is active. Framing: one JSON object per line (`\n`), at most 4096 bytes;
binary fields are standard base64. Unknown fields are ignored; a missing or malformed field fails the attempt.

Per connection both ends compute:
- `exp` = TLS exporter, label `EXPORTER-telun-pair-v1`, **no context** (macOS returns nil for an empty context), 32 bytes;
- `H(leafS)`, `H(leafO)` = SHA-256 of the scanner's (phone) and the offerer's (Mac) leaf public key, X9.63.

## 3. Keys and transcript

`idO` and `idS` are deviceIds as lowercase UUID text (canonical form; the phone derives `idO` from `mid`, the Mac lowercases its
stored id and refuses an `idS` in another form, PV1-5). `L(x)` = u32 big-endian length ‖ x. `H` = SHA-256. `HKDF` = HKDF-SHA-256 (RFC 5869). `HMAC` = HMAC-SHA-256.

```
K_bind = HKDF(ikm = ps, salt = pid, info = "telun-pair-v1 binder", 32)
K_done = HKDF(ikm = ps, salt = exp, info = "telun-pair-v1 done",   32)
B      = L("telun-pair-v1 bind") ‖ L(pid) ‖ L(nonce) ‖ L(idS) ‖ L(H(IK_S)) ‖ L(H(leafS)) ‖ L(H(leafO)) ‖ L(exp)
binder = HMAC(K_bind, B)
T      = L(pid) ‖ L(nonce) ‖ L(binder) ‖ L(idO) ‖ L(idS) ‖ L(H(IK_O)) ‖ L(H(IK_S)) ‖ L(H(leafO)) ‖ L(H(leafS)) ‖ L(exp)
ctx(r) = L("telun-pair-v1") ‖ L(r) ‖ T                      r = "offerer" | "scanner"
SIG_O  = ECDSA-P256-SHA256(IK_O, ctx("offerer"))            DER
SIG_S  = ECDSA-P256-SHA256(IK_S, ctx("scanner"))            DER
code   = u32be(HMAC(K_done, L("code") ‖ T)[0..4]) mod 1 000 000, shown as 6 digits
MAC_O  = HMAC(K_done, L("offerer accept") ‖ T)
MAC_S  = HMAC(K_done, L("scanner done") ‖ T)
```

The scanner's identity travels in the first message so that **both signatures cover both identity keys and both deviceIds**
(no unknown-key share), and the binder covers the scanner identity, `pid`, the nonce, both leaves and the exporter (a relay over two
TLS connections has a different `exp` and different leaves on each leg, so binder, signatures and MACs all fail). Labels differ from
`telun-tls-auth-v1` and from every QR v1 label.

## 4. Messages (scanner = phone dials, offerer = Mac)

| # | Direction | `kind` | Fields | Receiver checks, in order |
|---|---|---|---|---|
| 1 | S → O | `pair.bind` | `v`=1, `pid`, `nonce` (32 B), `idS`, `ikS` (X9.63), `nameS` (1–64 B UTF-8), `platform` (`android`), `binder` | an active offer; `pid` equal in constant time; `binder` equal in constant time. **Failure: close, nothing sent, the offer survives** (counted per source). Then `ikS` a valid P-256 point, `idS` a UUID and not `idO`. Then the offer is LOCKED to this connection (a second `pair.bind` gets `pair.reject busy`). |
| 2 | O → S | `pair.offerer` | `v`, `idO`, `ikO`, `nameO`, `sig` = SIG_O | `H(ikO) == mfp`, `idO` is `mid` as lowercase UUID text, `ikO` a valid point, `sig` valid. Failure: "This is not the Mac you scanned", close. |
| 3 | S → O | `pair.scanner` | `v`, `sig` = SIG_S | `sig` valid over `ctx("scanner")` with `ikS` from 1. Then the trust rules of QR §6.4 for `idS`/`ikS` (new pin, repair of this phone, or refuse). The Mac shows Accept with `code`; the phone shows "Click Accept on <Mac>" and the same code. |
| 4 | O → S | `pair.accept` | `v`, `mac` = MAC_O | sent only after the user's Accept **and** the Mac's pin write (`replacePin`, compare-and-set) succeeded. The phone checks `mac` in constant time, then writes the Mac's pin. |
| 5 | S → O | `pair.done` | `v`, `mac` = MAC_S | sent only after the phone's pin write succeeded. The Mac checks `mac`; the pair is complete; the connection closes. |
| – | either | `pair.reject` | `v`, `reason` (`declined`, `busy`, `expired`, `failed`) | the attempt ends; nothing is written. |

Timers: 15 s per step except the waits for a user: the Mac's Accept (up to the offer lifetime) and, before `pair.scanner`, the
phone's confirmation of a replacement (repair with another key, QR R3-3; 120 s on both sides). The phone asks there, before the Mac
shows Accept and writes its pin, so the Mac's wait for `pair.done` never covers a phone that is still asking (PV1-2). After the Mac wrote the pin (4 sent), a
missing or invalid `pair.done` within 30 s (**[MĚŘIT]**) makes the Mac remove the pin again with an ordinary Forget; until then that
pin authorizes nothing the phone does not also hold (decisions.md "Pin lifecycle"). The phone writes its pin only after a valid
`pair.accept`. There is no tentative pin and no separate verification connection: the first ordinary `telun/1` connection with
`tls.auth` is the proof that both pins work.

Idle pairing connections (PV1-3): a `telun-pair/1` connection has 15 s to send `pair.bind`; at most 16 such connections exist and
4 per source host (a new one evicts the oldest of its source, else of the busiest source); all of them close when the offer ends.
Cancel, New Code, sleep, screen lock or identity change after Accept close the locked connection with `pair.reject` and remove the
pin written at Accept, like a missing `pair.done` (PV1-1).

## 5. Vectors

`protocol/test-vectors/tls13/pair-v1.json`, generated by `protocol/test-vectors/tls13/generate_pair.py` (Python + the `openssl` CLI, test keys only): the inputs, `K_bind`,
`binder`, `T`, both contexts, both signatures (verified with OpenSSL), `K_done`, `code`, `MAC_O`, `MAC_S`, and negative cases (one
changed field each). Both platforms' unit tests read the file from the repository.

## 6. Known limitations (accepted)

- **The phone's identity is sent before the Mac is authenticated (PV1-4).** `pair.bind` carries `idS`, `ikS` and `nameS` in the
  clear inside a TLS connection whose server is not yet authenticated. An attacker on the LAN who answers the phone's dial in place of
  the Mac (e.g. by spoofing discovery) while the user scans learns the phone's deviceId, public identity key and name; it learns no
  secret and cannot complete the binder without `ps`. QR v1 hid this identity (SIGMA-I); pair-v1 does not. Accepted for now (owner,
  2026-12-13); sending only a commitment in `pair.bind` is to be reconsidered before a public release.

## 7. Not covered yet

Per-source limits of bad binders (counted, numbers **[MĚŘIT]**); the pairing listener being reachable only while an offer exists is
enforced by the Mac's ALPN routing (no second port); Mac-to-Mac pairing; human cryptographic review.
