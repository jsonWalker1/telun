# M2.4-U1 — Full QR Pairing V1 handshake replay against the independent reference

Date: 2026-12-06. HEAD `74550de`, branch `feature/multi-mac-attention`, no commit, stash, reset or branch change.
Work stopped here for a separate security review of the production diff (that review now exists:
`M2_4_U1_SECURITY_REVIEW.md`, decision **APPROVED WITH CONDITIONS**, see section 7). Labels: VERIFIED (run or read this
session), CONSISTENCY (a value that only echoes what a test injected; not independent evidence), INFERRED, UNKNOWN.

## 1. Result

**No difference from the independent reference was found, on either platform.** The real Mac responder
(`QrPairingResponder`) and the real phone initiator (`QrPairingInitiator`) were each driven through M1–M6 with the fixed
inputs of `protocol/test-vectors/qr-pairing-v1.json`. Every observable cryptographic **output** of the state machines
(binder, the M3 and M4 records, DONE_M and DONE_P, the check code, `session_id`, `session_key`, the signature inputs
handed to the signer) was compared with the value the reference computed. The **injected inputs** (the ephemeral keys,
the nonces, `pid` and the handshake id) are not independently verified: they appear in M1 and M2 only as echoes of
what the test injected (marked CONSISTENCY in section 3). Changing a single bit of a reference message makes the state
machine refuse it and write nothing; this shows record and MAC integrity, not that every possible invalid signature is
refused (section 4).

> Documentation correction, 2026-12-06 (M2.4 documentation closure): this paragraph replaces an earlier sentence that
> said every observable value equals the reference's, which overstated the evidence. Results, counts and technical
> facts of the report are unchanged.

- The reference is independent: `protocol/tools/qr_pairing_v1_reference.py` is Python standard library only, with its
  own P-256, ECDSA, AES-GCM, HKDF and TLV code (its header says so). **It has not undergone an independent
  cryptographic audit**; I did not audit its 458 lines either.
- **Its output was reproduced:** `python3 -I protocol/tools/qr_pairing_v1_reference.py` (to a scratchpad file, nothing
  written into the repository) equals the committed `qr-pairing-v1.json` byte for byte (`diff` empty). Until now that
  was UNKNOWN.
- Test results: targeted QR sets Android 117/117 and macOS 140/140; full suites Android `:app` 1027/1027,
  `:core:discovery` 11/11, macOS 1075/1075; 0 failures, 0 skipped.

## 2. The production change (the only one)

Approved scope: an injectable source of the ephemeral key (and, on Android, the handshake id and nonce, because the
phone creates all three inside the class). Defaults are today's code. `git status` shows exactly two production
files changed by this task, and the diffs below are against copies taken before it.

```diff
--- QrPairingResponder.swift (macOS)
@@ stored properties
     private let random: (Int) -> Data?
+    /// The Mac's ephemeral ECDH key for one handshake. Production: a fresh key. A test may supply a fixed one.
+    private let ephemeralKey: () -> P256.KeyAgreement.PrivateKey
@@ init
-         random: @escaping (Int) -> Data? = QrPairingResponder.secureRandom) {
+         random: @escaping (Int) -> Data? = QrPairingResponder.secureRandom,
+         ephemeralKey: @escaping () -> P256.KeyAgreement.PrivateKey = { P256.KeyAgreement.PrivateKey() }) {
         self.random = random
+        self.ephemeralKey = ephemeralKey
@@ receiveInit
-        let macKey = P256.KeyAgreement.PrivateKey()
+        let macKey = ephemeralKey()
         guard let macNonce = random(32) ...      // order unchanged: key first, then the nonce
```
```diff
--- QrPairingInitiator.kt (Android)
+import java.security.KeyPair
+/** The values one handshake takes fresh: its id, the phone's ephemeral ECDH key pair and its nonce. ... */
+internal class QrInitiatorValues(val handshakeId: String, val ephemeral: KeyPair, val nonce: ByteArray) {
+    companion object {
+        fun generate(random: SecureRandom): QrInitiatorValues = QrInitiatorValues(
+            UUID.randomUUID().toString().lowercase(),
+            KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1"), random) }.generateKeyPair(),
+            ByteArray(32).also(random::nextBytes),
+        )
+    }
+}
@@ constructor
     private val random: SecureRandom = SecureRandom(),
+    private val fresh: QrInitiatorValues = QrInitiatorValues.generate(random),
-    val handshakeId: String = UUID.randomUUID().toString().lowercase()
+    val handshakeId: String = fresh.handshakeId
-    private val ephemeral = KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1"), random) }.generateKeyPair()
-    private val nonce = ByteArray(32).also(random::nextBytes)
+    private val ephemeral = fresh.ephemeral
+    private val nonce = fresh.nonce
```

