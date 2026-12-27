# History of the TLS 1.3 / I-B design

Why this file exists: `tls.auth` is the core of Telun's device authentication. This is the record of **how the design
got here**, including what was tried, what turned out wrong and what was corrected, so a later reader (or a
reviewer) can follow the reasoning and not only read the result. It is a log, not a specification: the
specification is [wire.md](wire.md) and the design documents listed in [README.md](README.md). Dates are the
dates of the work. Evidence labels as in the README ([OBS] = observed in a spike, one run unless said).

## Timeline

| Date | Step | Result |
|---|---|---|
| 2026-12-03 | T0 discovery and first proposal (revision 1) of TLS 1.3 over TCP and Noise over BLE; decisions D01–D35. Owner: TCP uses native TLS 1.3, BLE uses Noise, `minSdk` 31, no bundled Conscrypt, no TOFU, pins (P-256) stay | `architecture.md`, `identity-model.md`, `pairing.md`, `migration.md`, `threat-model.md`, `decisions.md` |
| after 2026-12-03 | Independent security review R1–R6 of revision 1 | **R1 (high): the identity-issued per-launch certificate (I-C) is weaker than today's authentication**: an attacker with brief code execution can have the identity key sign a certificate for the attacker's own key (mint-and-leave), valid until `Vmax`. The claim "not weaker" was withdrawn |
| after the review | Revision 2: **I-B primary** (throw-away certificates + a per-session identity signature over a TLS exporter), I-C fallback with an accepted weakening, I-A (identity key as the TLS key) unavailable on macOS (no `SecKey` from the CryptoKit Secure Enclave blob) | `remediation.md` answers R1–R6 |
| 2026-12-08 | Integration of the QR pairing work (M2.x) with Durable Forget (revocation recorded first, no rollback, a pending revocation blocks any new pin); deployed to Samsung, Mac, Xiaomi; manual forget/pair test passed | `docs/qr-pairing-v2/DURABLE_FORGET_INTEGRATION.md`. The TLS documents predate it, which became audit finding A5 |
| before the spikes | Hardware key work: the Mac identity key is in the Secure Enclave (or `SoftwareIdentityKey` as fallback), the Android key in the TEE; key-use limitation design (12 h window from a real unlock, biometric on Android, 30 min grace for a call or transfer); lab experiments on Mac key authentication | `HW_IDENTITY_KEY_AUDIT.md`, `KEY_USE_LIMITATION_DESIGN.md`, `MAC_KEY_AUTH_LAB_PROTOCOL.md`. Owner froze the key policy until spike SP-03 |
| before the spikes | Competitor survey (KDE Connect, Syncthing, Apple Handoff, Quick Share, Phone Link, FIDO hybrid) and a security review of I-B versus classic TLS 1.3 + pinning | Verdict: classic mTLS + pinning cannot meet D04 (existing pins) and R3 without an identity signature; I-B approved **with conditions**; findings F1 (secondary connections), F2 (order of proof), F3 (retry after a signing failure) |
| 2026-12-09 | **S3**: exporter equality, mutual TLS 1.3, macOS ↔ Android ↔ OpenSSL | Equal in all runs; macOS needs **no context** (empty context returns nil) [OBS] |
| 2026-12-09 | **S4 / S4b**: the Mac identity held in memory (PKCS#12 import to memory), then a throw-away leaf generated at runtime on both platforms | Works; first Mac recipe used the private `SecIdentityCreate` SPI [OBS] |
| 2026-12-09 | **S-A (v1 order, dialer first)**: `tls.auth` with the real hardware keys, both directions, negative cases | All negatives rejected; showed the early disclosure behind F2 [OBS] |
| 2026-12-10 | **S4c / S4d**: public-API alternative for the Mac | The app builds its own PKCS#12; Apple requires a **MAC** and a **shrouded** (encrypted) key bag [OBS] |
| 2026-12-10 | **Data transfer on the authenticated connection** (F1 question) | 64 MiB each way, SHA-256 OK; heartbeat delayed up to ~3 s while the phone sends (bufferbloat, one stream) [OBS] |
| 2026-12-10 | Internal audit [AUDIT_2026-12-10.md](AUDIT_2026-12-10.md) (14 findings, none blocking) | A1/A2/A3 must go into the wire specification before the TLS channel |
| 2026-12-10 | Owner decisions: F2 acceptor proves first; `minSdk` 31 confirmed; PKCS#12 is the Mac path; video and KVM input are out of the TLS plan until long before release; F3 delegated to the technical lead; six rules for the acceptor | [wire.md](wire.md) draft 1 |
| 2026-12-10 | **S-A v2**: the `wire.md` handshake in both directions, silent close, signing budget, pending revocation, rogue acceptor | All cases behaved as specified [OBS]; see `experiments/tls-exporter-spike/RESULTS.md` |
| 2026-12-10 | **Shared test vectors** for the signed context: fixed test keys, exact context bytes, 2 positive and 16 negative cases | Python+OpenSSL (generator verifies), Swift 20/20, Android device 18/18; [vectors/](../../../../protocol/test-vectors/tls13/README.md) |
| 2026-12-10 | **Security-reviewer on `wire.md` draft 1** (explicit owner request): approve with conditions, F1–F10 | `wire.md` draft 2 (version inside the signed context, state machine, endpoint-block instead of permanent state, /64 budget key, TOCTOU re-checks, id rules); vectors v2 agreed by Python+OpenSSL, Swift 22/22, Android 20/20 |
| 2026-12-10 | Owner decisions on the review: pair-secret proof in `hello` **deferred as accepted risk** (new long-lived secret at pairing, conflicts with D04 for existing pairs, benefit limited to LAN availability); legacy path refused after `tls.auth` | `wire.md` §6, §14, §16; backlog TLS-13, TLS-14 |
| 2026-12-10 | **P9 round 1**: hardware signing 3–5 ms, listener flood, reserved slice, idle connections | Without a reserved slice two flooding sources blocked a real dial 4 of 4; with 2 of 6 reserved 0 of 4; no `hello` timeout held 300 idle connections at ≈ 68 KB each; [P9_MEASUREMENTS.md](P9_MEASUREMENTS.md) |
| 2026-12-10 | **P9 round 2**: IPv6 budget keying, CPU on both platforms | Keying by the /64 alone refused the real phone (0 of 4) because a home LAN is one /64; known-by-address + unknown-by-/64 worked (4 of 4); handshakes still cost the phone 10–18 % of a core under a defended flood; [P9_MEASUREMENTS.md](P9_MEASUREMENTS.md) §6–9 |
| 2026-12-10 | **P9 round 3**: admission before the TLS handshake; NAT burst attempted | Mac CPU ≈ 5 % → < 1 % of a core under flood with admission; handshakes reaching the phone ≈ 5× fewer; the phone CPU was **not** measured (weak Wi-Fi); the NAT burst, repeated with an unlocked phone, gave 5 of 8 dials at a per-source limit of 5 and 8 of 8 at 8 and 10, so known sources get 10 ([P9_MEASUREMENTS.md](P9_MEASUREMENTS.md) §10–11) |
| 2026-12-10 | P9 closed as a completed measurement with explicit limitations; follow-up scenarios moved to the backlog (TLS-23 to TLS-27); **production interface design** | [P9_MEASUREMENTS.md](P9_MEASUREMENTS.md) §12; [interfaces.md](interfaces.md): sans-I/O core, ports, machines, budget/admission, `SecureChannel`, adapters, test plan, phasing |
| 2026-12-10 | **`interfaces.md` draft 2** after the owner's architecture decisions | module boundary (Gradle module + SwiftPM target under `core/connection/tls-auth`), non-interactive signing with classified outcomes, no persistence of known sources, limiter redesigned as charge-on-signature / release-on-success so a NAT burst passes after a restart without any address privilege; facts, decisions and discrepancies separated (§11) |
| 2026-12-10 | **Phase A of the production core** (not committed): Swift target `TelunTlsAuth` and Gradle module `:core:tls-auth`, tests written first on both platforms | Swift 96 tests and Kotlin 94 tests, 0 failures; existing suites unchanged (macOS 1152, Android app 1087, 0 failures); the production connection is untouched; see `interfaces.md` §12 |
| 2026-12-10 | **Non-interactive signing** in `MacIdentity` / `TelunIdentityKey` (owner approval), planner key-block state, audit of charge-and-release | lab on the Mac: a Secure Enclave key that needs the user is refused with LocalAuthentication `-1004` at once; Swift 112 / Kotlin 110 core tests, macOS identity 11 (4 on the real Secure Enclave), Android identity 7; see `interfaces.md` §3.1, §13 and `hardware-tests/non-interactive-signing.md` |
| 2026-12-10 | **Phase B** (not committed): leaf identity factories and TLS adapter pieces, macOS target `TelunTlsTransport` and Android module `:core:tls-transport` | macOS 26 tests on real Security/Network.framework, Android 22 JVM tests; device tests later passed 8/8 on SM-S918B (see closure row); finding: `kSecImportToMemoryOnly` needs macOS 15 (no fallback); see `interfaces.md` §15 |
| 2026-12-10 | **Phase B closure**: macOS 15 required for the TLS transport (D-B1, app target stays macOS 13); Android hardware validation **PASSED 8/8** (SM-S918B, Android 17); static audit; Phase C proposal | `interfaces.md` §15.2-15.4 |
| 2026-12-11 | **Phase B committed** (`e1cf4fc`); **Phase C plan** written, then revised with the owner's second answer: port 42459 PROVISIONAL, TXT `tls=<port>`, new pairs `V1_ONLY`, `transports` announcement field (planned, in `protocol.md`), rotation 24 h, scheduler mapped; conflicts with migration.md rows 1 and 3 recorded as OPEN; D35 stays open | `phase-c-plan.md`, `decisions.md`, `migration.md` §8, `docs/protocol.md` |
| 2026-12-11 | **State machine corrected** (owner rules R1-R4): `TLS_ANNOUNCED` informational and non-restrictive, `TLS_REQUIRED` only after a successful `tls.auth`, no time-based transition, fail-closed; OQ-R1 and OQ-R2 resolved, OQ-R7 added; D35 narrowed to the end of v1 and the override expiry, still OPEN | `phase-c-plan.md` §4, `migration.md` §9, `decisions.md` |
| 2026-12-11 | **C1 availability gates** implemented (uncommitted when written): macOS `TlsTransportGate` (macOS 15+), Android `TlsTransportGate` (API 31+, app `minSdk` 26 kept, `tools:overrideLibrary`); device 9/9 on SM-S918B; audit: PASS WITH LIMITATIONS; API 26-30 and macOS 13/14 runtime NOT VERIFIED | `phase-c-plan.md` §15 |
| 2026-12-11 | **Platform floor Android 12+ (D-P1)**: `minSdk` 31 for the app and all shipped modules, `tools:overrideLibrary` and the Android gate removed, dead permissions and the legacy Android 8-9 file saving removed, API 26-30 branches removed from calls, notifications and phone apps; macOS unchanged (target 13, TLS 15+); CI and release workflow check `minSdkVersion:'31'`; device tests 8/8 on SM-S918B | `phase-c-plan.md` §16, `decisions.md` |
| 2026-12-11 | **C2.1 adapters and lifecycle hardening**: `TlsPinDirectory`, `TlsRevocationView`, `TlsIdentitySigner` (identity-consistent), `TlsConnectionRegistry` with attempt tokens, registration transaction, use gate and `abort`; one shared arbitration rule for V1 and TLS (`ConnectionArbitration`) | `phase-c-plan.md` section 17 |
| 2026-12-11 | **C2.2**: fixes of review findings M1-M4: required Android trust transaction, per-device trust generation (no ABA revival), replayed close in `SecureChannel`, ordered sink events and an atomic loser | `phase-c-plan.md` section 17.1 |
| 2026-12-11 | **C2.3**: the dispatch boundary (an operation is authorized when dispatched; guarded actions are one step with Forget), no side entrance into the registry (`completion(for:)`, test-only registration), fail-closed Android revocation ledger (sentinel and marker) | `phase-c-plan.md` section 17.2 |
| 2026-12-11 | **C2.4**: identity lifecycle (ACTIVE / ROTATING / RECOVERY_REQUIRED) under the trust transaction; signers bound to an epoch; Reset Identity goes through it | `phase-c-plan.md` section 17.3 |
| 2026-12-11 | **C2.6**: threads (mailbox, main-thread hop), identity read model and cache, mandatory lifecycle, failure classes for the existing planner, publish-after-verify, exception safety, effects outside the trust lock | `phase-c-plan.md` section 17.4 |
| 2026-12-11 | **C2.7**: K9 unknown-ledger recovery, K10 Keychain revocation marker, K11 delivery pump, K12 claim() boundary, K13 connection-id arbitration, K14 canonical ids, K15 rotation marker states + signing proof, K16 lock order, macOS bounded main-thread reads. Swift 1301 / Kotlin 1246 tests green; release mode and hardware not run. |
| 2026-12-11 | **C2.8**: F1 transient marker read = UNAVAILABLE, F6 signing proof repeated after a restart, F5 Kotlin pump closes on a throwing receiver, F4 canonical ids and the local-timing suspect rule removed (cannot converge), F3 recovery = Forget of every device on both platforms. F7 investigated, F2 deferred. |
| 2026-12-13 | Clean cut (V1 removed, no migration) and A′: **wire draft 3** adds a signed purpose byte to `ctx` (`01` = control, the only value of the first release); vectors v3 (22 cases) replace v2; server-side ALPN spike decides a shared port for pairing (`telun-pair/1`) with a mandatory ALPN check after the handshake | Owner decisions in plan notes ("Účel spojení", "Pairing port", "Pin lifecycle": no tentative pin). Vectors checked by `check.swift`, OpenSSL and both platforms' unit tests; the S23 spike app still runs v2 |

## Decisions and why

| Decision | Reason | Evidence |
|---|---|---|
| Throw-away TLS leaf + per-session identity signature (I-B) instead of an identity-issued certificate (I-C) | I-C lets a brief compromise mint a credential that works off-device; I-B keeps today's strength (a signature per session by a non-exportable key) | review R1, `identity-model.md` §3, S-A negative tests |
| Existing pins, no re-pairing | D04 approved by the owner | — |
| Mac leaf identity from a PKCS#12 built in memory | public API, no keychain entry; `SecIdentityCreate` is a private SPI | S4b, S4d |
| `minSdk` 31 | the TLS exporter API in the platform is API 31; no bundled Conscrypt; old devices are not a target | owner, 2026-12-03 and 2026-12-10 |
| Acceptor proves first (F2) | the dialer should not sign for an unauthenticated acceptor (SIGMA-I property) | S-A v1 disclosure |
| Acceptor-first only with conditions (pinned peer, own id, no pending revocation, signing budget, key usable, silent close, no public key on the wire) | otherwise the acceptor's hardware key is a signing oracle for any LAN host | audit A2, S-A v2 |
| Video/KVM out of the TLS plan for now | not shipping for a long time; files already use the control connection | owner, 2026-12-10 |

## Wrong turns and corrections

Kept on purpose; each of these cost time or would have misled.

- **"As strong as the v1 reconnect" for I-C** was wrong (review R1). It was withdrawn in `identity-model.md` and `pairing.md`.
- **A test that proved nothing.** A first PKCS#12 run printed success while the Swift compile had failed: the old binary ran, and it accepted any value of the `EPHEMERAL` variable. It was noticed because the output did not show the new code path. Rule since then: compile result is checked before a test counts, and the test prints which path it used.
- **Apple's PKCS#12 importer is stricter than its error codes say.** Without a MAC it fails (-26275 `errSecDecode`); with a plain (not shrouded) key bag it returns **success and a certificate but no identity**, also for a file made by OpenSSL. Found by comparing with OpenSSL output, not by reading documentation.
- **`SecIdentityCreate`** worked first and was nearly adopted; it is a private SPI and was demoted to an emergency path.
- **`sec_identity_create_with_certificates`** looked like a public replacement; its header shows it takes a `SecIdentityRef`, so it does not remove the need for one.
- **The spike exposed what the review predicted (F2)** and a cost the review had not mentioned: acceptor-first makes the acceptor's hardware key a signing oracle (audit A2).
- **Environment problems that looked like protocol failures:** the Mac's LAN address alternated between two values (hard-coded host gave "No route to host"); a locked or dozing phone does not accept inbound connections; wireless adb port changes after a reconnect; Android `Dozing` state made the Mac see an open port but no handshake. None was a protocol bug.
- **`logcat -c` must not be used** on the owner's phone while the owner's own capture runs; a command that did it was refused, and per-run log filtering by timestamp replaced it.
- **A wrong statement in earlier hardware notes** (apps with the same signing certificate can read each other's Keychain items) was corrected after a lab run: a different identifier is blocked.
- **The data-transfer throughput looked low.** The phone's Wi-Fi link was 78 Mbit/s at −72 dBm, so it is not evidence about TLS cost; no non-TLS baseline was taken.

- **Two of my own statements were wrong and the review caught them:** `wire.md` draft 1 claimed that silent closing hides which ids are paired (reply versus silence enumerates them), and the audit justified acceptor-first by protecting the initiator's identity although `dialerId` is sent in clear in `hello`. Both were corrected in draft 2 and the audit.

- **The reviewer's own recommendation needed correcting:** `/64` keying for the per-source budget (review F3) refused the real phone in the first IPv6 test; the corrected rule is in `wire.md` §7 (P9 round 2).

- **Round 3: one measurement did not work and is not claimed** (the phone CPU under a flood: the Wi-Fi link throttled the flood and the sampling missed it). The NAT burst first failed because a locked screen cut the app's network after 3–4 dials and was repeated successfully with an unlocked phone.

- **A claim about Kotlin in the first draft of `interfaces.md` was wrong** (that a `sealed interface` implemented in one file cannot be implemented elsewhere); sealed only requires the same package and module. Found while re-reading the text against the repository's module layout, corrected: the compile-time boundary needs a separate module, otherwise a scan test and review.

- **A test helper hid real behaviour in Phase A:** a Swift helper returned a copy of a state machine *before* the call that advanced it (`return (m, m.handle(...))`), so many tests exercised the wrong state and passed because a protocol violation is also a silent close. A test for "every success releases its charge" exposed it. Fixed by evaluating the call first, and all tests were rerun.
- **A boundary test could have passed for the wrong reason:** the first failing-compile check used `nil` arguments, which fail for type reasons whatever the access level; it now refers to the initializer without arguments and checks the compiler message.
- **The new Gradle module's `build/` directory was not ignored** and would have been committed by a blanket `git add`; `core/**/build/` was added to `.gitignore`.

- **A wrong mapping in my own design was caught by an earlier lab observation:** `interfaces.md` §3.1 proposed that `errSecInteractionNotAllowed` (-25308) means "user interaction required". The lab run M8 had already shown -25308 for a *locked* key store, which clears by itself, so it is `temporarilyUnavailable`. The user-interaction error is LocalAuthentication -1004 (observed in this task).
- **Two planner defects were exposed by tests written first:** the planner did not remember that the key was blocked, so late results of attempts already in flight would have resumed retries after `userInteractionRequired` or a permanent key failure. Fixed on both platforms (`keyBlock` state), duplicate key-state notifications re-arm exactly once.
- **Two statements in my earlier chat reports were wrong or unclear:** (1) "build without warnings" came from an incremental build of 0.35 s over already compiled code; a clean compile of the app target prints many pre-existing warnings in `Pairing.swift` and `features/media`, none from this work (not re-checked at HEAD without these changes). (2) "616 unresolved references" was the number of lines starting with `e: ` in the Gradle output of the failing compile in the red phase, i.e. compiler error lines, many of them repeated or consequential ("Cannot infer type"); it is not a count of distinct references, not a count of tests and not related to the 94 (later 110) tests that ran after the implementation.
- **A discrepancy was found before any code was written (Phase B):** the design put the macOS adapters in `platform/macos/transport`, which is compiled into the app; and the design assumed `kSecImportToMemoryOnly`, which exists only from macOS 15 while the package targets macOS 13.

## Open at this point (2026-12-10)

Human cryptographic review; real limits (P9) for the signing budget and the connection cap; Android API 31/32 and a
second vendor; the second Mac (Secure Enclave versus software key); battery and traffic comparison against the
baseline (`~/projekty/telun/debug/cases/2026-12-tls-baseline`, outside the repository); the QR-over-TLS bootstrap spike;
BLE Noise spike S6; shared test vectors for the Kotlin and Swift implementations.

## How to keep this file useful

Append a row to the timeline for every spike, decision or review; move a mistake into "Wrong turns" when it is found,
and state what exposed it. Do not rewrite earlier rows; add a correction row instead.
