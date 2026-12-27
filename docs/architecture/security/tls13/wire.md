# `tls.auth` wire specification (M1, draft 3)

Status: **draft 3**, implemented and normative for this directory (2026-12-13) = draft 2 plus the purpose byte in the signed context (owner decision "Účel spojení: podepsaný kontext", A′); draft 2 (2026-12-10) = draft 1 plus the security-reviewer findings F1–F10 (section 16, verdict: approve with conditions). Items marked **DEFERRED** are risks the owner accepted for now, each with a revisit trigger; **OWNER** would mark an open decision (none remain). Draft for the human cryptographic review (M12). Nothing here is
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
- `exp` = TLS exporter, label `EXPORTER-bridgey-auth-v1`, 32 bytes, **no context** (macOS returns nil for an empty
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
3. **Acceptor signs.** Immediately before signing, the acceptor **re-reads** the pin and the revocation state of the
   claimed dialer (§9a), computes `ctx` (§5), signs with its identity key and sends `auth_acceptor`.
4. **Dialer verifies.** The dialer verifies the signature against the **pin** it holds for `acceptorId`. If the
   signature does not verify, there is no pin, or the pin is pending revocation: close, and **do not sign**.
5. **Dialer signs.** Only now does the dialer re-read pin and revocation state (§9a), compute `ctx` with role `dialer`, sign, and send `auth_dialer`.
6. **Acceptor verifies.** The acceptor verifies against the pin of the claimed `dialerId`. Failure: close silently.
7. **ok.** The acceptor re-reads pin and revocation state once more and only then sends `ok`. The dialer treats the
   connection as authenticated only when it has received `ok` in the state "`auth_dialer` sent" (not on TCP/TLS "ready").

### 4.1 State machine (F6)

Each side is in exactly one of the states below and accepts exactly the one next frame; **any other frame type, an
EOF or `close_notify` before `ok`, a half-close by the dialer between `auth_dialer` and `ok`, or a frame exceeding the
pre-authentication cap closes the connection** (silently on the acceptor).

| Side | Order of states |
|---|---|
| Acceptor | `AWAIT_HELLO` → `SIGNED` (await `auth_dialer`) → `OK_SENT` (authenticated) |
| Dialer | `HELLO_SENT` (await `auth_acceptor`) → `SIGNED` (await `ok`) → `AUTHENTICATED` |

Bytes read in the same receive as a pre-authentication frame and not belonging to it MUST NOT reach any application
framer: they are discarded with the connection (acceptor) or are a protocol error (dialer before `ok`). Bytes that
follow `ok` on the dialer side are legitimate application data and MUST be carried over to the application framer.
A platform "connection ready" callback does not enable sending of application data.

## 5. Signed context

```
ctx(role) = L("telun-tls-auth-v1") ‖ L(version) ‖ L(purpose) ‖ L(role) ‖ L(dialerId) ‖ L(acceptorId)
          ‖ L(H(leaf_dialer)) ‖ L(H(leaf_acceptor))
          ‖ L(H(IK_dialer)) ‖ L(H(IK_acceptor))
          ‖ L(exp)
```

`L(x)` = `u32 length ‖ x`; `H` = SHA-256; `version` = the `hello` version byte (currently `01`), **inside the signed
context** so it cannot be talked down (F4); `leaf_*` = the public key of each throw-away TLS leaf as the uncompressed
X9.63 point (`04 ‖ X ‖ Y`) [OBS]; `IK_*` = the identity public key of each side as the X9.63 point. Each verifier takes
both `IK` values from **its own pin store** (its own key and the pinned key of the peer), never from the wire (A3).
A peer that offers a version below the implementation's **minimum version** is closed without a reply; versions are
never negotiated downward silently.
`purpose` (draft 3) = one byte naming what the connection is for, signed so that a connection authenticated for one purpose
cannot be registered as another: `01` = control, the only value of the first release. Both ends put the purpose of the
connection they opened or accepted; a different value makes the signature fail. (A′: separate authenticated connections per
purpose; registering by `(peer, purpose)` comes with the second purpose.)

**Identifiers (F8).** deviceIds are compared **byte for byte** (no case folding, no Unicode normalisation). `ctx`
uses the identifier **stored in the pin**, not the wire bytes. A `hello` with `dialerId == acceptorId`, or whose peer
resolves to the same `H(IK)` as the local key, is rejected. Ids have a length cap and a restricted character set
(**value to be fixed in M1**, `u16` bound at most). The pin store MUST be injective: one id maps to one identity key
and one key to one id. **OPEN for the reviewer:** make the deviceId self-certifying (derived from `H(IK)`), because
otherwise the id-to-key binding is only a pairing-time claim that this specification does not define.

**Exporter (F10).** If the exporter is missing, shorter than 32 bytes or all zero, the side fails closed.
Signatures are DER ECDSA P-256 over SHA-256; **strict DER and low-S handling are to be defined in M1** and signature
bytes are never used as an identifier (ECDSA is malleable).

## 6. Acceptor protection (owner rule 2)

The acceptor signs only if **all** hold:

1. `acceptorId` in `hello` equals its own deviceId, and `version` is supported;
2. `dialerId` is a currently **pinned** peer (byte-exact lookup);
3. that peer has **no pending revocation** (`isRevocationPending`, Durable Forget N4) and is not blocked;
4. the signing budget of §7 is not exhausted;
5. the identity key is usable **without user interaction** (§9). If it is not, the acceptor closes: this is a
   **transient** failure (§12); it does not reply with an error.

A failed condition closes the connection **silently** with no reply. The delay is a **deadline measured from
`accept()`**, implemented with a timer and never by blocking a thread (F9); the number of connections pending at the
same time is capped, and a handshake timeout and a first-frame timeout apply [Pn]. The same close mechanism is used in
every failure path.

What this does and does not hide (F2, corrected): the **causes** of a refusal (wrong acceptor id, unknown dialer,
revocation, budget, malformed first frame) are not distinguishable from each other by the reply. It does **not** hide
which ids are paired: a claimed id that passes all checks receives `auth_acceptor`, every other claim receives
silence, so reply-versus-silence enumerates pinned ids (and, indirectly, a pending revocation or an exhausted budget).
Paired ids are probably public already through discovery and BLE advertisements [U]. **DEFERRED (owner, 2026-12-10, accepted risk; backlog TLS-13):** a proof of a pair secret in `hello` would remove this leak and F3, but it needs a **new long-lived secret created at pairing**, existing pairs do not have it (D04: no re-pairing), and the benefit is limited to LAN-level availability and id enumeration (ids are probably public already, §6). Revisit after the measurement P9 and the human review; if done, only for newly paired devices.

## 7. Signing budget (owner rule 3)

The acceptor MUST bound the number of signatures it produces **per source** and **globally** within a time window;
when the budget is exhausted it closes without signing. Concrete limits and the window are **not estimated in this
draft** and are taken from P9: [P9_MEASUREMENTS.md](P9_MEASUREMENTS.md) (round 1, 2026-12-10) gives measured costs and **proposed starting values** (per source 10 per 10 s for known sources and 5 for unknown ones, global 20 per 10 s of which 10 reserved, admission before the handshake 20 per 10 s per unknown source, 64 pending connections, `hello` timeout 2 s, silent-close delay 300 ms) that the owner has not yet approved and that round 2 must validate. Measured in round 1: without a reserved slice two flooding sources blocked a real dial 4 of 4 times, with it 0 of 4. Rules fixed now (F3):

- the budget key (P9 round 2): a source that completed `tls.auth` recently (10 minutes) is keyed by its **full address**, every other source by its **/64 prefix** for IPv6 and by the full address for IPv4. A /64 key for everyone was measured to block the real peer on a home LAN, where all devices share one /64; a full-address key for everyone lets a host rotate addresses ([P9_MEASUREMENTS.md](P9_MEASUREMENTS.md) §6);
- a slice of the global budget is **reserved** for peers that have recently completed `tls.auth`, so that one
  claimant of a known id cannot starve every real dialer;
- the budget bounds signatures, not handshakes: a refused connection still costs a TLS handshake (≈ 10–18 % of one phone core under a flood, P9 §7), so a **connection-rate limit before the handshake** and the pending cap are also required [Pn];
- exhausting the budget **is a denial of service** by a LAN host that claims a known pinned id and spends only a
  TLS handshake; this is accepted and documented, and the fallback is another transport (BLE) [Pn]. The only
  complete remedy is the pair-secret proof in `hello` (**DEFERRED**, §6, §16).

The dialer side is bounded by §12 (no retry storm).

## 8. No needless disclosure (owner rule 4)

Neither message carries an identity public key. The acceptor and the dialer reveal only a signature, verified
against an existing pin. A device that cannot find a pin for the other id cannot authenticate: there is no
trust-on-first-use in this protocol (pairing is the only way to create a pin).

What this claims, **and nothing stronger**: a captured signature does not let a party that does not already hold the
keys **recover** them, because the signed message contains `H(IK)` and cannot be reconstructed without it. It does
**not** protect a secret (public keys are public values), it does **not** prevent a party that holds a candidate key
pair from confirming it offline by verifying the signature, and it gives **no anonymity or unlinkability**: both
deviceIds are sent in clear in `hello`, so the peers are linkable anyway [analysis, for the human reviewer].

## 9. Key lifecycle (owner rule 6)

A signature produced because an **external peer connected** is a **use of the identity key** exactly like a
locally initiated one. Rules (F5):

- it is subject to the key-use policy (frozen by the owner until SP-03, `KEY_USE_LIMITATION_DESIGN.md`) and counts
  against the budget of §7;
- an inbound-triggered signature may **only consume budget**. It MUST NOT show a biometric or PIN prompt, and it
  MUST NOT refresh or extend the 12 h window or the 30 min grace. If the key needs interactive authentication, the
  acceptor closes and the dialer treats it as transient (§12);
- the key stays in the Secure Enclave (Mac) or the Keystore (phone); `tls.auth` never exports it.

### 9a. Pin and revocation re-checks (F7)

Pin and revocation state are read again immediately before each signature (steps 3 and 5) and before `ok` (step 7).
`forget` aborts handshakes in progress as well as open sessions, so a forget during a handshake cannot yield a
signature or an `ok` for a revoked peer.

## 10. No application data before authentication (owner rule, finding A1)

An application router can only be created from a `SecureChannel` whose `tls.auth` has completed successfully; before
authentication no application data can be passed to any handler. In code: `SecureChannel` has no public
constructor other than the authenticator's success path; the transport adapter exposes only a pre-auth object that
can read and write `tls.auth` frames, driven by the state machine of §4.1. Required tests: T1, T13 and negative tests that
feed application frames before `ok`, pipeline bytes behind a pre-auth frame, half-close before `ok`, and a callback
"connection ready" before `ok`, and observe that no handler is invoked.

## 11. Symmetry (owner rule 5)

Every rule of §4 to §10 applies **unchanged** when the phone is the acceptor (Keystore signs, the pin store is
the Android trust store) and when the Mac is the dialer. There is no role in which a side signs before it has
verified the peer, signs for an id other than its own, or signs for an unpinned or pending-revocation peer.
Both directions were exercised by spike S-A v2 with real hardware keys (Secure Enclave, Android TEE) in exactly this order [OBS]; see §15.

## 12. Failure classes (finding A6, owner delegated; F1 applied)

| Class | Examples | Behaviour |
|---|---|---|
| Transient | network error, key unavailable or needs user interaction, policy window closed, signing budget on the acceptor, **a signature that does not verify** | retry with the existing backoff `min(2^n, 30) s` **plus jitter**; the backoff is reset only after `ok`, not on TCP connect |
| Endpoint-blocked | the acceptor at one address answered with a wrong signature or no pin match | **only that endpoint (address:port)** is blocked for a period; the same peer is still tried on other addresses and on BLE |
| Permanent (local facts only) | no pin, peer forgotten, pending revocation | **no automatic retry**; a visible state; resumes on a user action |
| Suspect | repeated invalid signatures from one source | budget of §7 and the connection cap [Pn] |

Rationale (F1): a bad signature can be produced by any LAN host that answers at the Mac's address, and any "new
advertisement" can be forged, so a remote attacker must never be able to move a victim into a permanent state. A
permanent state follows only from facts the device itself holds. Required test: a rogue listener returns a wrong
signature, then the real acceptor appears; the dialer must still connect.

A dialer MUST NOT sign for a peer with pending revocation. An acceptor that silently closes on a revoked dialer looks
transient to that dialer (retry about every 30 s, no signatures spent).

**Forget notice (TLS-30, decided 2026-12-13).** The only "forgotten" signal is authenticated: just before a Forget, the
forgetting side sends `trust.forgotten` (no payload, the session's `sessionId`) over the peer's live `control` session,
through the ordinary use gate. It does not close the session itself: the receiver closes it once it has handled the
notice, and the Forget runs then (at most 2 s later; a close right after the send lost the notice behind a file
transfer on hardware, 2026-12-14). The receiver accepts it only
from that peer's own connected session; it deletes nothing, shows "forgot this Mac/phone" and stops dialling that peer
until the peer authenticates again (a new pairing) or is forgotten there; the state is in memory only. Without a live
session nothing is sent: after `5` dials in a row that end `authenticationFailed`, the dialer shows only a hint ("may no
longer be paired") and keeps retrying, so a refusal (which anyone can produce, F1) never stops the dials. BLE does not
carry the notice. A TLS alert or reset is still never read as "forgotten" (architecture.md E7).

## 13. Logging (finding A4)

The exporter, any signature bytes, the leaf keys, the PKCS#12 blob and its password MUST NOT appear in logs, crash
reports or diagnostic exports. Identifiers may be logged as short hashes.

## 14. Test vectors and open items

- Shared vectors: [vectors/](../../../../protocol/test-vectors/tls13/README.md), **version 3** (the `version` field is part of the context since draft 2, the `purpose` byte since draft 3). Still missing: negative **frame** vectors (oversize, truncated, out of order, pipelined bytes).
- Open: [Pn] limits, delay and timeouts; pre-auth frame cap; the id length cap and character set; strict DER and low-S;
  the minimum supported version; behaviour when the dialer's pin store is empty.
- **DEFERRED (accepted risk):** (a) pair-secret proof in `hello` (§6, §16 F2/F3; backlog TLS-13).
- **DECIDED (owner, 2026-12-10):** (b) legacy-path policy (§16 F4): once a peer has completed `tls.auth`, any legacy handshake for that peer is refused (implemented with the ratchet, milestone M5; backlog TLS-14).
- For the human reviewer, first: a formal model (ProVerif or Tamarin) of the acceptor-first pinned-key handshake
  including the unsigned `hello` fields; exporter semantics on Network.framework and Conscrypt and whether the exporter alone is a sufficient channel
  binding when leaf keys are attacker-chosen (the leaf hashes are NOT redundant: in RFC 9846 §7.1 the `exporter_secret` is derived from ClientHello..server Finished, without the client's Certificate/CertificateVerify, so `H(leaf_dialer)` in the context is required — security audit 2026-12-27, S-7); every other use of the identity key
  (domain separation from `telun-tls-auth-v1`); the deviceId-to-key binding; the key-use policy; DER and low-S across CryptoKit, the Secure Enclave and Conscrypt.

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

## 16. Security-reviewer result on draft 1 (2026-12-10)

Design review (not a substitute for the human cryptographic review): **approve with conditions**. The composition is
sound as long as the exporter is correct and always checked and an attacker cannot terminate both TLS sessions with
matching exporters. Findings and where draft 2 handles them:

| # | Sev | Finding | Handling |
|---|---|---|---|
| F1 | M | a forged rejection could move a victim into a permanent no-retry state | §12: permanent only from local facts; endpoint block; backoff reset after `ok`; jitter |
| F2 | M | the claim "a LAN host cannot learn which ids are paired" was false | §6 corrected; pair-secret proof in `hello` would remove the leak: **DEFERRED** (accepted risk, TLS-13) |
| F3 | M | acceptor-first is a DoS lever; the SIGMA-I rationale does not hold because `dialerId` is sent in clear in `hello` | §7: /64 key, reserved slice, DoS documented; the audit A2 wording is corrected; pair-secret proof in `hello` (a MAC derived from the pairing secret and bound to the exporter): **DEFERRED** (TLS-13) |
| F4 | M | downgrade unspecified | §5: version inside the signed context, minimum version; **DECIDED:** refuse legacy for peers that completed `tls.auth` (TLS-14) |
| F5 | M | an inbound signature must not prompt or extend windows | §9 |
| F6 | LM | buffer and state rules before `ok` | §4.1, §10 |
| F7 | LM | TOCTOU between pin/revocation check and signing | §4 steps 3, 5, 7, §9a |
| F8 | L | identifier definition (byte-exact, injective store, equal ids, limits) | §5; self-certifying deviceId left **OPEN** for the reviewer |
| F9 | L | fixed delay as a held resource | §6: deadline timer, pending cap, timeouts |
| F10 | L | exporter and signature handling | §5: fail closed; strict DER and low-S to be defined |

Answers worth keeping: the exporter without a context value is acceptable (in TLS 1.3 "no context" and an empty
context are identical, RFC 9846 §7.5, which obsoletes RFC 8446), but then the label is the only domain separator; relay and session replay are blocked
(spike confirms); the rogue acceptor never receives `auth_dialer`; a wrong claimed id only fails the signature (DoS at
worst); vectors test the context only, not framing or state. Routed: qa-engineer (negative frame vectors, pre-`ok`
tests, rogue-listener test, slowloris/pending-connection tests); ux-designer (wording of the permanent-state and MITM
prompts). Not evidenced: timing leakage, NAT and per-source behaviour, the real `isRevocationPending`, API 31/32, a second Mac.
