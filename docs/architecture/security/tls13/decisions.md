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
