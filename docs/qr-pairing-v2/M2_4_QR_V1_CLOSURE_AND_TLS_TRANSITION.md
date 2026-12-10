# M2.4 — QR V1 closure and TLS 1.3 transition preparation

Date: 2026-12-06. Read-only. HEAD `74550de`, branch `feature/multi-mac-attention`, 51 uncommitted status entries
(all earlier work preserved). Nothing was built, run, committed or changed except this file.
Labels: **VERIFIED** (read in the repo this session or in an earlier report), **INFERRED**, **HYPOTHESIS**,
**UNKNOWN**, **SOURCE** (vendor documentation found by search, search summaries only, not read line by line).
This document consolidates; it does not repeat `ARCHITECTURE.md`, `SPIKE_PLAN.md` and `THREAT_MODEL.md`, it decides
what to do next from them.

## 0. Summary for the owner

**Done.** QR V1 is implemented, covered and reviewed to the level the project set for itself: pairing flow and
state machines (both platforms, positive and negative tests), Trust Registry with compare-and-set, Forget with
checked persistence on both platforms (B-01, B-02), Android `replacePin` rollback (O-1), extracted and tested trust
transactions on both platforms, two security reviews (M2.3d, M2.3g). Focused test counts at the last runs:
Android 98, macOS 121, 0 failures (full suites not run).

**Open.** Nothing found blocks a TLS spike. Open items are Low or Informational, plus four things worth doing
before a beta (section 1.2): the R-1/F-1 direct-call grant window, the A-1 `apply()` writes, reading the Android
gate for non-QR messages after Forget, and a hardware run of QR V1 + Forget. The independent cryptographic review
is outstanding; per the project rule it is recorded, not a blocker.

**Can we continue to the TLS spike? Yes.** The spike uses separate keys and touches no production code or pins
(`SPIKE_PLAN.md` rules). Recommended first experiment: section 5 (SP-02 on the Mac: a Secure Enclave `SecKey`, a
self-signed certificate, a `SecIdentity`, a TLS 1.3 loopback). It is the one result that can overturn Variant A.

## 1. Phase 1 — closure audit

### 1.1 What is done

| Area | State | Evidence |
|---|---|---|
| Pairing flow | QR v1: PSK-keyed SIGMA-I style handshake M1–M6 over plain TCP/NDJSON (port 42458), single-use offer, 120 s, five bad binders end it, hand-over to the v1 session. Both platforms implemented and spec-vector tested | `CURRENT_STATE_V1.md`, `V1_BASELINE_ANALYSIS.md`; `QrPairingV1*` tests; VERIFIED |
| Identity | Android Keystore P-256 `bridgey.identity.p256.v1`; Mac Secure Enclave key (CryptoKit blob) or software key (legacy and Macs without SE). `mfp` = SHA-256 of the 65-byte key | `IdentityKey.swift`; VERIFIED. Which Mac uses a software key: UNKNOWN (B-05) |
| Trust Registry | Mac: Keychain, compare-and-set, rollback on a failed save (all four mutators). Android: SharedPreferences, `replacePin` now rolls back (O-1), `remove` rolls back (B-01) | `MacTrustRegistry.swift`, `DeviceCore.kt`; M2.3e/M2.3f/M2.3g; VERIFIED by reading, tests on a modelled platform |
| Forget / revocation | Forget removes the pin under the trust lock (Android) / on `.main` (Mac), reports failure, ends the live session, resets per-device state, repeatable; the completion guard re-checks the pin before a session becomes connected | B-01/B-02 fixes; `TrustTransactions`; VERIFIED |
| Test coverage | QR crypto vectors, responder/initiator negatives, trust transactions, Forget reliability, replacePin rollback, coordinator seams | Android 98, macOS 121 (focused sets); VERIFIED for those sets only |
| Persistence | Android pins in unencrypted app-private prefs, `allowBackup=false` (B-09); Mac pins in Keychain `AfterFirstUnlockThisDeviceOnly` | VERIFIED |
| Transport security | **There is no TLS.** Plain TCP; confidentiality and authentication are application-layer (per-session AEAD keys from the handshake, replay caches, per-channel keys for video/input derived from the pairing key and bound to a purpose string). A `rg` for `NWProtocolTLS`, `sec_protocol`, `SSLContext`, `SSLSocket`, `Conscrypt` in both source trees found nothing | VERIFIED |