Why the production behaviour is unchanged (by reading the diff): the Android default builds the same three values by the
same three statements in the same order (id, key pair from `random`, nonce from `random`); the Mac default is the
same `P256.KeyAgreement.PrivateKey()` initialiser at the same place, still before `random(32)`. No protocol field,
algorithm, transcript, timer or message changed. The only production callers (`PairingCoordinator.kt` ~4506,
`Pairing.swift` ~2830) pass neither new parameter; a source scan test checks that (it is a supplementary static
check, not a behaviour test).

How test values are kept out of production: the fixed keys exist only in the test sources and in the JSON vector in
`protocol/test-vectors/`; the production code has the parameter and the default, nothing else. The parameters are
constructor arguments, not configuration, flags or build variants: nothing in a release build can set them
without a code change. The parameter itself is reachable by any code of the module (Kotlin `internal`; Swift
module-internal), which is why the scan test exists.

## 3. What is verified against the reference, value by value

Platform fields: **A** = Android initiator test (`QrPairingVectorReplayTest`, 7 tests), **M** = macOS responder test
(`QrPairingVectorReplayTests`, 8 tests). A cell with "ref" is an equality with a value the Python reference produced.

| Step | Value | A | M | How it is compared |
|---|---|---|---|---|
| Offer | URI (pid, ps, mid, mfp) | – | ref | the responder with the vector's randomness and identity produces `expected.uri` |
| M1 | `pid`, handshake id | CONSISTENCY | CONSISTENCY (input) | echoes of injected inputs |
| M1 | phone ephemeral key, nonce | CONSISTENCY | – | echoes of the injected key and nonce |
| M1 | **binder** | ref | ref | A produces `expected.binder`; M accepts the reference's binder (context, handshake id, early secret, binder key all must agree) |
| M2 | Mac ephemeral key, Mac nonce | – | CONSISTENCY | echoes of the injected key and nonce |
| ECDH `z`, HKDF key schedule, `T_1`, `T_2`, `TH_2` | not observable | ref (implied) | ref (implied) | observable only through the records below: a wrong `z`, hash or key makes the AEAD open fail |
| M3 | **record** (T_3: identity, signature, FIN_M, AEAD) | ref: reference's record opens, and verifies | ref: produced record equals `expected.macAuthRecord` | deterministic AES-GCM, so equality covers key, IV, AAD, `T_3` bytes and FIN_M |
| M3 | Mac signature input | ref | ref | the signing closure receives exactly `expected.macSignatureInput` (M); A verifies the reference signature over the reference transcript |
| M4 | **record** (T_4: identity, signature, FIN_P) | ref | ref: reference's record accepted | A produces `expected.phoneAuthRecord`; M opens and verifies it |
| M4 | phone signature input | ref | – | the signer receives exactly `expected.phoneSignatureInput` |
| Check code | six digits | ref | ref | equals `expected.checkCode` (165040) on both |
| M5 | **DONE_M** | ref: accepted | ref: produced equals `expected.doneMac` | |
| M6 | **DONE_P** | ref: produced equals `expected.donePhone` | ref: accepted | |
| Session | `session_id`, `session_key` | ref | ref | hand-over (A) and write (M) equal `expected.sessionId` and `expected.sessionKey` |
| Pin write | device ids, identity key, name | ref | ref | equal the vector's inputs (Mac: key text equals the reference's phone key; Android: the Mac's key, id and name) |

