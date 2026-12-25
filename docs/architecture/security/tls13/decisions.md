# Decision register (revision 2)

Status values: **APPROVED** (owner decided), **PROPOSED** (recommended here, not decided), **OPEN** (no
recommendation, equal options, or an owner trade-off), **BLOCKED** (needs the named spike or review). No
PROPOSED, OPEN or BLOCKED item may be treated as decided. APPROVED items come from the owner's instruction of
2026-12-03 unless another source is named. Spikes S1–S9 and milestones are in [migration.md](migration.md) §7.
Changes against revision 1 are marked **(rev 2)**; the reasons are in [remediation.md](remediation.md).

The owner's direction-level entry is in the personal decision log outside git; this register is the technical record.

## Approved

| ID | Decision | Source |
|---|---|---|
| D01 | TCP (control, video, input) uses native TLS 1.3 | owner |
| D02 | macOS: Network.framework and Security.framework; Android: platform Conscrypt | owner |
| D03 | Android `minSdk` 31 (`android/app/build.gradle.kts` still has 26; changed with implementation) | owner; exporter is API 31 [V] |
| D04 | Existing pairing identity is authoritative: P-256 pins unchanged, no re-pairing | owner |
| D05 | Mutual authentication with explicit trust verification against pins | owner |
| D06 | TLS 0-RTT disabled (enforcement and verification: D33) | owner |
| D07 | BLE uses the Noise Protocol Framework; GATT remains the physical transport | owner |
| D08 | Native Swift and Kotlin Noise implementations preferred over Rust FFI | owner (preference) |
| D11 | X25519 for the Noise handshake; the existing P-256 identity authenticates the Noise session | owner |
| D14 | One shared Telun application protocol; separate TLS and Noise adapters | owner |
| D29 | Human cryptographic review is required before wider use and is recorded, not a blocker for implementation | standing project rule |
| D31 | The Gaming UDP proof of concept is outside the production scope | owner |

## Proposed

| ID | Proposal | Evidence / dependency |
|---|---|---|
| D12 **(rev 2)** | Noise `XXpsk0` with a per-pair admission key; initiator identity in message 3 verified before the responder reveals identity or signs; responder signs the **final** handshake hash in the first transport message; per-link X25519 statics | architecture.md §7; identity-model.md §8; S6; review R2 |
| D15 | Control channel keeps NDJSON framing and the 64 KiB cap; `nonce`/`ciphertext` envelope fields are dropped inside TLS | architecture.md §4.2 |
| D17 **(rev 2)** | Identity binding: **I-B primary** (per-launch throw-away certificate plus a per-session identity signature over a TLS exporter); **I-C fallback** (identity-issued per-launch leaf, validity ≤ `Vmax`) usable only if the owner accepts the bounded weakening of identity-model.md §3. Generation counters removed | identity-model.md §3–§7; review R1, R6; depends on D19, S3 |
| D20 | Video and input stay separate TLS connections with the same authentication and a single-use `channelToken` issued on the control channel (expiry and listener limits to be added, review R10) | architecture.md §4.3 |
| D21 **(rev 2)** | Capability announcement, per-device state model `V1_ONLY → TLS_ANNOUNCED → TLS_REQUIRED` plus derived `RECOVERY`, explicit local override, born-TLS for new capable pairs, no fallback after TLS failure; pairing listener exempt from the ratchet | migration.md §3; review R4 |
| D23 | Legacy retirement only when the conditions in migration.md §8 hold | migration.md §8 |
| D26 **(rev 2)** | Identity lifecycle: no persistent TLS identity state under I-B; Reset identity and QR repair reset transport state; forget deletes by prefix and is local | identity-model.md §9; migration.md §5–§6; review R6 |
| D32 | Extract the transport adapter (UP-2/UP-3) before wiring TLS; `SecureChannel` seam; `PairingChannel` is a separate type with no peer identity | architecture.md §3; pairing.md §3.1 |
| D33 **(rev 2)** | Tickets, resumption and early data are disabled **and verified** by requirements E1–E7 (capture, OpenSSL, negative tests); the API is not trusted as evidence | architecture.md §4.1a; review R5; S9 |
| D39 **(rev 2)** | An explicit unauthenticated bootstrap state: a pairing listener that exists only during an active QR offer, on its own port or ALPN, accepting only `qrpair.*`; the normal listener never admits unpinned peers | pairing.md §3 |
| D40 **(rev 2)** | Transport state is stored outside the pin record, keyed by `(UUID value, SHA-256(identity key))`; synchronous writes; write failure fails closed | migration.md §5 |
| D10 | QUIC and stream multiplexing are not adopted | Android has no QUIC server [D]; P8 measures whether separate TCP connections are needed |

## Open

