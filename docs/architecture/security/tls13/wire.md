# `tls.auth` wire specification (M1, draft 1)

Status: **PROPOSAL**, draft for the security-reviewer and the human cryptographic review (M12). Nothing here is
implemented. Requirement keywords MUST / MUST NOT / MAY are used normatively. Tags: **[OBS]** shown by a spike
(`experiments/tls-exporter-spike/RESULTS.md`), **[P]** proposed, **[U]** unknown, **[Pn]** a number to be taken from
the performance test P9 (not estimated here). Origin of the rules: owner decisions of 2026-12-10 and findings A1–A3,
A5, A6, A8 of [AUDIT_2026-12-10.md](AUDIT_2026-12-10.md).

## 1. Scope

The authentication of a **normal** TLS 1.3 connection between two already paired devices (existing pins, D04).
Pairing over QR (`pairing.md` §3), BLE (Noise) and video/KVM channels are out of scope. Roles: **dialer** opens
the TCP connection, **acceptor** listens. The roles are independent of platform: the phone and the Mac can each be
either (the spike verified both directions [OBS]).

## 2. Transport preconditions

- TLS 1.3 only (min = max), tickets, resumption and early data off (D33).
- Each side presents a **throw-away** self-signed leaf generated at process start and held in memory (Mac: PKCS#12
  recipe of RESULTS.md S4d; Android: in-memory `KeyStore`) [OBS]. The leaf carries no authority.
- The platform verify step accepts any certificate; **authentication happens only in §4**.
- `exp` = TLS exporter, label `EXPORTER-telun-auth-v1`, 32 bytes, **no context** (macOS returns nil for an empty
  context) [OBS].

## 3. Messages

Every message is one frame: `u32 length ‖ u8 type ‖ body` (big endian). Maximum body size before authentication:
[P] 1 KiB (a constant fixed in M1 with vectors). Types: `0x01 hello`, `0x02 auth_acceptor`, `0x03 auth_dialer`,
`0x04 ok`. Any other type, any malformed or oversize frame, any frame out of order: **close the connection without
a reply** (no error text, no reason to the peer).

| Type | Direction | Body |
|---|---|---|
| `hello` | dialer → acceptor | `version u8 ‖ dialerId ‖ acceptorId`. No signature. `dialerId` is a **claim** (unauthenticated); `acceptorId` is the id the dialer expects to talk to |
| `auth_acceptor` | acceptor → dialer | `signature` only (DER ECDSA P-256/SHA-256 over `ctx` with role `acceptor`). **No public key** |
| `auth_dialer` | dialer → acceptor | `signature` only, role `dialer`. No public key |
| `ok` | acceptor → dialer | empty; sent only after the acceptor verified `auth_dialer` |

Identifiers are the existing deviceId strings, length-prefixed (`u16 length ‖ UTF-8`).

## 4. Normative handshake

1. **hello.** After the TLS handshake the dialer sends `hello`. The acceptor MUST read it before sending anything.
2. **Acceptor checks (§6).** The acceptor evaluates its protection conditions. If any fails: close silently (end of §6).
3. **Acceptor signs.** The acceptor computes `ctx` (§5) and signs it with its identity key, then sends `auth_acceptor`.
4. **Dialer verifies.** The dialer verifies the signature against the **pin** it holds for `acceptorId`. If the
   signature does not verify, or there is no pin, or the pin is pending revocation: close, and **do not sign**.
5. **Dialer signs.** Only now does the dialer compute `ctx` with role `dialer`, sign, and send `auth_dialer`.
6. **Acceptor verifies.** The acceptor verifies against the pin of the claimed `dialerId`. Failure: close silently.
7. **ok.** The acceptor sends `ok`. The connection is **authenticated** only when the dialer has received `ok`
   (dialer side) and the acceptor has sent it (acceptor side). Before that moment no application byte may be sent,
   read or acted upon by either side (§10).

## 5. Signed context

```
ctx(role) = L("telun-tls-auth-v1") ‖ L(role) ‖ L(dialerId) ‖ L(acceptorId)
          ‖ L(H(leaf_dialer)) ‖ L(H(leaf_acceptor))
          ‖ L(H(IK_dialer)) ‖ L(H(IK_acceptor))
          ‖ L(exp)
```

`L(x)` = `u32 length ‖ x`; `H` = SHA-256; `leaf_*` = the public key of each throw-away TLS leaf as the uncompressed
X9.63 point (`04 ‖ X ‖ Y`) [OBS: the spike used this form on both platforms]; `IK_*` = the identity public key of
each side as the X9.63 point. Each verifier takes both `IK` values from **its own pin store** (its own key and the
pinned key of the peer), never from the wire, so a signer and a verifier that disagree about who talks to whom fail
(A3). The spike context lacked the two `H(IK_*)` fields; they are new in this draft [P, vectors needed].

## 6. Acceptor protection (owner rule 2)

The acceptor signs only if **all** hold:

1. `acceptorId` in `hello` equals its own deviceId;
2. `dialerId` is a currently **pinned** peer;
3. that peer has **no pending revocation** (`isRevocationPending`, Durable Forget N4) and is not blocked;
4. the signing budget of §7 is not exhausted;
5. the identity key is usable (§9). If it is not, the acceptor closes: this is a **transient** failure (§12), it
   does not reply with an error.

A failed condition closes the connection **silently**, after a fixed delay [Pn], with no reply, so a
LAN host cannot learn which ids are paired.

