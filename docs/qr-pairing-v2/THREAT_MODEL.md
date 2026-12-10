# QR Pairing v2: threat model

Status: PROPOSED analysis of the PROPOSED design. Labels as in [README.md](README.md). The "defence"
column refers to [PROTOCOL.md](PROTOCOL.md) (P) and [ARCHITECTURE.md](ARCHITECTURE.md) (A). Residual
risk is stated even where the answer is "none expected"; none of this is reviewed by a cryptographer.

## 1. Attackers and assumptions

| Attacker | Capability |
|---|---|
| N1 passive | records all traffic on the LAN or a public Wi-Fi |
| N2 active | on the same network: reads, injects, drops, reorders, spoofs mDNS, ARP, DHCP, DNS; can run a rogue access point |
| N3 optical | sees or photographs the QR on the Mac screen, or captures a screen share |
| N4 local software | malware or a debugger on the Mac or on the phone |
| N5 paired but malicious peer | a device that already holds a pin |

Assumptions: (a) the user scans the QR on the screen of the Mac they intend to pair, (b) the private
identity keys are not extracted from the Secure Enclave or the Keystore, (c) P-256, ECDSA,
HKDF-SHA-256, HMAC-SHA-256, AES-256-GCM and TLS 1.3 are secure as implemented by the platforms,
(d) the QR was seen by nobody else within its lifetime unless the scenario says otherwise, (e) the
Mac user reads the accept prompt.

## 2. Scenarios

### T-01 Passive sniffing on public Wi-Fi

- Path: N1 records the pairing connection.
- Impact today (v1): `ps` is not sent; keys need `Z`; identity keys are hidden in M3/M4; but `kind`,
  `sessionId` and the message structure are visible, and identities leak through discovery
  (VERIFIED/DOCUMENTED, v1 section 9.3).
- Defence in v2: TLS 1.3 encrypts everything after the ServerHello, including both certificates and
  all `qrpair.*` lines (P section 2). Only IPs, ports, timing and sizes remain visible.
- Residual: traffic analysis (sizes and timing of a short exchange), the discovery advertisement of
  the pairing service or port (A section 5.3), and the fact that a pairing took place.

### T-02 Active man in the middle

- Path: N2 relays or terminates the connection between phone and Mac.
- Impact: would let the attacker learn the keys or impersonate one side.
- Defence: the phone accepts only a server certificate whose SPKI hash equals `fp` from the QR
  (A section 3). The attacker has no key matching it. Even with a buggy callback, the transcript holds
  both SPKI hashes (P section 4) and the binder needs `ps`.
- Residual: if the user scans an attacker's QR (assumption (a) broken), the attacker is the Mac.
  Out of scope (v1 9.9). A bug in the platform's certificate callback that fails open.

### T-03 Fake Mac

- Path: N2 answers for the Mac's service name or IP and presents its own certificate.
- Impact: the phone would pair with the attacker.
- Defence: `fp` check inside the TLS verify callback, before any application byte (A section 3.2, rule 5);
  M3 carries `SIG_M` over the transcript and the phone checks `SHA-256(SPKI(IK_M)) == spki_M == fp`
  (P section 5).
- Residual: none expected if the callback is correct and tested (TEST_PLAN S-03).

### T-04 Fake phone

- Path: N2 or N3 connects to the Mac's pairing listener pretending to be the phone.
- Impact: a pin for an attacker's key, i.e. a trusted device.
- Defence: needs `ps` (binder, `FIN_P`), possession of the key (`SIG_P`, TLS client key equal to
  `IK_P`), then the user's accept and the check code or the "click Accept on the phone" confirmation.
- Residual: an attacker who holds `ps` (T-05, T-06) and persuades the user to accept. This is
  accepted in v1 (variant B of the user check, decision after HW test 1).

### T-05 Photograph of the QR

- Path: N3 photographs the screen during the 120 s lifetime, then connects to the Mac's pairing
  listener on the LAN before the real phone does.
- Impact: the attacker holds `ps`. `fp` and `pid` are public anyway.
- Defence: first valid binder locks the offer; the real phone gets `busy` and shows "This code was
  already used"; the Mac prompt asks the user to accept only if their phone asks for Accept; after a
  stopped attempt in the same window the next prompt asks to compare the check code (v1 9.5, review
  7); 120 s lifetime; the listener is closed when the offer ends.
- Residual: **limited, not prevented.** An attacker on the same LAN who is faster than the real phone,
  and an inattentive user, can be paired. Inherent to any shared QR secret.