Negative tests (all against the reference's messages, one bit changed at a time):

| Mutation | Android | macOS | Expected |
|---|---|---|---|
| every byte of M3 record (245 cases) | fails, no signature made | – | refused |
| every byte of M4 record (all bytes) | – | `ended(.failed)`, no write | refused |
| every byte of DONE_M (32) | `Fail`, no write | – | refused |
| every byte of DONE_P (32) | – | `close(.failed)`, never `.write` | refused |
| every byte of the binder (32), another handshake id, another `pid` | – | `close(.failed)` / `expiredOrUnknown` | refused |
| invalid or all-zero Mac ephemeral point, changed Mac nonce | `Fail` | – | refused |
| invalid phone ephemeral point in M1 | – | `close(.failed)` | refused |
| a message of another handshake id | `Failure.PROTOCOL` | – | refused |

Production default (random values still random): Android `QrInitiatorValues.generate` gives lowercase UUIDs, 32-byte
nonces and different keys per call, and two initiators built without the parameter send different M1 values;
macOS: two responders built without the parameter answer with different, valid P-256 ephemeral keys.

## 4. What is not verified, and limits (honest list)

- **Consistency, not independence:** the ephemeral keys and nonces, `pid` and handshake id are injected, so their
  appearance in M1/M2 only shows that the injection works (marked CONSISTENCY above).
- **Not observable and so only implied:** `z`, the early/handshake secrets, the key schedule and the transcript hashes
  inside the state machines. A wrong one would break the AEAD records and Finished values that are compared; but a
  direct comparison of each is done only for the core functions (the existing whole-handshake vector tests), not
  for the state machines' own private variables. A bug that cancels out between those and the compared values is
  not excluded, only made implausible.
- **Signing is an oracle, not independently verified platform signing:** the reference uses a fixed nonce, so the
  tests do not exercise the platform's own ECDSA signing of the state machines; the signing closure checks the
  **input** and returns the reference's signature. The **verification** of the reference's signatures by the real code is exercised (both
  machines verify the reference's signature over the reference's transcript). The platforms' own signing is covered
  by the earlier tests with a peer built from the core, not by the reference.
- **Bit-flip negative tests show integrity, not every invalid-signature case:** flipping one bit of an AEAD record, a
  DONE value or the binder fails at decryption or at the MAC comparison. This demonstrates record and MAC integrity and
  that nothing is written. It does not show that a *validly encrypted* record with a wrong signature, wrong Finished
  value or wrong identity is refused against the reference; those branches are covered by the earlier fault-injection
  tests (`M4Fault`, the initiator's fault cases), which use a peer built from the same core, not by the reference.
- **One positive reference vector** (mode `new`, an unpinned phone, an ASCII name). Repair and refresh modes, long or
  non-ASCII names, an upper-case Mac id and a check code with a leading zero have no reference values (that is T6, not
  approved).
- **The reference was reproduced, not audited, and has had no independent cryptographic audit:** its output equals the committed vector, which shows that the
  committed file is current; it does not prove that the reference code is free of a shared misunderstanding with
  the specification's author (B-10). No third-party vectors (RFC 5869, NIST, Wycheproof) were added.
- **Not covered by this step:** the coordinators (sockets, sessions, timers, order pin → M6 → hand-over), anything on
  a device, the TLS work, CI parity with `-warnings-as-errors` (backlog REL-28).
- No warning was produced in the changed production files or the new tests (checked in the build logs; the flagged
  macOS build still fails on old code at HEAD for reasons unrelated to this work).

## 5. Files

Production (2): `android/app/src/main/java/dev/bridgey/android/QrPairingInitiator.kt`,
`macos/Sources/BridgeyMac/QrPairingResponder.swift`.
Tests: new `android/app/src/test/java/dev/bridgey/android/QrPairingVectorReplayTest.kt` (7 tests);
`macos/Tests/BridgeyMacTests/QrPairingVectorReplayTests.swift` rewritten from the earlier partial version (3 → 8 tests).
No other file was changed. `git status --short` differs from the state before this task by exactly these four files
(the two production files and the new Android test now show as modified or untracked; the Mac test was already new).

## 6. Test results

| Run | Result |
|---|---|
| Android targeted (`Qr*`, trust transactions, replacePin rollback, Forget, identity trust) | 117 tests, 0 failures, 0 skipped |
| macOS targeted (`QrPairing*`, trust registry, identity trust/Mac identity, log hygiene) | 140 tests, 0 failures |
| Android full `:app` | **1027 tests, 101 classes, 0 failures, 0 skipped** (before this step 1020; +7) |
| Android full `:core:discovery` | 11 tests, 0 failures |
| macOS full `swift test` (without `-warnings-as-errors`) | **1075 tests, 0 failures** (before 1070; +5 net: the earlier 3 partial tests became 8) |
| Python reference reproduction | output equals the committed vector |

The first Android run of the new tests had one failure in my own test of "a message of another handshake id" (the
test built the same id by mistake); fixed in the test, no production change and no difference from the reference.

## 7. For the security review

Read: the two diffs in section 2 (about 25 lines in all), then `QrPairingVectorReplayTest.kt` and
`QrPairingVectorReplayTests.swift`. Questions: (1) is the order of the random draws the same (Android: id, key pair,
nonce; Mac: key, nonce); (2) can any production path pass a fixed key or id; (3) does the replay compare against the
reference or only against itself (section 3 marks which); (4) are the limits in section 4 acceptable.

**Review status (updated 2026-12-06):** the security review exists: `M2_4_U1_SECURITY_REVIEW.md`, decision **APPROVED WITH
CONDITIONS**. It was done by the main session that wrote the change, not by the `security-reviewer` agent, so it is
**not independent**, and it is not a cryptographic review. Its conditions are: accept the limits of section 4; correct the
overstatement in section 1 (done in this documentation closure); and keep the production call sites on the secure
defaults (recorded as a standing review requirement in `AGENTS.md`, "Standing review requirement: QR pairing call
sites"). Per your rule, no cryptographic code was changed and any difference from the reference would have stopped the
work; there was none.
