# Bridgey security status

Consolidated 2026-11-01 against `feature/multi-device` at `189462f` plus the uncommitted working tree
(`docs/QR_PAIRING_V1.md`, `security-knowledge/`, `.claude/agents/security-reviewer.md`). This is a
consolidation of existing evidence, **not a new audit**. No code, test or existing document was changed to
produce it.

**Update 2026-12-25** (documentation only; nothing was re-audited): since the TLS clean cut (2026-12-13) the control connection and QR
pairing run over TLS 1.3 (`docs/architecture/security/tls13/`), and the V1 transport, its application-layer AES-GCM record layer, its
pairing key, the SIGMA-I QR handshake and port 42459 are gone. Findings and statuses below that name those parts describe the code as of
their own date; they are not current. A new status consolidation for the TLS transport has not been written.

**Update 2026-11-09** (QR Pairing v1, `feature/multi-device` at `dcd4907` plus the uncommitted legacy
removal): sections A, C and D below are updated for QR Pairing v1 spec revision 6, its phase 1 crypto core
(`4616e77`), phase 2 integration (`dcd4907`) and the removal of the legacy new pairing (QR §8.2). Every other
section still describes 2026-11-01.

**Status labels**

| Label | Meaning |
|---|---|
| IMPLEMENTED | Present in the production code (file and line cited) |
| SPECIFIED | Written in a specification; no implementation found |
| TESTED | A specific test or recorded verification exists |
| PARTIALLY TESTED | Tests cover only part of the behaviour |
| OPEN | A problem or decision is still unresolved |
| UNKNOWN | Could not be verified from the repository or recorded evidence |

A specification is not proof of implementation. A unit test is not proof that the architecture is secure. A
hardware pass shows that the tested scenarios work, nothing more. Historical reports describe their own date.
Tests were **not re-run** for this document; test results below are as recorded at the date stated.

---

## A. Executive summary

- **Bridgey is not secure against an active attacker on the LAN.** `SECURITY.md:31–36` says so, and the
  code agrees. There is no TLS. The current TCP record layer uses one AES-GCM key in both directions, and
  `messageId` sits outside the authenticated ciphertext. Some control messages are plaintext. These are
  findings F3–F5, and all are OPEN.
- **The most urgent known flaw has been fixed.** F12 let an injected `pairing.offer` re-key a connected
  session. It is fixed in `189462f` (IMPLEMENTED, TESTED), together with F13 (crash), F15 (missing timeout)
  and most of F14 (unauthenticated cancel).
- **First pairing now runs only over QR Pairing v1** (IMPLEMENTED, HW-tested S23 ↔ M4 on 2026-11-08;
  legacy removal uncommitted). The six-digit legacy first pairing (F1, High) no longer exists in QR builds:
  legacy `pairing.*` serves only the reconnect of pinned devices (QR §8.2).
  - Spec `docs/QR_PAIRING_V1.md` revision 6; AI security reviews 1–7, all APPROVE WITH CONDITIONS; no
    human cryptographic review yet.
  - Residual: a photographed or shared QR can race the real phone (QR §9.5, §9.15b, "Limited"); the
    session after pairing still uses the v1 record layer (F3–F5).
- **Trusted reconnects are sound against signature forgery.** They require an ECDSA signature by the pinned
  identity over a transcript with fresh ephemerals (IMPLEMENTED). Their session state machine is now gated
  (F12 fix).
- **BLE is on by default** (BLE control plane release, 2026-11-17; release builds included). It has known
  open issues F7 and F8, now exposed to every user with Bluetooth on (see SV2-F7).
- **The security-reviewer agent now has an offline cryptography knowledge base.** P1 validated its integrity.
  The P1 pilot found 7 of 8 seeded defects in both arms. This is AI review support, **not an audit**.
- **No human cryptographic review has taken place.** Every source that discusses it says one is required
  before wider use.

---

## B. Security architecture

