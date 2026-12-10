# QR Pairing v2: test plan

Status: PROPOSED, written before implementation. **Nothing here was run.** Each test has an ID,
preconditions, steps, expected result and the security property it checks. Labels as in
[README.md](README.md).

Conventions:

- "Mac" is the responder and TLS server on the pairing listener; "phone" is the initiator.
- Unit and protocol tests run without a network (in-memory pipes), as v1's tests do (INFERRED from the
  existence of `QrPairingV1Tests`, `QrPairingResponderTests`, `QrPairingInitiatorTest`,
  `QrPairingPhase2Test`). The v2 test files are new; v1 tests are not modified.
- Shared vectors: a new `protocol/test-vectors/qr-pairing-v2.json` produced by an independent
  reference (a new stdlib-only script beside `qr_pairing_v1_reference.py`). Both platforms must
  produce identical bytes (as v1).
- Security property codes: AUTH-M (Mac authenticated), AUTH-P (phone authenticated), SINGLE (single
  use), BIND (transcript binding), REPLAY, DOS, CONF (confidentiality), BYPASS (no authorization
  bypass), PERSIST (nothing persisted early), ATOMIC (compare-and-set write).

## 1. Unit tests

| ID | Precondition | Steps | Expected | Property |
|---|---|---|---|---|
| U-QR-01 | valid payload fields | serialize then scan | the same four values; `v=2`; string at most 200 B | format |
| U-QR-02 | the v1 corpus | scan v1 strings with the v2 scanner | "Update"/"not supported for TLS pairing" for `v=1`; nothing dialled | downgrade |
| U-QR-03 | grammar | wrong order, duplicate key, missing key, extra key, upper-case key, percent-encoding, padding, wrong length, non-canonical base64, trailing text, empty fields | each: "Not a Bridgey pairing code" | strict parsing |
| U-QR-04 | `v=3` and `v=22` | scan | "Update Bridgey" for a valid prefix; no crash | version |
| U-QR-05 | random garbage and fuzz corpus | scan 10^5 inputs | no crash; no allocation beyond limits | robustness |
| U-PS-01 | injected RNG returning nil | start offer | no offer; error; no partial buffer | RNG failure aborts |
| U-PS-02 | real RNG | 10^4 offers | all `ps` and `pid` distinct; length exact | uniqueness |
| U-PS-03 | offer | inspect the state after creation | the raw `ps` is not stored except in the URI held by the view state | secret hygiene |
| U-EXP-01 | injected clock | M1 at t = 119 s and at t = 121 s | accepted, then `expired_or_unknown` | lifetime |
| U-EXP-02 | injected clock that jumps by sleep | advance 10 min with no ticks | next M1 rejected on the first check | sleep-aware expiry |
| U-USE-01 | offer SHOWING | first valid M1, then a second valid M1 | second gets `busy` | SINGLE |
| U-USE-02 | offer ended in each terminal state | M1 | `expired_or_unknown` | SINGLE |
| U-FP-01 | known P-256 key; independent tool output | compute `fp = SHA-256(SPKI)` on both platforms | equals the independent value byte for byte | fingerprint |
| U-FP-02 | the same key | SPKI from Android `getEncoded()` and from CryptoKit `derRepresentation` | identical 91-byte strings | cross-platform equality |
| U-FP-03 | SPKI variants | explicit parameters, compressed point, other curve (P-384, secp256k1), extra bytes, wrong length, wrong prefix, BIT STRING with unused bits | each rejected | strict SPKI |
| U-FP-04 | points | off-curve, `x >= p`, `y >= p`, infinity, `xPlusP`, `yPlusP`, reduced twins | rejects invalid, accepts the reduced twins (v1 vectors reused) | point validation |
| U-FP-05 | two different keys | hash both | different; flipping any one bit changes the hash | fingerprint |
| U-KEY-01 | schedule | derive with the vector `ps`, `eP`, `eM`, nonces, `spki_M`, `spki_P` | all intermediate values equal the reference | key schedule |
| U-KEY-02 | one input changed at a time (`spki_P`, `spki_M`, `pid`, `hsid`, `fp`, version, label) | recompute binder and Finished | each changes the output | BIND |
| U-BND-01 | binder | wrong `ps`, wrong `pid`, wrong `eP`, wrong nonce, wrong `spki` | mismatch every time | AUTH-P |
| U-DEC-01 | the v1 strict-decoder corpus on the v2 kinds | decode | same accept and reject results; line limit of v2 | strict decoding |
| U-AEAD-01 | OneShotSealer | seal twice with the same key | second throws | nonce reuse |
| U-NAME-01 | names with bidi controls, control characters, 200 bytes | display | stripped and truncated | UI hygiene |
| U-CMP-01 | MAC compare | different lengths and equal prefixes | false; constant-time structure | side channel |