| ID | Question | Notes |
|---|---|---|
| D09 | Noise implementation source: vetted library per platform or in-tree code against published vectors; must support `psk` modifiers | not by popularity; some candidates state they are unaudited |
| D13 | Noise cipher: ChaChaPoly or AESGCM | ChaChaPoly easier on JCA counter nonces per reviewer; availability on API 31–32 [U, S6] |
| D18 | Where an I-C leaf key lives (only if I-C is used) | under I-B the TLS leaf is throw-away and in memory |
| D19 **(rev 2)** | Exporter policy: the primary path (I-B) **requires** the exporter; "no weakening of authentication" and "exporter not a deployment prerequisite" cannot both hold for it | owner trade-off; if S3 fails: I-C with accepted `Vmax`, or those pairs stay on v1 |
| D22 | New port or ALPN on 42458, for the normal and the pairing listener | S8 |
| D24 | QR bootstrap flow of pairing.md §3.2 versus keeping QR v1 crypto until retirement | needs security-reviewer |
| D24a **(rev 2)** | Which QR version a Mac shows during coexistence (`v=1` or `v=2`) | an older phone scanning `v=2` gets "Update Telun" |
| D25 | Mac↔Mac first trust: M1 camera, M2 pasted pairing URI; M3 short code not proposed; requires changing QR §8.2 items 3, 5 | security-reviewer first |
| D27 | `Vmax` and clock-skew policy (only if I-C is used) | |
| D28 | Performance acceptance thresholds | owner, after baselines S7 |
| D30 | Whether to narrow the BLE message kinds (`PeerDelivery`) | affects public claims |
| D35 **(rev 2)** | `TLS_ANNOUNCED` deadline (value, or none), override expiry, coexistence length | migration.md §3; no number is proposed |
| D36 | How a peer learns it was forgotten | proposal: it does not; local hint only, never a trusted signal |
| D38 **(rev 2)** | Protection of the BLE admission key (plain store, or wrapped by Secure Enclave / Keystore) | architecture.md §7.2 |

## Blocked

| ID | Question | Blocked on |
|---|---|---|
| D16 | The existing Secure Enclave key directly as the TLS identity | S1; no `SecKey` form known; a new key changes the pin (D04) |
| D34 | Change macOS signing (entitlements, provisioning profile) if a Secure Enclave `SecKey` is used | S1; not needed under I-B or I-C with an in-memory leaf |
| D37 | Exporter equality across macOS, Android and OpenSSL | S3 |

## Phase C decisions (2026-12-11)

Details and consequences: [phase-c-plan.md](phase-c-plan.md) section 1.

| ID | Status | Decision |
|---|---|---|
| D22 | **APPROVED (provisional port)** | separate TLS port, v1 stays on 42458; TLS port **42459** pending confirmation (the manual BLE POC under `experiments/` also uses it) |
| D21 | **APPROVED, in Phase C** | ratchet `V1_ONLY → TLS_ANNOUNCED → TLS_REQUIRED`; born-TLS for new pairs stays tied to D24/D24a (QR), outside Phase C |
| D35 | **OPEN** | v1 end date, deadline and override expiry: no value; the machine takes them as optional parameters |
| D-B1 | **APPROVED**, app part **superseded by D-M1** | TLS transport needs macOS 15+; ~~the app target stays macOS 13~~ |
| D-M1 | **APPROVED** (2026-12-13) | the whole app requires macOS 15+: V1 is removed without migration, so below the TLS minimum there would be no connection at all (same reasoning as D-P1 for Android) |
| D-C1 | **APPROVED** | Android variant A: app `minSdk` 26, TLS API 31+; if safety or compatibility cannot be shown, stop and present variant B |
| D-C2 | **APPROVED** | Phase C covers the control connection only; video, input and `channelToken` unchanged |
| D-C3 | **APPROVED** | no "purpose" field and no other wire change without a separate decision and new vectors |

### Update 2026-12-11 (second owner answer; the table above stays as the earlier record)

Labels as in [phase-c-plan.md](phase-c-plan.md) section 0 (PROVISIONAL = an approved working value that is not yet a verified fact).

| ID | Status | Change |
|---|---|---|
| D22 | **PROVISIONAL** | 42459 confirmed as the preliminary production TLS endpoint; repository check recorded in phase-c-plan.md section 2 (only the manual BLE POC uses it); other software on user machines not checked |
| D22 | **DECIDED** (2026-12-13, TLS step 5d) | V1 is removed, so TLS moves to **42458** (the port V1 used); 42459 is no longer used by the app |
| D-C4 | **APPROVED** | discovery: additive TXT key `tls=<port>` on `_bridgey._tcp.`; no second service type; the key is an unsigned hint, never identity or trust |
| D-C5 | **APPROVED** | new pairs start in `V1_ONLY` (born-TLS needs D24/D24a, not opened) |
| D-C6 | **APPROVED as direction, structure PROVISIONAL** | TLS availability announced by an additive top-level field `transports` in the encrypted v1 `features.update`; the announcement never moves the ratchet; compatibility with builds older than 2026-08-15 UNVERIFIED |
| D-C7 | **APPROVED** | leaf rotation: at listener start and every 24 h; existing connections not interrupted |
| D21 | **APPROVED, with open conflicts** | the 2026-12-11 rules (announcement never advances the ratchet; `TLS_REQUIRED` only after a verified `tls.auth`) differ from migration.md rows 1 and 3 (OQ-R1, OQ-R2 in phase-c-plan.md section 4.5); the earlier text of D21 is kept unchanged |
| P9 | **PROVISIONAL** | values stay design inputs until checked against the real scheduler (phase-c-plan.md section 7) |
| D35 | **OPEN** | unchanged; no date, no automatic end of migration |