| Area | State | Status | Evidence |
|---|---|---|---|
| Device identity (Mac) | P-256 signing key. A **new** first identity on a Mac with a Secure Enclave is generated in the Secure Enclave (non-exportable; the Keychain holds only a reference this Mac can unwrap). Every existing identity, and every Mac without a Secure Enclave, keeps a software key stored in Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`); no automatic migration, because that would change the pinned public key. Reported as `MacIdentity.protection`. Same wire format for both. A Mac whose deviceId exists but whose key is gone (`.lost`), unreadable or conflicting is in a **recovery state**: no key is created silently; only the user's local Reset Identity creates a new one and removes every pairing (§C.3) | IMPLEMENTED (Secure Enclave HW-tested on M4 only; recovery state uncommitted) | `macos/Sources/BridgeyMac/IdentityKey.swift`; `Pairing.swift` `MacIdentity`; MD-11 `docs/md11/09-identity-trust-policy.md` F7 |
| Device identity (Android) | P-256 key in AndroidKeyStore (`PURPOSE_SIGN/VERIFY`), no StrongBox; `allowBackup="false"`; security level reported. A missing alias on an installation that had an identity is a **recovery state** (`IdentityLifecycle`), not a new key; only the user's Reset identity creates one and removes every pairing | IMPLEMENTED (recovery state uncommitted) | `android/.../PairingCoordinator.kt:3880–3888`; `AndroidManifest.xml:73`; MD-11/09 F7 |
| deviceId | Random UUID string. Pins are keyed by the exact string; the Mac validates UUID syntax | IMPLEMENTED | `MacTrustRegistry.swift:43–46`; `DeviceCore.kt:172–201` |
| Trust registry (Mac) | Keychain-backed map deviceId → identity key; write result checked and rolled back on failure | IMPLEMENTED | `MacTrustRegistry.swift:16–60`; 1 unit test (`MacTrustRegistryTests.swift`) |
| Trust registry (Android) | SharedPreferences, written with `apply()` (asynchronous, unchecked); mismatch check in `DeviceRegistry.remember`, whose result the legacy confirm path ignores | IMPLEMENTED | `DeviceCore.kt:86, 111, 124, 133, 172–201`; `PairingCoordinator.kt:3183` |
| TCP transport | Newline-delimited JSON over plain TCP, 65,536-byte frame limit. No TLS or WebSocket (both are future design) | IMPLEMENTED | `docs/protocol.md:3–22`; `SECURITY.md:27–40` |
| Session key | Ephemeral P-256 ECDH → HKDF-SHA-256 (salt = SHA-256(sessionId), info = `bridgey-pairing-v1`) → one 32-byte key | IMPLEMENTED | `ProtocolCrypto.swift:8–27` |
| Pairing code | First 4 bytes of **the session key** mod 10^6 (F2) | IMPLEMENTED | `ProtocolCrypto.swift:23–26` |
| Payload encryption | AES-GCM with a random nonce under the one session key in both directions (F4). `kind`, `sessionId` and `messageId` are not AAD (F5) | IMPLEMENTED | `ProtocolCrypto.swift:51–68`; MD-11/09 F5 |
| Signatures | ECDSA P-256 over `bridgey-auth-v1 \0 sessionId \0 ids \0 ephemerals`; NUL-joined, no length prefixes (F16) | IMPLEMENTED | `Pairing.swift:3518–3529`; `PairingCoordinator.kt:3163` |
| Confirmation proof | HMAC-SHA-256(session key, `bridgey-confirm-v1 \0 sessionId \0 deviceId \0 identityKey`) | IMPLEMENTED | `ProtocolCrypto.swift:30–49` |
| Replay protection (TCP) | Per-session set of 256 plaintext `messageId`s. The Mac evicts an arbitrary entry, Android the oldest. Not persistent, and not bound to the ciphertext (F3) | IMPLEMENTED | `Pairing.swift:4377–4381`; `PairingCoordinator.kt:3586, 3606–3608` |
| Handshake state machine | `HandshakeGate`: offer only on a fresh incoming session, answer only on our own dial, confirm only while verifying; anything else closes or is ignored | IMPLEMENTED, TESTED | `HandshakeGate.swift:20–41`, `HandshakeGate.kt`; `Pairing.swift:3490–3499`; `PairingCoordinator.kt:3096` |
| Handshake timeouts | Verification 120 s on both platforms; Android has a separate deadline watchdog | IMPLEMENTED, TESTED (HW 2026-10-29) | `Pairing.swift:2596`; `PairingCoordinator.kt:2162–2174, 3543` |
| Video/input channels | Channel key = HKDF(pairingKey, salt = SHA-256(sessionId, purpose, direction)); HMAC open/ack handshake; AES-GCM per frame; plaintext sequence header (F6); one key per channel for both senders (F17) | IMPLEMENTED, unit TESTED; no UI or injection consumer | `docs/protocol.md:643–757`; `TCPInputTransport.swift:100–102, 168–175` |
| BLE link | Authenticated link to an already trusted device; ephemeral ECDH + `bridgey-ble-auth-v1` signature; per-direction keys and sequence numbers; flag **on** by default since the BLE control plane release (2026-11-17) | IMPLEMENTED (on by default) | `docs/protocol.md:824–870`; `BridgeySettings.swift:114–116`; `BridgeySettings.kt:221` |
| BLE message allowlist | Media (`media.remote.*`) and the BLE control plane: notification post/remove (incl. call posts), call-only `notifications.action`, `notifications.dismiss`/`.dismissMany` from the target Mac (D3), clipboard, battery, find; never sync, replies, files, video, input or session control. Enforced by sender and receiver; link-only use needs the peer's last declared capability (its last session, or `features.link` over the current link, PROD-36) + local grant; notifications/calls only to the preferred target Mac | IMPLEMENTED, HW PASS 2026-11-17 (`docs/status/hw-ble-control-plane-2026-11-17.md`); security-reviewer on D1+D3 2026-11-17: PASS, no blockers (L1 fixed); on `features.link` + link media candidate 2026-11-29: APPROVE WITH CONDITIONS, F1–F3 fixed (writes bound to the current link, media opt-out honoured); deviation, owner to confirm: a link alone now writes LinkCapabilities (peer-declared booleans, every use still gated by the local grant) | `docs/protocol.md` "Delivery classes", "Notifications over BLE", "BLE control plane" |
| Key lifecycle | No rotation and no revocation protocol. Forget is local only. Ephemeral private keys are cleared on connect (F12 fix; `Pairing.swift:3310`, `PairingCoordinator.kt:3184`) | OPEN (F11, MD-11 F2) | Security v2 F11; MD-11/09 F2; `SECURITY.md:68–78` describes rotation as target |
| Feature authorization | Per-device switches exist, but a newly trusted device gets every globally enabled feature | IMPLEMENTED; policy OPEN | MD-11/09 F8 |
| Message authorization by transport | Delivery classes: `sessionOnly` by default; BLE only for the allowlisted kinds | IMPLEMENTED (per doc) | `docs/protocol.md:759–784` |

---

## C. Pairing security

### C.1 Existing pairing and trusted reconnect

- **New pairing:** ECDH, a six-digit code on both screens, user confirmation, then `pairing.confirm` with
  HMAC proof and signature. Status: IMPLEMENTED (`ProtocolCrypto.swift`, `Pairing.swift:2695–2716`).
- **The code can be ground (F1).** Nothing commits either side to its ephemeral key before the other side
  reveals its own.
  - Status: OPEN, High. Confirmed by design, but **not demonstrated or measured in a lab** (Security v2
    doc, "Corrections to F1").
- **Trusted reconnect:**
  - The peer must present the pinned identity key, and a mismatch is rejected (`registry.evaluate`,
    `ConfirmGate`).
  - **A pin never changes over the network** (security milestone 2026-11-07). A paired device that proves
    another key is blocked and listed as blocked; nothing it sends leads to a prompt, a code or a
    replacement. A mark is recorded only for the deviceId the session itself claimed and only after a valid
    proof and signature (`ConfirmGate`, review N2). That deviceId is still self-declared (mDNS `id` is
    public): any LAN device can claim a paired deviceId while the real one is offline and get it listed as
    "Blocked · presented a different security key". The mark means exactly that, not that the paired
    device changed; it never changes trust and clears on the next good connection (milestone review NEW-1).
    The earlier "Verify with code" re-verification was removed: any LAN device could provoke it and turn
    a code ceremony into a pin replacement (review N1).
  - The signature covers sessionId, both deviceIds and both ephemerals, and is verified against the pinned
    key.
  - Status: IMPLEMENTED.
  - Security v2 judged the signature sound against A1. That judgement was corrected for the session state
    machine, which is now fixed by the F12 gate.
- **Unsolicited and one-sided prompts (MD-11 F1).** Any LAN device can trigger a pairing prompt. A side that
  still holds a pin auto-confirms while the other side shows a code with nothing to compare. Status: OPEN.
- **The deviceId is claimed before the signature (F9 / "N6").** An unauthenticated claim can displace a
  handshake in progress. Status: OPEN, plausible, DoS only.

### C.2 QR Pairing v1

- **IMPLEMENTED** (`4616e77` phase 1 crypto core, `dcd4907` phase 2 integration; legacy removal uncommitted).
  Spec `docs/QR_PAIRING_V1.md` revision 6.
- **Design:**
  - The QR code carries a 256-bit secret, a pairing id, the Mac's deviceId and its key fingerprint.
  - TLS 1.3-style key schedule with the QR secret as external PSK, binder on M1, SIGMA-style signatures
    and Finished MACs, one AES-GCM record per direction, explicit P-256 point validation, strict decoders.
  - The Mac user accepts; the phone in hand showing "Click Accept on <Mac>" is the check (variant B), the
    check code stays as a label; after a stopped locked attempt in the same window the code must be
    compared (review 7 R7-1).
  - Modes `new` / `repair(target)`: recovery only in a repair session the user starts locally for one
    pinned phone (R1, R2); pins are written only by a compare-and-set `replacePin`; a replacement resets
    the device's settings (D6).
  - Hand-over to the v1 record layer (decision B); no new Mac↔Mac pairing (decision A).
- **Evidence:** shared vectors from an independent Python reference (byte-identical in Swift and Kotlin),
  negative tests and fuzzing (§11); responder/initiator state machines tested against peers built from the
  core; HW S23 ↔ M4: refresh, forget + new pairing, replacement after the phone lost its identity.
- **Reviews:** AI security reviews 1–7, code review and UX review; status per finding in spec §15.
- **Residual risks** (spec §13): F3–F7, the race with a photographed QR (§9.5, §9.15b), screen capture,
  no non-camera path (D5). It makes **pairing** resistant to MITM and grinding, not the session.

### C.3 Identity verification and user confirmation

| Path | Mechanism | Status |
|---|---|---|
| Legacy first pairing | Removed (QR §8.2): unpinned `pairing.offer`/`answer` refused before identify; `ConfirmGate` rejects unknown | IMPLEMENTED (uncommitted) |
| Legacy, one side already pinned | No code is shown any more; the device is listed with a hint and Re-pair (QR) where allowed | IMPLEMENTED (uncommitted) |
| QR first pairing | Out-of-band 256-bit secret plus key fingerprint, Mac Accept, phone screen as check (variant B) | IMPLEMENTED, HW-tested |
| Existing pins | Optional "verify this device" fingerprint comparison proposed | SPECIFIED as a proposal only (Security v2; QR §13) |
| Paired device presents another key | Blocked and listed ("presented a different security key"); no prompt, no code, no replacement; Forget is not suggested (anyone can provoke the mark) | IMPLEMENTED (uncommitted) |
| This device lost its own key | Local recovery state (Keychain/Keystore only, never a peer); Start Over creates a new key and removes every pairing; peers then re-pair it over QR | IMPLEMENTED (`ea641e8`) |
| QR recovery | A pin is replaced only inside a QR `repair(target)` session the user started locally for that one phone; on the Mac only for pins whose platform was authenticated over QR (E5); same key = refresh, another key = replacement with reset | IMPLEMENTED, HW-tested (replacement) |

**Trust-change rule.** A pin is created only by a QR pairing and removed by Forget. It is replaced only by a
locally started QR recovery. Nothing received over the
network changes it: not a different key, not an unauthenticated status or flag, not a timeout.

### C.4 Trust pinning

- **Mac:** synchronous, checked Keychain write (IMPLEMENTED).
- **Android:** QR pins are written with a checked `commit()` under `TrustTransactions.lock` (`replacePin`, IMPLEMENTED);
  legacy refreshes of existing pins still use `apply()`.
- **Pins from the old six-digit pairing** might in theory have come from an F1 MITM. There is no evidence of
  that, and forced re-pairing was judged unjustified. Status: OPEN decision.
- **Exact-string keys allow case variants.** Pins are keyed by the exact deviceId string, so a case-variant
  deviceId gets a separate pin. P1 pilot reviewers raised this repeatedly, and review 2 raised it as N6. The
  QR path compares by UUID value and never adds a second pin (§4.3, E3); legacy reconnect keeps exact
  strings. Status: mitigated for new pins.

### C.5 Open pairing questions

- Human cryptographic review of QR §4–§6 (OQ-1: PSK plus signatures; phone authenticated by `ps` plus the
  human check).
- Whether existing pins need a verification step.
- Default feature grants for a newly paired device (MD-11 F8).
- Platform facts still to check (QR spec §12, OQ-13/14): CryptoKit point validation, behaviour of
  `ContinuousClock` across sleep, and delivery of the lock notification.

---

## D. Security findings

ID prefixes: **SV2-** Security v2 doc (private Claude Docs document "Bridgey Security v2", tables F1–F11
and F12–F17); **MD11-** `docs/md11/09-identity-trust-policy.md` (its own F1–F9 numbering); **QR-**
`docs/QR_PAIRING_V1.md`; **KB-P1-** P1 pilot. Severity is as given by the source. "Confirmed" means
confirmed by the source, re-checked here only where an evidence column cites code.

| ID | Finding | Severity | Status | Evidence | Next step |
|---|---|---|---|---|---|
| SV2-F12 | `pairing.offer`/`answer` accepted on a connected session; re-key to attacker material | High | **FIXED** (IMPLEMENTED, TESTED) | `189462f`; `HandshakeGate.swift:29–32`; HandshakeGate tests (Mac 9, Android 12); HW 2026-10-29 | Keep regression tests |
| SV2-F13 | Early `pairing.confirm` reaches `pairingKey!` → Mac crash | Medium | **FIXED** | `HandshakeGate.swift:33–35` (confirm needs a pairing key); commit `189462f` HW note | — |
| SV2-F15 | No verifying-phase timeout | Low | **FIXED** (timeout); prompt part continues as MD11-F1 | `Pairing.swift:2596`; `PairingCoordinator.kt:3543` | — |
| SV2-F14 | Plaintext `pairing.cancel` ends a connected session | Low–Medium | **PARTIALLY FIXED**: ignored when connected; still plaintext during the handshake | `HandshakeGate.swift:36–37`; memory final audit 2026-10-29 | Authenticated cancel in record layer v2 |
| SV2-F1 | First-pairing MITM by grinding the six-digit code | High | **FIXED in QR builds (uncommitted legacy removal)**: no legacy first pairing remains (QR §8.2); pins from the old pairing stay (C.4) | Security v2 F1; QR §8.2; `ConfirmGate` | Commit; human crypto review of QR |
| SV2-F3 | Replay inside a TCP session (`messageId` outside AEAD, 256-entry cache) | Medium | **OPEN**: accepted residual risk for QR v1 | `Pairing.swift:4377–4381`; QR §13 | Record layer v2 |
| SV2-F5 | Unauthenticated metadata and plaintext control messages | Medium | **OPEN** | MD11-F5; `docs/protocol.md:19–21` | Record layer v2 |
| SV2-F11 | No identity rotation or revocation; Mac key in software | Medium | **OPEN**, partly addressed: new Mac identities use the Secure Enclave; existing Mac identities stay software; Android Keystore level is reported (`IdentityKey.kt`), not enforced; a lost or unusable own key is an explicit local recovery (Reset Identity, pairings removed), never a silent new key; no signed rotation; revocation is Forget | `Pairing.swift:4719–4731`; `SECURITY.md:68–78` (target only) | Secure Enclave/StrongBox experiment; rotation design |
| SV2-F6 | Input-event replay on the dedicated channel (sequence header unauthenticated) | Medium (experimental feature) | **OPEN** | Security v2 F6; `TCPInputTransport.swift:102, 168–175` | Record layer v2 before KVM ships |
| SV2-F4 | Reflection between directions (one key both ways) | Medium-low | **OPEN** | `ProtocolCrypto.swift:51–57` | Record layer v2 |
| SV2-F7 | BLE: phone reveals its identity before the Mac authenticates | Low–Medium | **OPEN** (BLE on by default since 2026-11-17: exposed) | Security v2 F7; QR §13 | BLE handshake v2 (P3, SIGMA-I) |
| MD11-F1 | Unsolicited and one-sided pairing prompts train blind confirmation | (not rated) | **FIXED (uncommitted)**: no legacy code prompt; a pairing starts only from "Pair New Phone…" / "Scan pairing code" | MD-11/09 §3 F1; QR §8.2, §10.3 | — |
| MD11-F8 | New device gets every globally enabled feature | (not rated) | **OPEN decision** | MD-11/09 §3 F8 | Product decision on default grants |
| QR-REV2 | Review 2 conditions N1–N12 for the QR spec | per item | **FIXED**: normative since rev 4, implemented in `4616e77`/`dcd4907`, N1 completed by the legacy removal | `docs/QR_PAIRING_V1.md` §15.1 | — |
| QR-9.15b | A photographed or shared QR (or a device showing the target's `mid`) can race the real phone and take over the chosen repair target | Low (Limited) | **OPEN, accepted**: one offer, first valid M1 locks it, the phone screen shows the loser "already used", Mac Accept; code comparison required after a stopped attempt (R7-1) | QR §9.5, §9.15b, §13 | Mode binding in CTX (QR §14 item 7) |
| PAIRAGAIN-1 | Interim "Pair Again…" (forget + six-digit pairing) offered from the unauthenticated `paired:false` hint (QR review 3, R3-4) | Medium | **FIXED (uncommitted)**: `forgetAndPairAgain` and every "Pair Again" removed; hints only explain and show the local Re-pair (QR) where allowed | QR §8.2 item 6 | — |
| REVERIFY-1 (committed `ea641e8`) | Re-verification with the six-digit code (9d15faa) let any LAN device provoke a pin replacement (review N1, High); rejected state bound to an unauthenticated deviceId (N2); global request flag vs. session (N3); timing guard presented as security (N4); unauthenticated `reverify`/`identity_changed` (N5); 120 s waits (N7); no request expiry (N8); docs claimed pins never change (N9) | High | **FIXED (uncommitted)**: mechanism removed; `ConfirmGate` binds blocking to the authenticated session; no flags, statuses or long waits remain; docs updated. N6 (Android hold race) fixed by `CompletionGate` | `DeviceCore.swift/.kt` `ConfirmGate`, `CompletionGate`; `IdentityTrustTests` | Security review of the milestone diff |
| LEG-PV | Legacy Android ECDH decodes the peer point with no explicit on-curve check; relies on the provider | (not rated) | **OPEN, potential**: provider behaviour UNKNOWN | `PairingCoordinator.kt:3797, 3859–3866`; QR §14 item 3 | Explicit validation plus negative test |
| SV2-F2 | Pairing code taken from the session key (~20 bits disclosed) | Low | **OPEN** | `ProtocolCrypto.swift:23–26`; MD11-F6 | Separate labelled outputs (wire change) |
| SV2-F8 | BLE admission exhaustion (4 slots × 10 s) | Low | **PARTIALLY MITIGATED** (2026-11-13): a newcomer evicts the oldest unauthenticated connection ≥ 3 s old, so a passive slot holder no longer blocks the Mac. Residual: an active attacker cycling connections faster than 3 s with rotating addresses still blocks it (pinned by `BleLinkLimitsTest.residual…`); raw link-layer connections are not covered (HW unverified) | Security v2 F8; `docs/protocol.md` BLE "Limits"; security review 2026-11-13 | Admission ticket with BLE P3: `docs/ble-p3-admission-ticket.md` (needs crypto review) |
| SV2-F9 | Unauthenticated deviceId claim displaces a handshake in progress | Low | **OPEN**: plausible, DoS | Security v2 F9; `DeviceCore.swift:213–215` | Bind identification to the signature |
| MD11-F2 | Forget is local only; the forgotten peer keeps dialing (prompt loop) | (not rated) | **OPEN** | MD-11/09 §3 F2 | Local deny-list (no wire change) |
| MD11-F3 | Pinned-key mismatch loops with no guidance | (not rated) | **UNKNOWN**: not re-checked since 2026-10-13 | MD-11/09 §3 F3 | Re-check against current code |
| SV2-F16 | NUL-joined transcripts without lengths; ids not validated; arbitrary replay eviction | Info | **OPEN** | `Pairing.swift:3518–3523, 4379` | Length-prefixed encoding in v2 |
| SV2-F17 | One key per input/video channel for both senders; Security v2 table was wrong | Low (fact correction) | **OPEN** (documentation) | Security v2 F17 | Covered by record layer v2 |
| CALL-1 | Call commands are not bound to one call: notification action tokens are deterministic (`H(notificationId, index)`) and every call of an app (and Samsung's in-call notification key) reuses one id, so a replayed or late `notifications.action` Answer of an earlier call could answer a later one; reachable today only via SV2-F3 (replay inside a TCP session) | Medium (Answer opens the microphone) | **OPEN** (found 2026-11-15 in the Calls discovery) | `BridgeyNotificationListenerService.kt` `notificationActionToken`, `callIdentitySeed`; features/calls/README.md | `callInstance` + `requestId` (at most once) + `generation` for call commands on TCP and BLE alike; prerequisite for BLE Call Signalling v1 |
| PA-P1 | Phone & Messages served any routed paired Mac (read SMS/contacts, send SMS) | Medium | **FIXED** 2026-11-24 (84b4a40 + review S1/S2/S4): per-Mac grant `labs.phoneApps.macs`, checked per request and per queued answer; Forget removes it; one-time migration grants only the preferred/only Mac | security review 2026-11-24 (PROD-16); `PairingCoordinator.kt` `handlePhoneApps`, `sendPhoneApps` | HW test |
| PA-P2/S3 | Replayed `sms.send` / `mms.*` envelope (messageId outside the AEAD) sends the text again | Medium | **MITIGATED**: `clientId` (inside the AEAD) sent once per session for its whole life, and per Mac for 10 min on the monotonic clock over BLE; residual: a replayed MMS header mid-transfer drops that MMS (DoS) | SV2-F3; `PhoneAppsSentIds` | Record layer v2 |
| PA-S5 | `kind` not authenticated: a phone ciphertext can be relabelled as another phone kind | Low | **OPEN** (no harmful case found; only `sms.send` sends) | SV2-F5; `FeatureRouter.kt` | `"kind"` inside each phone payload, or record layer v2 |
| PA-P3..P6 | Media OOM, background start for every action, MMS PDU and Mac voice/video temp files left behind | Low | **FIXED** 2026-11-24 (84b4a40): one media read per Mac, BAL only for Open activities, leftovers removed at start | security review 2026-11-24 | — |
| PA-C1..C4 | Phone window calls (`calls.request`) from a non-routed Mac and over BLE: any paired Mac could have the phone call (direct calls: no tap); 25 link pages overflow the BLE queue; global call rate limit; call answer not bound to the phone | Medium | **FIXED** 2026-11-25 (uncommitted): a non-routed Mac only while allowed for Phone & Messages and always with confirmation; 3 s per Mac + 1 s overall, atomic; link pages paced by the queue, one paged answer per Mac; answer taken only from the asked phone | security review 2026-11-25; `PairingCoordinator.kt` `callRequestGate`, `awaitLinkRoom`; `Pairing.swift` `receiveCallAnswer` | HW test (2 Macs, BLE, 500+ contacts) |
| SV2-F10 | Downgrade during version negotiation | n/a today | **NOT APPLICABLE** (no negotiation exists) | Security v2 F10 | Design anti-downgrade into v2 |
| DOC-1 | Docs describe target design next to current behaviour (see section I.2) | Low | **OPEN** | Section I.2 | Update docs with the QR implementation (QR §14 item 2) |

---

## E. Security testing

| Evidence | What it shows | What it does not show | Status |
|---|---|---|---|
| HandshakeGate unit tests (Mac 9 tests, Android 12) | The gate's decision table rejects or ignores handshake messages in wrong states | That every pairing message goes through the gate; end-to-end behaviour | TESTED |
| Shared crypto vectors `protocol/test-vectors/crypto-v1.properties` + `ProtocolCryptoIntegrationTests` (2 + 2) | Swift and Kotlin agree on ECDH, HKDF, code, confirmation proof and AES-GCM | That the construction is secure (F2 is *encoded* in the vector) | TESTED |
| ChannelSecurity tests (10 + 10), Reliability tests (5 + 16), MacTrustRegistry test (1) | Channel key derivation, sealing, retry behaviour, registry storage | Replay or reflection resistance of the TCP record layer | PARTIALLY TESTED |
| Full suites at `189462f` | Mac 676 and Android 688 tests passing on 2026-10-29 (commit message) | The current state; not re-run for this document | Historical TESTED; current UNKNOWN |
| CI: CodeQL `security-extended`, SARIF gate, Dependency Review | Static findings and dependency checks per workflow description | Protocol security (the doc says so) | Described in `docs/security-testing.md:9–48`; current CI result UNKNOWN |
| Negative tests: discovery fields, manifest, URL validation, request-sequence replay | Listed boundary behaviour | Active-attacker resistance | Described in `docs/security-testing.md:15–39`; not re-verified |
| HW hotfix test, 2026-10-29 (S23 + MacBook Air M4) | Double offer and early confirm close the session; no Mac crash; 120 s timeout despite heartbeats; reconnect after Wi-Fi off/on | General security; Android paths at code level beyond the scenarios | TESTED (scenarios) |
| HW: forget, re-pair with code, UI cancel after hotfix | Commit `189462f` says these "work"; session notes from the same day say "not yet" | — | **UNKNOWN** (sources conflict) |
| HW BLE B1, 2026-10-16/17 | Interop handshake, stability, range behaviour | Resistance to an untrusted third device (listed as not done) | PARTIALLY TESTED |
| HW multi-device, 2026-10-04 | Independent peer relationships on real devices | Security properties | `docs/status/hw1-multi-device-2026-10-04.md` |
| QR spec security reviews 1 and 2 (AI) | Design-level issues; APPROVE WITH CONDITIONS both times | Implementation (none exists); human cryptographic review | Review 1 in spec §15; review 2 not in repo |
| P1 crypto-KB pilot, 2026-10-31 | The reviewer detects 7/8 seeded defects with and without the KB; KB citations are real | Production security of Bridgey; that the KB improves verdicts | See section F |
| Lab measurement of F1 grinding cost | — | Not done (Security v2 lists it as planned) | OPEN |
| QR negative tests, fuzzing, shared vectors | — | Specified in QR §11 only | SPECIFIED |

---

## F. Cryptographic knowledge base

- **Location.** `security-knowledge/` (uncommitted): 66 files, about 1.6 MB, with a gitignored `_cache/`
  (NIST texts, about 11 MB). The P1 archive is at `~/projekty/bridgey-hw1/security-kb-p1/`. It is
  **outside this repository**, not `security-kb-p1/` in the repo root.
- **Integrity (P1, 2026-10-31).** All three checks passed:
  - `tools/verify.py` reports OK.
  - An independent check found all 24 section maps match their SHA-256, and all 1227 map rows start on
    their heading.
  - All card citations point inside the right section, and 44 claims checked against their cited text are
    supported.
  - The live RFC status (9846 obsoletes 8446; 9973 obsoletes 8773) and errata counts match `sources.yaml`.
- **Integrity gaps** (proposed, not changed):
  - The RFC 8446 and RFC 8773 maps carry no OBSOLETED banner.
  - 10 card citations use a short form without a file path.
  - `verify.py` checks only hashes.
- **security-reviewer agent.** The new evidence and citation rules (deviation register, classification,
  self-check) are loaded. A probe with zero file reads confirmed this
  (`.claude/agents/security-reviewer.md`, uncommitted).
- **P0 pilot (2026-10-31).** 8/8 seeded defects found in both arms. It exposed a map bug, which was fixed:
  form feeds had been counted as line breaks.
- **P1 pilot (2026-10-31), 8 variants × 2 arms:**
  - **Detection:** 7/8 in both arms. Variant 04 (`pid` removed from the transcript) was noticed but judged
    harmless.
  - **Citations:** in the KB arm, 106/106 citations marked `read` are backed by real reads, with 0
    non-existent sections.
  - **Weaker than P0:** the KB arm never opened cards or RFC 9846 App. F.1/F.1.1, and rated several defects
    lower than in P0.
- **Experiment limits.** These are measured, not hypothetical:
  - one run per variant;
  - grading was not blind;
  - the same model family wrote the KB, the variants and the reviews;
  - the baseline arm was contaminated by the agent definition and memory notes (RFC 8446 → 9846,
    8773 → 9973);
  - there was no control on an unmodified specification.
- **Hypotheses, not yet shown:**
  - that the KB raises detection or verdict quality;
  - that a severity rubric would reduce variance.
- **P2 proposals:**
  - a severity rubric;
  - mandatory App. F reading for key-schedule deviations;
  - a heading check in `verify.py`;
  - three or more runs per variant, plus a control;
  - local sources for SIGMA and Selfie.

---

## G. Open risks and decisions (by severity and practical impact)

1. **SV2-F1: grindable first pairing** (High).
   - **Problem:** an attacker on the LAN during first pairing can MITM both sides.
   - **Why it matters:** the result is lasting and silent. It is the only finding that leads to persistent
     compromise.
   - **Confidence:** confirmed by design; the attack cost was never measured.
   - **Missing evidence:** a lab measurement, and an implementation of the fix.
   - **Needed:** QR spec revision 3, re-review, human crypto review, then implementation. A
     commitment-based fix is the alternative.
2. **SV2-F3/F4/F5: record layer v1 is not secure against an active on-path attacker** (Medium).
   - **Problem:** replay, reflection, and forged plaintext control messages.
   - **Why it matters:** this covers every session, including after QR pairing (QR §13).
   - **Confidence:** confirmed by design and code.
   - **Missing evidence:** a specification for record layer v2.
   - **Needed:** a v2 specification, review, human review, then implementation.
3. **SV2-F11: no rotation; the Mac key is in software** (Medium).
   - **Problem:** a compromised or reset key needs a manual forget and re-pair.
   - **Confidence:** confirmed gap.
   - **Missing evidence:** Secure Enclave feasibility (E2 experiment).
   - **Needed:** a key-storage decision and a rotation design.
4. **SV2-F6: input replay** (Medium, experimental).
   - **Why it matters:** it matters only once KVM injection ships.
   - **Confidence:** confirmed by design.
   - **Needed:** a gate requiring record layer v2 before input injection is enabled.
5. **MD11-F1 and MD11-F8: pairing ceremony and default grants.**
   - **Why it matters:** blind confirmations and broad default access magnify any pairing error.
   - **Confidence:** confirmed behaviour; impact not quantified.
   - **Needed:** a UX and product decision.
6. **QR-REV2: conditions N1–N12 not recorded in the repository.**
   - **Why it matters:** the conditions can be lost before implementation starts.
   - **Needed:** record them in revision 3.
7. **LEG-PV: legacy Android point validation** (potential).
   - **Missing evidence:** how the provider behaves with invalid points.
   - **Needed:** an explicit check and a negative test.
8. **SV2-F7/F8/F9: BLE privacy, BLE admission DoS, and deviceId displacement** (Low to Low–Medium).
   - **Why it matters:** BLE is on by default since 2026-11-17, so these are exposed to every user with Bluetooth on.
   - **Needed:** handle these with BLE P3 and v2 identification.
   - **Progress:** F8 partially mitigated on 2026-11-13 (passive slot holding); the residual needs
     the P3 admission ticket (`docs/ble-p3-admission-ticket.md`).
9. **DOC-1: documentation drift** (section I.2).
   - **Why it matters:** readers may believe target guarantees are current.
   - **Needed:** an update together with the QR implementation.
10. **Human cryptographic review: not done.**
    - **Why it matters:** every security source requires it before wider distribution.
    - **Needed:** an owner decision on who reviews, and when.

---

## H. Recommended roadmap (in order; not all at once)

1. **Security fixes (no wire change first)**
   1. Record QR review 2 conditions N1–N12 in the spec, then write revision 3.
   2. Add explicit legacy point validation on Android with a negative test (LEG-PV).
   3. Add a local deny-list for forgotten devices (MD11-F2) and stop the mismatch loop (MD11-F3, after
      re-checking it).
2. **Specification completion**
   1. Finish QR Pairing v1 revision 3 and run security review 3.
   2. Write the record layer v2 specification, covering F3–F6, F16, F17, authenticated cancel and
      anti-downgrade (F10).
   3. Make a product decision on default feature grants (MD11-F8).
3. **Testing**
   1. Re-run both full suites and record the results against the current commit.
   2. Measure the F1 grinding cost in a lab, on own devices only.
   3. Implement the QR negative tests, shared vectors and fuzzing (QR §11) together with the QR code.
   4. Settle the conflicting hotfix HW evidence: do a forget, re-pair and UI-cancel test.
4. **Independent review:** a human cryptographic review of QR §4–§6, and later of record layer v2, before
   any build is given to anyone other than the developer.
5. **Agents and KB, long term**
   1. Work on P2: severity rubric, App. F routing, heading check in `verify.py`, repeated runs plus a
      control.
   2. Add SIGMA and Selfie as local sources.
   3. Decide whether to commit `security-knowledge/` and the agent definition.

---

## I. Evidence and references

### I.1 Sources used

- **Code at `189462f`:**
  - Mac: `macos/Sources/BridgeyMac/ProtocolCrypto.swift`, `HandshakeGate.swift`, `Pairing.swift`,
    `MacTrustRegistry.swift`, `DeviceCore.swift`, `TCPInputTransport.swift`, `BridgeySettings.swift`.
  - Android: `android/app/src/main/java/dev/bridgey/android/PairingCoordinator.kt`, `DeviceCore.kt`,
    `HandshakeGate.kt`, `BridgeySettings.kt`, `AndroidManifest.xml`.
- **Tests and vectors:**
  - Mac: `macos/Tests/BridgeyMacTests/{HandshakeGate,ProtocolCryptoIntegration,ChannelSecurity,Reliability,MacTrustRegistry}Tests.swift`.
  - Android: `android/app/src/test/java/dev/bridgey/android/{HandshakeGate,ProtocolCryptoIntegration,ChannelSecurity,Reliability}Test.kt`.
  - Vectors: `protocol/test-vectors/crypto-v1.properties`.
- **Repository documents:** `SECURITY.md`, `docs/protocol.md`, `docs/security-testing.md`,
  `docs/QR_PAIRING_V1.md`, `docs/md11/09-identity-trust-policy.md`,
  `docs/status/hw1-multi-device-2026-10-04.md`, commit message of `189462f`.
- **Knowledge base and agent:** `security-knowledge/` (`index.md`, `sources.yaml`, `tools/verify.py`),
  `.claude/agents/security-reviewer.md`.
- **Outside the repository:**
  - The Security v2 document (private Claude Docs, read 2026-11-01): finding tables F1–F11 and F12–F17,
    corrections to F1, hotfix plan.
  - The P1 archive `~/projekty/bridgey-hw1/security-kb-p1/` (`scratchpad-p1/P1_RESULTS.md`, `README.md`,
    `ARCHIVE_REPORT.md`).
  - Session notes for HW results and QR review 2. These are not repository evidence and are marked as
    such where used.

### I.2 Contradictions between documentation, specification and code

| # | Document says | Code or other source says | Evidence |
|---|---|---|---|
| 1 | `docs/protocol.md:112–118`: offer/answer carry nonces; HKDF binds ordered keys, nonces, deviceIds and version into `info`; separate verification and session keys | HKDF salt = SHA-256(sessionId), info = constant `bridgey-pairing-v1`; no nonces; the code is taken from the session key | `ProtocolCrypto.swift:8–27` |
| 2 | `SECURITY.md:44–46`: identity in Keychain/Secure Enclave, non-exportable | Mac: Secure Enclave only for identities created after hardware-backed keys; existing identities remain software P-256 keys stored as Keychain data | `Pairing.swift:4719–4731` |
| 3 | `SECURITY.md:50–52`, `docs/protocol.md:37, 48`: TLS 1.3 / TLS WebSocket | Plain TCP with application-layer AES-GCM (both docs label this as target design) | `docs/protocol.md:3–22` |
| 4 | `docs/protocol.md:62–66`: persistent per-peer replay window | 256-entry, session-local set (acknowledged at `protocol.md:21`) | `Pairing.swift:4377–4381` |
| 5 | `SECURITY.md:74–76`: authenticated key rotation | No rotation protocol exists (SV2-F11) | Security v2 F11 |
| 6 | `SECURITY.md:47–48`, `docs/protocol.md:117`: six-digit code as the target pairing | QR spec makes QR the only new-pairing path; both docs to be updated with the implementation | QR spec header and §14 item 2 |
| 7 | QR spec §14 item 2: `protocol.md` "describes nonces and a six-digit code that the code does not implement" | The six-digit code *is* implemented; the nonces are not. The spec wording is ambiguous or partly wrong | `ProtocolCrypto.swift:23–26` |
| 8 | Commit `189462f`: HW forget, cancel and re-pairing "work" | Session notes of the same day: real forget + re-pair with code and UI cancel "not yet" | Commit message; session notes |
| 9 | QR spec §15 lists review 1 only | Review 2 (N1–N12) took place according to session notes; not recorded in the spec | `docs/QR_PAIRING_V1.md:790–826` |
| 10 | QR spec §6.4: synchronous, checked pin write via `DeviceRegistry` | Android `DeviceRegistry` writes SharedPreferences with `apply()`; a requirement for the QR implementation, not yet met | `DeviceCore.kt:111, 124, 133` |
| 11 | Security v2 F-numbers and MD-11/09 F-numbers overlap (e.g. "F1", "F5") | Different findings under the same labels | This document uses the SV2- and MD11- prefixes |

### I.3 Could not be verified (UNKNOWN)

- Current test-suite results: not re-run. The last record is 676 / 688 passing at `189462f`.
- Current CI or CodeQL status.
- Android provider behaviour for invalid EC points on the legacy path.
- Content of QR review 2 conditions N1–N12 from repository sources.
- HW forget, re-pair and UI cancel after the hotfix (sources conflict).
- Whether MD11-F3 (mismatch loop) still behaves as described on 2026-10-13.
- The "Mac reconnect attempts reset after auth" open item, from session notes only.
- Whether a Time Machine restore can move the Mac identity key (MD-11/09 F7, marked [N]).
- The real F1 attack cost.