### T-06 Theft of `ps` from the system

- Path: N4 reads `ps` from a log, a crash report, the clipboard, the view model, a screen recording
  or a screen share.
- Defence: no logging of the URI, `ps`, `pid`, keys, MACs or the check code (v1 rule N10, DOCUMENTED);
  the offer keeps only derived values (VERIFIED), but the URI lives in the window's state while the QR is
  shown (CURRENT_STATE_V1 F-6); no copy, save or share of the QR; zeroization best effort.
- Residual: screen capture of the QR window cannot be prevented on macOS (v1 9.6, DOCUMENTED).
  Local malware with the user's rights wins.

### T-07 Replay

- Path: N2 records a pairing and replays messages later, or replays M1 on a new connection.
- Defence: TLS gives fresh keys per connection; the offer locks at the first valid binder; ephemeral
  keys, nonces, `pid`, `hsid` and both SPKI hashes are in the transcript; each key seals one record;
  the state machine accepts each message once (P section 11).
- Residual: none expected for pairing. The old v1 record-layer replays (F3 to F6) vanish with TLS.

### T-08 Parallel use of the same QR

- Path: two phones, or a phone and an attacker, connect at once with the same QR.
- Defence: exactly one session may lock the offer (atomic check and lock); the other gets `busy`
  (v1 section 6.3 step 5). At most one session in mode `qr`.
- Residual: the winner is not necessarily the right phone (see T-05).

### T-09 Race at the consumption of `ps`

- Path: two M1 messages arrive within microseconds, or an M1 arrives during expiry or Cancel.
- Defence: the responder must evaluate expiry, `pid`, lock state and binder in one serialized step
  (INFERRED: v1 relies on the main queue; the responder is a plain class). Cancel and sleep invalidate
  the offer and a locked session first receive `reject`, then close.
- Residual: correctness depends on the caller's serialization; test S-06 and P-12.

### T-10 Rogue Wi-Fi access point

- Path: N2 runs an access point with the same name as the home network; both devices join it.
- Defence: same as T-02 and T-03: the attacker is on-path but cannot present a certificate matching
  `fp`, and does not know `ps`.
- Residual: denial of service; traffic analysis.

### T-11 IP, DNS or mDNS spoofing

- Path: N2 answers the discovery query for `mid`, or returns a wrong address or port.
- Defence: discovery values are hints only; trust comes from `fp` and the transcript (v1 section 3.1,
  A section 5.3). A wrong port or host leads to a failed TLS handshake or an unreachable endpoint.
- Residual: the pairing fails or is delayed (DoS). If the port is carried in the QR (option ii),
  spoofing cannot redirect it.

### T-12 Denial of service

- Path: N2 floods the pairing listener, holds slots with half-open connections, or sends
  well-formed M1 messages with a random `pid`.
- Defence: the listener exists only during an offer; admission caps per address with oldest-first
  eviction (v1 section 7.3, DOCUMENTED); 15 s per step; strict decode before any state; unknown `pid` costs
  one comparison and changes nothing; wrong binders are counted, but they need the real `pid`
  (which is public in the QR, see T-13).
- Residual: N2 can always cut TCP or jam. A TLS handshake costs the Mac a signature per connection;
  the cap bounds it.

### T-13 Repeated failed attempts

- Path: someone with `pid` (from the QR) sends wrong binders to burn the offer.
- Defence: five wrong binders end the offer (VERIFIED, `maxBadBinders = 5`). Each wrong attempt is one
  HMAC.
- Residual: an attacker who sees the QR can always invalidate the offer (DoS), forcing the user to
  generate a new code. Acceptable; no way to guess `ps` (256 bits).

### T-14 Restart or crash during pairing

- Path: either app is killed, the phone loses Wi-Fi, the Mac sleeps.
- Defence: offers and handshake state are in memory only (VERIFIED, Mac); sleep, screen lock and
  restart invalidate; a closed socket fails the other side; nothing is written before the write
  points (P section 8). Half states: phone has a pin and the Mac does not, if M6 was lost; repaired
  by pairing again in mode `new` (refresh on the phone, creation on the Mac).
- Residual: a pin without a counterpart is harmless: the other side refuses the mTLS connection.
  The user sees a failure message. No automatic cleanup in v1 (OQ-9).

### T-15 Identity changes during pairing

- Path: the Mac identity key changes (reset, key loss, Keychain failure) between QR creation and M3,
  or the phone's key changes before M4.