### Update 2026-12-11 (third owner answer: state machine rules R1-R4; earlier tables and updates stay as the record)

| ID | Status | Change |
|---|---|---|
| R1 | **APPROVED** | `V1_ONLY → TLS_ANNOUNCED` on receipt of the peer's TLS announcement. `TLS_ANNOUNCED` is a non-restrictive persistent record of a declared capability: it changes no security requirement, does not forbid v1, proves neither that TLS works nor the peer's identity, and cannot cause `TLS_REQUIRED` |
| R2 | **APPROVED** | `TLS_ANNOUNCED → TLS_REQUIRED` only after a successful `tls.auth`; **no** transition by deadline, pair age or D35 |
| R3 | **APPROVED** | declared (TLS_ANNOUNCED), verified (`tls.auth` succeeded) and required (TLS_REQUIRED) are distinct; the unsigned TXT `tls=<port>` replaces none of them |
| R4 | **APPROVED** | fail-closed: after `TLS_REQUIRED` no automatic return to v1, no downgrade from a missing or forged TXT, no fallback after a TLS failure; the override stays separate, bounded and auditable; an ambiguous persistence result never selects a weaker state |
| D21 | **superseded in part** | the original D21 text (row 36 above) is kept; where it and migration.md rows 1 and 3 and rule R-ANN differ from R1-R4, R1-R4 apply (see migration.md §9 and phase-c-plan.md §4.2) |
| D35 | **OPEN, narrowed** | the `TLS_ANNOUNCED` deadline no longer exists (R2); D35 now covers only the end of v1 and the override expiry; it must never contain a time-based transition into `TLS_REQUIRED`. The original wording (row 60 above) is kept as history |
| OQ-R1, OQ-R2 | **RESOLVED** | by R1 and R2 |
| OQ-R3, OQ-R4, OQ-R5 | **OPEN** | restore of the declared support after restart; acknowledgement of the announcement; restoring an old store |
| OQ-R6, OQ-R7 | **OPEN** (OQ-R7 BLOCKING for C7) | acknowledgement of `ok` (wire change); first-TLS-attempt trigger and the undefined `V1_ONLY` + `tls.auth` success. Both are open questions, not decisions |
| D-C6 | **clarified** | in the second update above "never moves the ratchet" means: an announcement never leads to `TLS_REQUIRED` and never restricts anything; it may set the informational `TLS_ANNOUNCED` (R1). The earlier wording is kept as history |

### Update 2026-12-11 (platform floor)

| ID | Status | Change |
|---|---|---|
| D-P1 | **APPROVED** | the official release supports Android 12+ (API 31+) only; Android 8-11 are not supported; no fallback, compatibility mode or alternative transport. Concerns the official release, not historical experimental builds. Unchanged: macOS app target 13, macOS TLS transport 15+ (D-B1) |
| D-C1 | **superseded by D-P1** | variant A (app `minSdk` 26 with a runtime gate and a manifest override) is replaced by a common `minSdk` 31; the original row stays as history |
| OQ-C2 | **partly MOOT** | Android API 26-30 verification is no longer needed; macOS 13/14 verification remains UNVERIFIED |

### Update 2026-12-25 (documentation after the clean cut)

| ID | Status | Change |
|---|---|---|
| Clean cut | **DECIDED** (2026-12-13), **implemented** (TLS step 5, `feature/tls-clean`) | V1 is removed without migration: no application-layer record layer, no V1 handshake, no V1 listener or dial, no TLS switch |
| D21, D-C5, D-C6, D-C7 (announcement part), D23, D35, R1 to R4, OQ-R1 to OQ-R7 | **MOOT** | they concern the migration ratchet, the announcement in `features.update` and the end of V1; none of it exists |
| D22 | **DECIDED** | TLS on 42458, pairing on the same port by ALPN `telun-pair/1`; 42459 is not used |
| D20 | **OPEN, off for the first release** | video, KVM and screen streaming do not open a channel: their sockets were keyed by the V1 session key, which is gone. A key from the TLS exporter is a later step |
| V1 documentation | **done** (2026-12-25) | README, pairing.md §3.3, migration.md and phase-c-plan.md (banners), protocol.md (dedicated channels), QR_PAIRING_V1.md, SECURITY_STATUS.md |