### 1.2 Open items (decision table)

"Blocks TLS" = would have to be solved first or changes the migration. "Before beta" = must be decided/fixed before
external users. Severity as in the source reports.

| Item | Sev. | Fact / hypothesis | Blocks TLS spike or migration? | Before beta? |
|---|---|---|---|---|
| **R-1 / F-1** direct-call grant can be restored after a Forget in the window after the guard (`setDirectCallDevice` after `removeDevice`) | Low | code order VERIFIED; interleaving HYPOTHESIS | No | **Yes, small fix** (re-check the session before `setDirectCallDevice`, or decide on `markConnected`'s result). It is an authorization-after-revocation issue, the class the TLS work must not worsen |
| R-2 `markConnected` result ignored; later steps run for a removed session | Info | VERIFIED; effect cosmetic (lifecycle event is gated by `isCurrent`) | No | Fixed together with R-1 if R-1 is done; else defer |
| **A-1** `save`/`updateMetadata` use `apply()` without a result (silent loss of a refresh or a legacy pin) | Low | VERIFIED code; frequency UNKNOWN; fail-safe direction for a new pin | No (TLS replaces legacy pairing; `remember` paths become rare) | Decide: probably make `save` checked, small |
| G-1 unsynchronised readers see the unconfirmed pin during a failed write | Low | VERIFIED; guard path protected | No | Defer (accepted in M2.3g) |
| G-2 restore `when` without `else` | Low, latent | VERIFIED | No | Defer; fix when `METADATA_SUFFIXES` changes |
| G-3 comment/double say "removals before puts" | Info | SOURCE/INFERRED | No | Defer; correct the comment when touched |
| G-4 test double encodes the platform assumption | Info | VERIFIED | No | Defer; covered by the hardware check below |
| G-5 two non-discriminating tests | Info | VERIFIED | No | Ignore |
| G-6 double I/O fault splits memory and disk | Info | INFERRED | No | Ignore |
| Android gate for non-QR messages after Forget not read | unrated | UNKNOWN (code comment at `DeviceCore.kt:626` suggests they are dropped: INFERRED) | **Relevant**: TLS invariant 4 depends on "after Forget nothing is accepted" | **Yes, a read-only check** (one short reading task) |
| B-03 phone keeps a pin if the Mac never confirms | Low | VERIFIED, documented as accepted | No (stays in R1) | Defer |
| B-05 Mac may run on a software identity key | Low | VERIFIED; which Mac UNKNOWN | **Yes, for migration planning**: affects whether a Mac needs re-pairing (section 3, Q10) | Check which key the owner's Mac uses (one local read of the identity protection flag) |
| B-09 Android pins unencrypted | Info | VERIFIED | No | Defer |
| Hardware behaviour of QR V1, Forget, rollback on S23 + M4 | — | UNKNOWN; no hardware record found in this session | Not for the spike | **Yes**: one hardware pass of pair, forget, re-pair, reconnect; also gives a baseline for the TLS cutover |
| Independent cryptographic review | — | outstanding (B-10: spec, reference and code share an author) | No; recorded, per the project rule not a blocker | Strongly advised before wide release, ideally of the TLS design too |
| Full test suites (Android, macOS) not run since the changes | — | UNKNOWN | No | Run once before any commit |

Not reopened: no new sub-analyses, no fixes for Low/Informational items.

## 2. Phase 2 — security invariants for the migration

Principle: TLS gives a confidential, integrity-protected, authenticated channel to a **key**. It does not know the
Trust Registry, features, grants or Forget. Everything that maps a key to a *device and a permission* stays in
the application. Columns: **TLS** = TLS can provide it; **App** = must stay in the application layer; **Not
guaranteed today** = the present system does not offer it either.

| # | Invariant | Today (VERIFIED unless noted) | After TLS (Variant A) | Owner of the property |
|---|---|---|---|---|
| I1 | Device identity is proven by possession of the identity key | App-layer handshake: signature over a transcript with the pinned key | mTLS CertificateVerify with the same P-256 key (needs the spike to confirm both platforms can sign in TLS with it) | TLS proves possession; **App** must map the peer certificate's SPKI to a registry record and bind it to the `deviceId` the peer claims; a claim for another id is refused |
| I2 | Pinning against the Trust Registry, no CA trust | pin = identity key per deviceId; mismatch is blocked, never replaced over the network | self-signed certificates; the verify callback compares SHA-256(SPKI) with the registry (live read, no cache) | **App** (verify callback). No system trust store, no hostname checks |
| I3 | Authorization is independent of authentication | per-device feature grants, `directCallDeviceId`, `phoneAppsMacs`, `ConfirmGate`, `features.update` | unchanged | **App only**. A valid TLS peer is not authorised for anything by TLS |
| I4 | Forget revokes at once | pin removed under a lock, live session ended, guard re-checks the pin before CONNECTED; the other device learns only by trying (cards "forgotten there") | a TLS connection stays open after the registry changes: nothing in TLS re-checks. New: Forget must **close** every TLS connection of that device (connected and not yet identified), and the verify callback must read the live registry so a new handshake fails | **App**. TLS cannot do it. Not guaranteed today for peers that are offline |
| I5 | Replay protection | QR: single-use offer, binder, fresh nonces, in-memory; v1 session: AEAD with nonces, replay cache per `messageId`; BLE has its own | TLS 1.3 protects records within a connection and uses fresh randoms per handshake; resumption tickets and 0-RTT (replayable) must be off | TLS for the transport; **App** keeps its replay caches (they also cover BLE) |
| I6 | The connection is bound to the right identity and purpose | session key and `session_id` come out of the authenticated handshake; video/input channels use keys derived from the pairing key with a purpose string and an open token | In Variant A the identity is authenticated in the same TLS connection. Purpose separation is not given by TLS | **App**: keep the purpose tokens and keys until a deliberate decision to drop them; the first migration step keeps the app-layer session handshake under TLS (least change, defence in depth) |
| I7 | No downgrade | no negotiation exists; the peer speaks the one protocol | TLS: min = max = 1.3 on both sides, a fixed ALPN, a certificate with an ECDSA P-256 key only. App: no plaintext listener after the cutover, and during a dual-stack period a device that has once connected over TLS refuses plain connections from that peer (a stored flag) | TLS (version/cipher) + **App** (no fallback path, per-peer "TLS seen" flag). A dual-stack period is a downgrade risk by itself |
| I8 | Channels stay separated | pairing offer is a mode of the one listener, locked to one session; BLE is a separate transport with its own admission; video/input are separate channels with purpose keys | a pairing-only listener with its own ALPN (`telun-pair/1`) that accepts unknown certificates, and a main listener that accepts only registry pins; BLE unchanged (not TLS) | **App** designs the listeners; TLS only carries ALPN |
| I9 | Errors and interruptions are handled safely | timers (15/120/130 s), five bad binders, one locked session, close without information beyond a reject reason, fail-closed on save errors | add: a failed TLS handshake or verify closes without any application byte; no retry storm; no distinguishing error text (B-06 remains); handshake timeout | **App** + TLS alerts |
| I10 | Identity key protection | Android Keystore (TEE/StrongBox: level reported at load); Mac SE or software | Android key usable in TLS only if the Keystore signs inside the handshake (spike); Mac needs a `SecKey`-based key (CryptoKit blob not usable by Network.framework: INFERRED) | Platform |

**Not guaranteed by the present system, and not delivered by TLS either:** key rotation (only Forget + re-pair);
attestation of the key's hardware origin; revocation of a peer that is offline; any hiding of the fact that the app
speaks QR pairing on a port (B-06); protection of the Android pin file at rest (B-09); identity binding of BLE
(separate design). These should be listed as non-goals so TLS is not credited with them.

## 3. Phase 3 — Variant A spike plan

Variant A = mTLS 1.3, the existing P-256 device identity key is the TLS identity (self-signed X.509 around it).
Reuse the experiment ids of `SPIKE_PLAN.md` (SP-xx) rather than a second list; the table adds what that plan does
not yet say. Common rules: separate code and keys, no Trust Registry access, own devices, nothing in `./build.sh`.

Platform API facts used below (SOURCE = found by search in vendor documentation or threads, summaries only):
- Apple: `sec_protocol_options_set_min_tls_protocol_version` / max, `sec_protocol_options_set_verify_block` (server
  trust override with a `SecTrust` for inspection), `sec_protocol_options_set_tls_tickets_enabled`,
  `sec_protocol_options_set_tls_resumption_enabled` exist (SOURCE: Apple developer forums). Their exact behaviour in
  **TLS 1.3** (whether disabling tickets stops a `NewSessionTicket`) was not found: UNKNOWN, tested by SP-09.
  `SecIdentity` creation from a Secure Enclave key and a self-made certificate: **not verified in this task**
  (SP-02). I do not assert that any API exists for it.
- Android: TLS 1.3 is on by default from Android 10 / API 29 for the platform `SSLContext` (SOURCE: Android
  behaviour-change page and the `SSLContext` reference). minSdk is 26 (VERIFIED, `build.gradle`): Android 8–9 have
  **no** platform TLS 1.3 (INFERRED from the above). Client certificate with an AndroidKeyStore key through an
  `X509ExtendedKeyManager` in TLS 1.3: **not verified** (the search gave nothing); SP-03.

| Q | What we know | What to verify | Experiment | PASS / FAIL | Platform limit / note |
|---|---|---|---|---|---|
| 1 Mac: existing P-256 identity as TLS identity | The identity is a CryptoKit `SecureEnclave.P256` blob or a `P256` software key (`IdentityKey.swift`). Network.framework needs a `SecIdentity` (SecKey + certificate in the Keychain) — INFERRED; the CryptoKit blob cannot be handed to it (INFERRED) | whether the **blob** can be exposed as a `SecKey` (SP-02b); for a **software** key whether the raw key can be imported as a `SecKey` and used | SP-02 (a) new SE `SecKey`; (b) the blob; (c) import a software key | PASS: a key the TLS stack signs with, equal to the app identity key. FAIL for (b) expected; (c) decides whether a software-key Mac keeps its `mfp` | If (b) fails the Mac gets a new key = new `mfp` (re-pair). Decision input for Variant A vs B |
| 2 Certificate and `SecIdentity` without exporting the private key | `SecKeyCreateRandomKey` with the Secure Enclave token is documented (SPIKE_PLAN APIs); building an X.509 certificate has no public Apple builder: UNKNOWN how best (hand-written DER, or a library read before it is built) | whether a self-signed cert signed **by the SE key** (`SecKeyCreateSignature`) can be built, imported with its key into a keychain, and returned as a `SecIdentity` | SP-02 (a) + a Swift TLS server on loopback using it | PASS: loopback TLS 1.3 server presents it and a client completes; private key never exported (SE) | Data-protection keychain / entitlement requirements for SE keys: UNKNOWN |
| 3 Android Keystore key for mTLS | The identity key is an EC P-256 `AndroidKeyStore` key with SIGN purpose, no user-auth flag (VERIFIED) | that the JSSE stack signs CertificateVerify with it through a custom `X509ExtendedKeyManager`, server and client roles | SP-03 on the S23 (Android 16) | PASS: mutual handshake, negotiated `TLSv1.3`, signature `ecdsa_secp256r1_sha256`. FAIL: handshake error or provider cannot use the key | The certificate must be self-signed by that key (needs a signing step through the Keystore: how to build it is UNKNOWN) |
| 4 minSdk 26 vs the device | minSdk 26; the S23 runs Android 16 (VERIFIED) | on 26–28 only if we keep minSdk: platform has no TLS 1.3 (INFERRED); a bundled Conscrypt may give TLS 1.3 but whether it can use AndroidKeyStore keys is UNKNOWN | SP-03 on the S23 only; for 26–28 either raise minSdk to 29 (owner decision) or a separate Conscrypt experiment SP-03b (later, only if the owner wants API 26–28) | PASS for the S23. For 26–28: PASS only if the bundled provider signs with a Keystore key | There is no 26–28 device to test; recommended decision: minSdk 29 for the TLS build (HYPOTHESIS, owner's call) |
| 5 Peer pin validated against the Trust Registry | Registry holds the 65-byte key; SPKI DER for P-256 is a fixed 26-byte prefix + the point, so SHA-256(SPKI) is computable from the stored key without a new field (INFERRED, check by SP-04) | the verify hooks give the **peer SPKI** before any application byte, on both client and server sides | SP-04, SP-05, SP-06 (Apple `verify_block`; Android `X509ExtendedTrustManager`) | PASS: wrong SPKI refused with no application byte on the wire; the same hash on both platforms for 20 keys | Hook semantics for an **unknown client certificate** on a Network.framework listener: UNKNOWN (SP-05) |
| 6 TLS 1.3 without fallback | Apple: min/max version options exist (SOURCE). Android: `SSLContext "TLSv1.3"` and `SSLParameters.setProtocols(["TLSv1.3"])` (to be tested; API 29+) | that a 1.2-only peer fails, on both sides and in both roles | a TLS 1.2 client against each listener, and a 1.2 server against each client | PASS: handshake fails, nothing sent. FAIL: any 1.2 handshake succeeds | Do both in the spike, with captures |
| 7 No resumption, tickets or 0-RTT | Apple tickets/resumption setters exist (SOURCE) but their effect in 1.3 is UNKNOWN; Android: UNKNOWN (session cache size/timeout settings, early data off by default is not verified) | what Wireshark shows: no `NewSessionTicket`, no PSK extension in the 2nd ClientHello, early data refused | SP-09 | PASS: all three absent on both platforms | If tickets cannot be turned off, mitigate in the app (the app layer already refuses replays) and record |
| 8 Each TCP connection authenticates itself | Today each connection runs its own handshake or channel-open token | that the verify callback runs for **every** connection and that a second connection does not inherit trust from the first (no session reuse) | two connections from the same client key then one from another key against the main listener | PASS: each handshake calls the verify callback once and the unknown key is refused on the 2nd | Depends on Q7 |
| 9 Forget with an existing connection | Today Forget ends the session and blocks completion (VERIFIED) | after Forget: the live TLS connection is closed by the app; a new handshake with the same key fails because the callback reads the live registry; a connection that is mid-handshake when Forget runs | new spike test (not in SPIKE_PLAN, add as SP-15) with a spike-only registry stub | PASS: closed within one callback turn; new handshake refused; no byte after close. FAIL: any message processed after Forget | This is the app-layer rule I4; TLS contributes nothing |
| 10 Effect on pairing and re-pairing | Android identity key is already the TLS key (no change on the phone side). A Mac on the **SE blob** needs a new `SecKey`, so a new key and a new `mfp`: every phone's pin of that Mac becomes invalid (INFERRED; `ARCHITECTURE.md` 4.2, 7). A Mac on a **software** key might keep its key if import works (HYPOTHESIS) | Q1 result; the QR v1 `repair` mode would treat it as a replacement and reset per-device state (D6) | decided after Q1 | Output: a list of which of the owner's devices need re-pairing | No external users before the beta, so a clean re-pair is acceptable now (project notes: beta ahead); a rotation protocol would be needed afterwards |

Not in scope: Variant B, a TLS transport, production code, a migration of the registry format.

## 4. Phase 4 — recommended steps (nothing started)

| Step | Content | Experiments | Depends on | Stop rule |
|---|---|---|---|---|
| S1 macOS identity/TLS feasibility | SE `SecKey`, certificate, `SecIdentity`, loopback TLS 1.3; blob and software-key import | SP-01 (Mac part), SP-02, SP-04 (Mac part) | none | If SP-02(a) fails: stop, report to the owner (Variant A needs rethinking) |
| S2 Android identity/TLS feasibility | Keystore key signing a TLS 1.3 handshake through a custom key manager, self-signed certificate; minSdk question | SP-01 (Android part), SP-03, SP-04 (Android part) | none (parallel to S1) | If SP-03 fails: report; consider a bundled provider only on the owner's decision |
| S3 mTLS interoperability | Mac server ↔ S23 client and back, TLS 1.3 only, ALPN visible | SP-03/05/07 cross-platform | S1 and S2 | Both directions complete with `TLSv1.3` |
| S4 Trust Registry pin validation | verify hooks with SPKI hash vs a stub registry; unknown vs known vs wrong key; the same hash on both platforms; SPKI strictness | SP-05, SP-06, SP-13, Q5, Q8 | S3 | A wrong key never delivers an application byte |
| S5 Revocation / Forget | close on Forget, live registry in the callback, mid-handshake Forget | SP-15 (new), Q9 | S4 | No message processed after Forget |
| S6 Resumption / 0-RTT | captures | SP-09, Q7 | S3 (can run earlier) | No ticket, no PSK, no early data |
| S7 Performance and stability | handshake time, reconnect, screen-off/background Keystore signing, interruptions, battery | SP-11, SP-12, a reconnect-loop measurement | S3, S6 | Works with the screen off; reconnect time and CPU recorded |

After the spike: a decision document (A vs B, ALPN/listener layout, minSdk, migration), then a normal
implementation plan. Only then is the pairing handshake moved inside TLS (SP-08 and R1 of `ARCHITECTURE.md`).

## 5. Recommended first experiment

**SP-02 on the Mac (step S1), question Q1/Q2.** A throw-away Swift command-line target, a spike-only Keychain
service and key tag, no production identity touched.

1. Create a permanent P-256 key in the Secure Enclave as a `SecKey`; build a self-signed X.509 certificate whose
   signature is produced by that key; import the certificate and obtain a `SecIdentity` for it.
2. Start an `NWListener` with TLS 1.3 min/max using that identity, and an `NWConnection` client on loopback that
   accepts it through a verify block comparing SHA-256(SPKI) with a constant.
3. Separately try (b): expose the existing CryptoKit blob format as a `SecKey` (expected to fail), and (c) import a
   software P-256 key as a `SecKey` and repeat 1–2.

**PASS:** a TLS 1.3 handshake completes with the key in the Secure Enclave, the negotiated version is 1.3 (read from
the metadata), the peer SPKI hash in the verify block equals the one computed from the public key, and the private
key was never exported. **FAIL:** no `SecIdentity` can be produced from an SE key, or the stack refuses it.
**Why first:** it is the only experiment whose failure would remove Variant A (the Mac's key), it needs no second
device, and it also answers whether the owner's Mac keeps its `mfp` (Q1c, Q10).

Decisions needed from the owner before S1: confirm the spike rules (separate keys, own devices); the minSdk
question (29 for the TLS build?) can wait for S2. Before beta, independent of the spike: the four items marked
"Yes" in section 1.2.

## 6. Sources

[Android 10 behaviour changes (TLS 1.3 on by default)](https://developer.android.com/about/versions/10/behavior-changes-all),
[SSLContext reference](https://developer.android.google.cn/reference/javax/net/ssl/SSLContext.html),
[Conscrypt capabilities](https://android.googlesource.com/platform/external/conscrypt/+/HEAD/CAPABILITIES.md),
[Apple `sec_protocol_options_t`](https://developer.apple.com/documentation/security/sec_protocol_options_t),
[Apple forums: verify block](https://developer.apple.com/forums/thread/104018),
[Apple forums: tickets/resumption setters](https://developer.apple.com/forums/thread/691724),
[Apple forums: min/max TLS version](https://developer.apple.com/forums/thread/715553).
Search summaries only; the Security/Network framework headers were not read, and nothing here is verified on a
device.

## 7. State

HEAD `74550de`, branch `feature/multi-mac-attention`; no commit, stash, reset or branch change; the 51 status
entries are preserved; this report is the only new file. Work stopped here for the owner's decision.