## 2. Protocol tests (two in-memory endpoints)

| ID | Precondition | Steps | Expected | Property |
|---|---|---|---|---|
| P-01 | mode `new`, no pin | full M1 to M6 | pins created on both sides; offer terminal; phone's first mTLS succeeds | success |
| P-02 | mode `new`, wrong `ps` on the phone | M1 | binder fails; `reject failed`; offer not locked; counter 1 | AUTH-P |
| P-03 | five wrong binders | five M1 | offer ENDED("too many attempts"); sixth gets `expired_or_unknown` | DOS |
| P-04 | wrong `fp` in the QR seen by the phone | connect | the TLS callback aborts; no application byte sent | AUTH-M |
| P-05 | wrong `mid` | resolve | the phone finds no matching service; nothing sent | AUTH-M |
| P-06 | M3 with `IK_M` that hashes to `fp` but a TLS cert key different from `IK_M` | run | the phone fails at the new check | BIND |
| P-07 | M4 with `IK_P` different from the TLS client key | run | the Mac fails; nothing pinned | BIND |
| P-08 | replay of a recorded complete exchange | send the recorded M1 on a new connection | `expired_or_unknown` or `busy`; no state change | REPLAY |
| P-09 | replay of M4 inside a second attempt | run | decrypt or Finished fails | REPLAY |
| P-10 | message out of order or duplicated at every state | send | the session ends | state machine |
| P-11 | M1 with an unknown `pid` while LOCKED | send | `expired_or_unknown` (never `busy`) | no oracle |
| P-12 | two M1 messages at the same time (stress, 10^4 runs) | race | exactly one LOCKED; the other `busy`; no crash | SINGLE |
| P-13 | timeouts | stall each state to its limit | the right side ends; secrets erased | timers |
| P-14 | connection dropped at every step | close after each message | both sides fail; nothing written before the write points | PERSIST |
| P-15 | restart of the Mac object between M1 and M4 | recreate | the old offer is gone; M4 fails; phone ends | restart |
| P-16 | identity key changes between QR and M3 | rotate in the harness | `identityChanged`; `reject failed` | identity change |
| P-17 | the phone's key changes between M1 and M4 | rotate | `SIG_P` fails | identity change |
| P-18 | mode `new`, pinned device with the same key | run | `refreshed` on both sides; no reset | v1 R5 |
| P-19 | mode `new`, pinned device with another key | run | fail closed; nothing written | v1 R3 |
| P-20 | mode `repair`, other device | run | fail; nothing written | v1 R4 |
| P-21 | mode `repair`, target with another key | run | "Replace" on the phone; `replaced`; reset | v1 R3-3 |
| P-22 | M6 lost | drop M6 | phone has a pin, Mac none; pairing again in `new` gives `refreshed` and `created` | recovery |
| P-23 | write failure on the Mac (injected) | M6 | `saveFailed`; phone's mTLS fails; message shown | ATOMIC |
| P-24 | compare-and-set race: the pin changes between check and write | inject | `failed` | ATOMIC |
| P-25 | version field | M1 with `v=1`, `v=3`, string `"2"` | reject | strict |
| P-26 | oversized line | 5,000 bytes | connection closed | DOS |
| P-27 | non-ASCII bytes in a line | send | rejected before parsing | strict |

## 3. Security tests