- Defence: the Mac recomputes `SHA-256(key)` before signing and fails if it differs from the QR's
  `fp` (VERIFIED, `QrPairingResponder.swift:285`); any change of identity status ends the offer
  (v1 R3-6); compare-and-set on write; the TLS certificate's key must equal the identity key in the
  message (P section 5).
- Residual: none expected.

### T-16 Reuse of an old QR

- Path: a photographed or saved image of an earlier QR is shown or scanned again.
- Defence: single use; `pid` and `ps` are random per offer; offers are not persisted; a used or
  expired offer gives `expired_or_unknown`; the listener for that offer is gone.
- Residual: none expected.

### T-17 Compromise of an already paired device

- Path: N5 or malware holds a trusted phone's identity key, or the Mac's.
- Impact: it can connect through mTLS as that device.
- Defence: out of scope for pairing. Revocation is Forget on the other device: the pin is removed and
  the TLS handshake then fails (CURRENT_STATE_V1 section 7). Keys are hardware-backed; they are not
  extractable through the normal APIs.
- Residual: **Android Forget uses `apply()`**, so a crash soon after Forget may bring the pin back
  (CURRENT_STATE_V1 F-1). No signalled revocation to the peer. A compromised Mac key with a fresh QR
  lets an attacker impersonate the Mac to a phone (v1 9.11).

### T-18 The pairing path used to bypass authorization

- Path: a client uses the pairing listener or ALPN to reach features, or the main listener is made
  to accept an unknown client certificate, or a session from the pairing path is later treated as
  identified.
- Defence: invariants I1 to I7 (A section 5.2): separate listener with offer lifetime, separate TLS
  configuration, ALPN cross-checks, only `qrpair.*` accepted, no identified peer on the pairing
  session, pins written only by compare-and-set, normal traffic only on a new mTLS connection.
- Residual: implementation mistakes in the callback or in session routing; covered by tests S-01,
  S-02, S-09 and by a routing guard that treats a pairing-mode session as unidentified until PAIRED.

### T-19 Downgrade

- Path: N2 forces the use of v1 pairing, plain TCP, an older TLS version, or the legacy reconnect
  handshake.
- Defence: the QR carries `v=2`; v2 scanners refuse `v=1`; the pairing listener accepts TLS 1.3 only
  and ALPN `telun-pair/1`; legacy new pairing is already removed in v1 builds (DOCUMENTED, v1 8.2).
  After the TLS cutover, the legacy plain-TCP path for trusted peers must be removed or gated by a
  persistent "this peer speaks TLS" flag (ARCHITECTURE section 7; decision for the owner).
- Residual: as long as plain-TCP reconnect exists, a trusted peer can be downgraded. This is the
  largest dependency on the cutover plan.

### T-20 TLS stack behaviour (resumption, 0-RTT, certificate parsing)

- Path: N2 exploits ticket resumption, early data, a lax certificate parser, or a platform default.
- Defence: tickets, PSK and 0-RTT disabled; SPKI strictly validated to the 91-byte form; only
  `ecdsa_secp256r1_sha256`; validity and names ignored by design, with the pin as the only criterion.
- Residual: whether the disabling flags take effect for TLS 1.3 on Apple's stack and on Conscrypt is
  UNKNOWN (SP-09). Platform parser bugs.

## 3. Summary table

| # | Scenario | Result |
|---|---|---|
| T-01 | passive sniffing | prevented for content; metadata visible |
| T-02 | active MITM | prevented (needs `fp`) |
| T-03 | fake Mac | prevented |
| T-04 | fake phone | prevented without `ps`; limited with `ps` |
| T-05 | photographed QR | **limited** (race, human check) |
| T-06 | theft of `ps` | limited by rules; not preventable against local malware |
| T-07 | replay | prevented |
| T-08 | parallel use | prevented (one winner), winner may be wrong (T-05) |
| T-09 | race at consumption | prevented if serialized; to be tested |
| T-10 | rogue access point | prevented as T-02, T-03 |
| T-11 | IP/DNS spoofing | prevented (hints only) |
| T-12 | DoS | limited |
| T-13 | repeated attempts | limited; DoS by someone who sees the QR |
| T-14 | restart or crash | safe; half state recoverable |
| T-15 | identity change | prevented |
| T-16 | old QR | prevented |
| T-17 | compromised paired device | out of scope; Forget durability issue on Android |
| T-18 | pairing path bypass | prevented by design, to be proven by tests |
| T-19 | downgrade | depends on removing the plain-TCP path |
| T-20 | TLS stack behaviour | UNKNOWN until the spike |
