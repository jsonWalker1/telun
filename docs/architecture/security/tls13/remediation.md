# Remediation of the independent security review (R1–R6)

Status: PROPOSAL. Written 2026-12-03 in answer to the independent review of revision 1. Documentation only: no
application source or test was changed. Review findings R7–R16 are **not** addressed here, except where a one-line
correction was needed so that the revised text does not contradict itself (R8: "a pin never changes over the
network"; R9: UUID-value lookups); the rest remain open for the next revision.

Evidence tags: **[V]** verified in repository, SDK or specification text · **[P]** proposed · **[U]** unknown ·
**[S#]** requires spike or hardware test ([migration.md](migration.md) §7). Nothing tagged [P], [U] or [S#] is decided.

## 1. Remediation matrix

| Finding | What the review found | Result | Where | Evidence | Status after this revision |
|---|---|---|---|---|---|
| R1 High | I-C weakens the credential; the document claimed equal strength | The claim is withdrawn. The review's key-extraction concern is real and a deeper one was found: with I-C an attacker with brief code execution can have the identity key sign a certificate for **their own** key (mint-and-leave), so the leaf's storage is irrelevant and the credential lives until `Vmax`. I-B (per-session exporter-bound identity signature) keeps today's strength. I-A (the identity key itself as TLS key) is not available on macOS and is not uniform. I-B is the primary candidate, I-C the fallback with an explicit bounded weakening the owner must accept. Generation counters are removed. | identity-model.md §3–§7 | [V] `authTranscript`/`confirm`; [V] `MacIdentity.sign` and `AndroidKeystoreIdentityKey.sign` sign whatever they are given; [V] no `SecKey` in the repository; [P] the strength analysis; [S1,S2,S3] platform behaviour | **Open; blocks M1** until D17 and D19 are decided (the owner must resolve "no weakening" versus "exporter not required") and S3 passes |
| R2 Medium | XX removes the cheap phone-side gate and lets any radio peer force Keystore signing | `Noise_XXpsk0` with a per-pair admission key checked by HKDF only before any DH or signature; initiator identity verified before the responder reveals identity or signs; responder signs the final handshake hash; admission cannot be spoofed without the key | architecture.md §7 | [V] `BleTransport.kt` `respond` throws `not_trusted` before key work; [V] Noise §9.2–9.4 define `psk` and `psk0`; [D] empty-payload AEAD tag; [S6] interop and cipher | **Open; blocks D12 acceptance and M10** until S6 and review. Slot exhaustion (SV2-F8) still needs the p3 two-tier admission |
| R3 Medium | First trust cannot be built on I-C or on `SecureChannel` | An explicit bootstrap state: a pairing listener that exists only during an active QR offer, a separate `PairingChannel` type with no identity, a concrete message flow in which `mfp` authenticates the Mac and `ps` plus a signature plus a human Accept authenticate the phone; Mac↔Mac as a role, not a platform | pairing.md §3–§4 | [V] QR payload and QR §6.1/§7.3 limits; [V] QR v1 forbids Mac↔Mac (§8.2 items 3, 5); [P] flow; [S3] check code and binder use the exporter; [U] no QR scanner on macOS found | **Open; blocks M8/M9** until security-reviewer. Mac↔Mac option choice is OPEN (D25) |
| R4 Medium | Ratchet inconsistent: no protection in the capable state, repair deadlock, state-loss contradiction | Explicit model: `V1_ONLY`, `TLS_ANNOUNCED` (migration in progress, deadline), `TLS_REQUIRED`, derived `RECOVERY`, `NONE`, override; 17-row transition table; failure scenarios; the pairing listener is exempt so repair and Reset identity never deadlock; new capable pairs are born `TLS_REQUIRED`; v1 claims of a ratcheted deviceId are closed before key work | migration.md §2–§4 | [V] v1 identifies by an unauthenticated deviceId (SV2-F9); [V] QR repair runs through `replacePin` `.replaced`; [P] table | **Open; blocks M5**; the deadline (D35) is an owner value |
| R5 Medium | 0-RTT ban enforced only by an unverified proposal | Requirements E1–E7 with tools (OpenSSL `s_client`, packet capture, negative tests); two independent mechanisms (platform settings, and the per-session signature plus no-bytes-before-authentication rule); server never speaks first | architecture.md §4.1a | [V] no public early-data option in the macOS SDK headers; [V] ticket declarations and wording; [V] `SSLSockets.setUseSessionTickets` API 29; [U] server-side issuance behaviour on both platforms | **Open; blocks M4 acceptance** until S9 |
| R6 Medium | Counter lock-out; Android stale metadata; `.apply()` crash window | Counter removed; separate transport-state store keyed by `(UUID value, SHA-256(identity key))`; forget by prefix; synchronous writes; fail closed on write failure; explicit row for QR repair `.replaced`; stale marker is fail-closed | migration.md §5–§6 | [V] `AndroidTrustRegistry.remove` deletes only `METADATA_SUFFIXES`; [V] `save/updateMetadata/remove` use `.apply()`, `replacePin` uses `.commit()`; [V] `MacTrustedDevice` is one Codable blob rebuilt by `replacePin`; [U] Android "Clear data" versus the Keystore key | **Closed at specification level**, with implementation tests T9–T12 to write; code-reviewer on the Android registry is recommended before M4 |

## 2. Revised identity model

[identity-model.md](identity-model.md) (revision 2). Key points: §3 defines authentication strength S-A and
shows I-C is S-A bounded by `Vmax`; §5 I-B; §6 I-C; §7 comparison; §9 lifecycle. The change of recommendation from
revision 1 (I-C preferred, because the exporter was optional) to revision 2 (I-B preferred, because project
constraint R4 forbids weakening) is deliberate and flagged for the owner as D19.

## 3. BLE admission proposal

[architecture.md](architecture.md) §7.1–§7.3: `Noise_XXpsk0`, six-step message order, why admission cannot be
spoofed, how the cheap early rejection is preserved (now keyed by a secret, not by a spoofable deviceId), what it
does not solve (SV2-F8).

## 4. Bootstrap pairing flow

[pairing.md](pairing.md) §3 (state definition, flow, why it is not an unauthenticated trust grant, born-TLS), §4
(Mac↔Mac).

## 5. Migration state machine

[migration.md](migration.md) §3 (states, transition table, failure scenarios), §4 (BLE).

## 6. Forget and recovery state model

[migration.md](migration.md) §5–§6.

## 7. Updated decisions

[decisions.md](decisions.md): changed D12, D17, D19, D21, D26, D33, D35; new D24a, D38, D39, D40; D17 and D19 need
the owner together.

## 8. Remaining blockers for platform spikes

| Spike | What it must answer | Blocks |
|---|---|---|
| S1 | Can a Secure Enclave `SecKey` complete mutual TLS 1.3 under the current signing; does the existing key have any `SecKey` form | D16, D34 (not on the I-B path) |
| S2 | Does platform Conscrypt do TLS 1.3 client authentication on API 31/32/newest, Samsung and another vendor | D17 (I-C) and the TLS client role |
| S3 | Do both platforms and OpenSSL give identical exporter bytes for one label and context | **D17 primary path (I-B), pairing bootstrap, D19** |
| S4 | Mac TLS server/client with an in-memory identity and a verify block; tickets off | M4 |
| S5 | (I-C only) strict-DER TBS extraction and certificate creation | I-C |
| S6 | Noise interop Swift ↔ Kotlin including `psk` modifiers, cipher on API 31/32, GATT fragmentation | D12, D13, M10 |
| S9 | E1–E7 tickets/resumption/early data on both servers and clients | D06 enforcement, M4 |
| S7, S8 | performance baselines; port versus ALPN | D28, D22 |

## 9. Which findings remain blockers

None is fully closed except R6 at specification level. R1 and R5 block the transport specification and acceptance
of M4 until the owner decides D17/D19 and S3/S9 deliver evidence. R2 blocks Noise acceptance. R3 and R4 block
the pairing and ratchet milestones until the security-reviewer re-examines this revision. **This revision has not
been re-reviewed by the security-reviewer**; the new constructions (the `XXpsk0` admission, the bootstrap flow, the
state machine, the I-B signature context) are exactly the parts a re-review and later human cryptographic review
must examine.

> **Note 2026-12-11.** The state model described in the R4 row (`TLS_ANNOUNCED` as "migration in progress, deadline") is superseded for Phase C by owner rules R1-R4: `TLS_ANNOUNCED` is informational and non-restrictive, there is no deadline, and `TLS_REQUIRED` follows only a successful `tls.auth` ([migration.md](migration.md) §9). This file stays as the record of the review response.