## 7. Signing budget (owner rule 3)

The acceptor MUST bound the number of signatures it produces **per source address** and **globally** within a time
window; when the budget is exhausted it closes without signing. Concrete limits and the window are **not estimated
in this draft** and are taken from P9 (listener limits before application code); a connection cap before TLS is
part of the same measurement. The dialer side is bounded by §12 (no retry storm).

## 8. No needless disclosure (owner rule 4)

Neither message carries an identity public key. The acceptor and the dialer reveal only a signature, verified
against an existing pin. Consequence: a party that does not already hold `IK` learns no key from a captured
signature, because the signed message contains `H(IK)` and cannot be reconstructed without it [U: analysis only,
for the human reviewer]. A device that cannot find a pin for the other id cannot authenticate: there is no
trust-on-first-use in this protocol (pairing is the only way to create a pin).

## 9. Key lifecycle (owner rule 6)

A signature produced because an **external peer connected** is a **use of the identity key** exactly like a
locally initiated one:

- it is subject to the key-use policy (frozen by the owner until SP-03, `KEY_USE_LIMITATION_DESIGN.md`): the
  window, the user-presence rules, and the 30 min grace for a running call or transfer;
- it counts against the budget of §7;
- if the policy denies use (window expired, device locked, key unavailable) the acceptor closes and the dialer
  treats it as transient (§12).

The identity key stays in the Secure Enclave (Mac) or the Keystore (phone); `tls.auth` never exports it.

## 10. No application data before authentication (owner rule, finding A1)

An application router can only be created from a `SecureChannel` whose `tls.auth` has completed successfully; before
authentication no application data can be passed to any handler. In code: `SecureChannel` has no public
constructor other than the authenticator's success path; the transport adapter exposes only a pre-auth object that
can read and write `tls.auth` frames. Required tests: T1, T13 and a negative test that feeds application frames
before `ok` and observes that no handler is invoked.

## 11. Symmetry (owner rule 5)

Every rule of §4 to §10 applies **unchanged** when the phone is the acceptor (Keystore signs, the pin store is
the Android trust store) and when the Mac is the dialer. There is no role in which a side signs before it has
verified the peer, signs for an id other than its own, or signs for an unpinned or pending-revocation peer.
Both directions were exercised by spike S-A v2 with real hardware keys (Secure Enclave, Android TEE) in exactly this order [OBS]; see §15.

## 12. Failure classes (finding A6, owner delegated)

| Class | Examples | Behaviour |
|---|---|---|
| Transient | network error, key unavailable, policy window closed, signing budget on the acceptor | retry with the existing backoff `min(2^n, 30) s` |
| Permanent | signature invalid, no pin, pin mismatch, peer forgotten, pending revocation | **no automatic retry**; a visible state for the user; resumes on a user action or a new advertisement of the peer |
| Suspect | repeated invalid signatures from one source | budget of §7 and the connection cap [Pn] |

A dialer MUST NOT sign for a peer with pending revocation, and `forget` MUST close any open session of that peer.

## 13. Logging (finding A4)

The exporter, any signature bytes, the leaf keys, the PKCS#12 blob and its password MUST NOT appear in logs, crash
reports or diagnostic exports. Identifiers may be logged as short hashes.

## 14. Test vectors and open items

- Shared vectors (fixed keys, fixed `exp`, expected `ctx` bytes and signature verification result): [vectors/](vectors/README.md), 2 positive and 16 negative cases, agreed by three independent implementations (Python+OpenSSL, Swift, Android device). Still missing: negative **frame** vectors (oversize, truncated, out of order).
- Open: [Pn] limits and delay; pre-auth frame cap; handshake step timeouts; whether `hello` carries a protocol
  version negotiation for a later `tls.auth` v2; behaviour when the dialer's pin store is empty.
- Review requested: §5 (context composition, `H(IK)`), §8 (disclosure analysis), end of §6 (silent close and timing).

## 15. Evidence from the spike (2026-12-10, one run per case, [OBS])

Source and raw observations: `experiments/tls-exporter-spike/RESULTS.md` (section "S-A v2"). Spike constants (silent delay 500 ms, 3 signatures
per 10 s per source, 6 globally, frame cap 1 KiB) are placeholders, **not** P9 numbers.

| Rule | Observed |
|---|---|
| §4 handshake order, §8 no public key on the wire | the order was run in both directions; no message carried a public key; each side verified against a pin installed out of band |
| §5 context with `H(IK)` | accepted and rejected as designed; a signature over a different exporter (relay) was rejected |
| §6.1 own id only | `hello` naming another acceptor: silent close, no signature |
| §6.2 pinned peer only | claimed unknown dialer id and a non-frame first message: silent close, no signature |
| §6.3 pending revocation | silent close, no signature, on both platforms |
| §7 budget | the 4th and 5th connection within the window were closed without a signature; the signature counter stayed at 3 |
| §4 step 4 dialer verifies first | a rogue acceptor with another identity key was rejected by the phone, which **did not sign**; the rogue never received `auth_dialer` |
| §11 symmetry | the Mac as dialer against the phone as acceptor behaved identically |
| §10 no byte before auth | **not covered**: the spike had no application handler; test T1/T13 style negative tests are still to be written |

Not covered: the real `isRevocationPending` source, NAT behaviour of the per-source budget, API 31/32, a second Mac, test vectors.