| ID | Precondition | Steps | Expected | Property |
|---|---|---|---|---|
| S-01 | main listener, a client certificate not in the registry | connect | handshake fails; no application byte; diagnostic entry | BYPASS |
| S-02 | pairing listener | connect with ALPN `telun/1`, with no ALPN, with a mixed list; send a non-`qrpair` kind | connection closed each time | BYPASS |
| S-03 | an attacker server with its own key | the phone dials it | the phone aborts in the TLS callback before sending anything | AUTH-M |
| S-04 | the attacker splits the connection into two TLS sessions and relays | relay | the phone fails at the `fp` check; if the check is disabled in the test, the binder fails | BIND |
| S-05 | the attacker holds a photographed QR (`ps`, `pid`, `fp`) | connect before the phone | the attacker may lock the offer; the real phone gets `busy`; the Mac prompt includes the check; accept only if the phone asks | residual T-05 |
| S-06 | serialization | 10^4 simultaneous M1 and a Cancel | one lock at most; no crash; no write | SINGLE |
| S-07 | a captured whole pairing | replay all messages | none accepted | REPLAY |
| S-08 | reuse of a consumed `ps` | new connection with a valid binder | `expired_or_unknown` | SINGLE |
| S-09 | after pairing, the pairing session | try to send `features.update` and other kinds | rejected; routing sees no identified peer | BYPASS |
| S-10 | after pairing | connect to the main listener with the paired key | accepted; with another key rejected | pins |
| S-11 | Forget on the Mac | connect with the forgotten key | rejected | revocation |
| S-12 | Forget on Android followed by a forced process kill (instrumented) | restart | the pin must not return (this currently could, CURRENT_STATE_V1 F-1) | revocation durability |
| S-13 | TLS | ClientHello with TLS 1.2 only, with early data, with a session ticket, with PSK | rejected or ignored; no resumption | C1 |
| S-14 | certificate | lax parsing: duplicate extensions, long chain, huge certificate, invalid DER | rejected cleanly | parser |
| S-15 | logging | grep diagnostics, logs and crash output after a run | no `ps`, `pid`, URI, keys, MACs, check code | secret hygiene |
| S-16 | downgrade | scan a `v=1` QR; offer plain TCP pairing to the pairing port | refused | T-19 |
| S-17 | key extraction | attempt to export the private key through the platform APIs | not possible | hardware keys |
| S-18 | DoS | 1,000 connections from one address, half-open sockets | caps and eviction hold; the pairing still completes for the real phone | DOS |
| S-19 | check-code path | the Mac prompt in the "after a stopped attempt" case | shows the code large | v1 R7-1 |
| S-20 | timing | compare the binder check for a wrong `pid` and a wrong binder | no measurable oracle beyond the intended replies | side channel |

## 4. Integration tests (two real endpoints, simulated network)

| ID | Precondition | Steps | Expected | Property |
|---|---|---|---|---|
| I-01 | Android emulator or device and a Mac build on the same LAN | pair | success; both pins; mTLS reconnect | end to end |
| I-02 | during LOCKED | change the phone's IP (toggle Wi-Fi) | both sides fail; new code works | network change |
| I-03 | Wi-Fi off for 20 s at each step | | the right timers fire; no stuck state | outage |
| I-04 | kill and restart each app at each step | | clean failure; no leftover listener or secret | restart |
| I-05 | after pairing, Forget on each side, pair again | | works; v1 `new` rules apply | Forget |
| I-06 | two phones scan the same QR | | one wins, the other `busy` | SINGLE |
| I-07 | two Macs, two QR codes, one phone | | each QR pairs only its Mac | isolation |
| I-08 | three phones pair one after another | | three pins; no cross-effects | multi-device |
| I-09 | `repair` mode on a pinned phone with a new key | | `replaced` and reset | recovery |
| I-10 | the Mac wakes from sleep during an offer | | the offer is gone | sleep |
| I-11 | VPN or two interfaces on the Mac | | the listener is reachable only on the LAN interface; the phone still finds it | network |

## 5. Hardware tests

Devices: Samsung Galaxy S23 Ultra, Android 16, and a MacBook M4. Procedure only; the owner runs them.

| ID | Precondition | Steps | Expected | Property |
|---|---|---|---|---|
| H-01 | both apps built through `./build.sh` | full pairing | success on first try; Secure Enclave and Keystore keys used | end to end |
| H-02 | `adb logcat` and the Mac log filter | pair | no secrets in logs (S-15 on hardware) | hygiene |
| H-03 | Mac asleep and woken | offer, sleep, wake | the offer is gone | sleep clock (v1 OQ-14) |
| H-04 | screen lock on the Mac during the offer | lock | the offer is gone (v1 OQ-13) | lock notification |
| H-05 | the phone in power-save, the screen off during the handshake | | completes or fails cleanly | background |
| H-06 | 50 successive pairings and Forgets | | no leaks, no stuck listener, no key growth | endurance |
| H-07 | Android Keystore reports its security level | read `securityLevel()` | recorded; TEE or StrongBox as available | key protection |
| H-08 | Wireshark on the Mac interface during a pairing | capture | only TLS 1.3 records after the handshake; the certificates are not visible; the ClientHello shows ALPN | CONF |
| H-09 | a second Android device or a laptop as an attacker (own devices, isolated network) | attempt S-03 and S-05 against the real apps | as expected | attack tests |
| H-10 | Android app killed with `adb shell am force-stop` right after Forget | restart | the pin stays removed | revocation durability |

## 6. Entry and exit criteria

- Before implementation: this plan reviewed, the open questions that touch behaviour answered
  ([OPEN_QUESTIONS.md](OPEN_QUESTIONS.md)), vectors specified.
- Before any use beyond the developer: all U, P and S tests green on both platforms; H-01 to H-10
  recorded; the cryptographer's review of `PROTOCOL.md` done and its findings addressed.
