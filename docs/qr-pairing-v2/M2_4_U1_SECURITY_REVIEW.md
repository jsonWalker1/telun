# M2.4-U1 — Independent security review

Date: 2026-12-06. Read-only static review. No code, test, build, commit, stash or branch change; nothing was run;
this report is the only new file. HEAD `74550de`, branch `feature/multi-mac-attention`. Reviewer: the main Claude
session, **not** the author-independent security-reviewer agent (none was launched; you start agents). It is therefore
not independent of the author of the change in the strict sense, and it is not a cryptographic review.
Test numbers below are the ones recorded in `M2_4_U1_FULL_HANDSHAKE_REPLAY.md`; I did not re-run them.
Labels: **CONFIRMED** (read in code or repository this session), **HYPOTHESIS**, **LIMIT** (a limit of the tests),
**UNVERIFIED** (not checked or not checkable here).

## 1. Decision

**APPROVED WITH CONDITIONS.** No Critical, High or Medium finding. The production change is small, keeps the draw
order and the defaults of the key generation, and the replay tests do exercise the real state machines against
reference values. The conditions (section 8) are acceptance of stated limits and a wording correction, not code
changes required before continuing.

## 2. What was reviewed

`git diff HEAD` of the two production files (they had no earlier uncommitted changes, so the diff is exactly this task's:
`QrPairingInitiator.kt` 19 insertions and 3 deletions, `QrPairingResponder.swift` 6 insertions and 2 deletions;
25 and 5 in all), both production call sites, the new tests `QrPairingVectorReplayTest.kt` and `QrPairingVectorReplayTests.swift`
as described in the report and as far as their structure goes, the test vector file, the reference script's imports and
function list, `Package.swift`'s exclusion rules.

## 3. Findings

| # | Severity | Status | Finding |
|---|---|---|---|
| U-1 | Low | CONFIRMED | The new parameters are reachable by any code in the module; protection is a convention plus a narrow source scan |
| U-2 | Informational | CONFIRMED | The two scan tests are weak: they look only at the known call site (the first `QrPairingInitiator(` / `QrPairingResponder(` in one file) and the identifier `QrInitiatorValues` |
| U-3 | Informational | CONFIRMED | `fresh` is an extra field that holds the same key pair and nonce: no new copy, same lifetime, but a future wipe of key material must cover it |
| U-4 | Informational | CONFIRMED (LIMIT) | The mutation tests flip bits in AEAD-protected records and MACs; they show integrity, not that a *signature that fails inside a valid record* is refused against the reference |
| U-5 | Informational | CONFIRMED (LIMIT) | Signing is an oracle: the platform's own ECDSA signing is not exercised against the reference; only the signature input and the verification of reference signatures are |
| U-6 | Informational | CONFIRMED | The report's one-line summary "every observable cryptographic value equals the reference's" is stronger than its own table (several values are CONSISTENCY echoes of injected inputs) |
| U-7 | Informational | HYPOTHESIS | The vector's fixed ephemeral private scalars and the test identities are in the repository; harmless as test values, but they must never be reused as real keys |

### U-1 — injection reachable from production code (Low)
`QrInitiatorValues` is `internal` and its constructor is public within the module; the Swift parameter `ephemeralKey:` is
a default argument of an internal initialiser. Nothing prevents a future production change from passing fixed values.
Mitigations that exist: the only construction sites (`PairingCoordinator.kt:4506` and `Pairing.swift:2830`, CONFIRMED
by reading both and by `rg`) pass neither `fresh`/`ephemeralKey` nor `random`; the Android scan test checks that no
other main file mentions `QrInitiatorValues`. The same class of exposure **already existed** before U1: the
`random: SecureRandom` parameter of the initiator and the `random:` closure of the responder let a caller choose the
nonce, `pid` and `ps` (CONFIRMED from the diff context). U1 adds the ephemeral key to that surface, it does not open a new
kind. Recommendation: accept; no code change.

### U-2 — scan tests are narrow (Informational)
The Android test locates the first `QrPairingInitiator(` in `PairingCoordinator.kt` and checks that its argument text has
no "fresh"; that is the right place (CONFIRMED: line 4506 is the only occurrence). The Swift test does the same for the
first `QrPairingResponder(` in `Pairing.swift` (CONFIRMED: line 2830 is the only occurrence). A new call site in
another file, or a `random:` replaced by a fixed closure (the pre-existing surface), would not be caught. The task
rightly calls this a supplementary safeguard.

### U-3 — lifecycle of the key (Informational)
CONFIRMED: before the change the Android ephemeral key pair and nonce were `private val` properties for the life of the
initiator; there is no wipe or nulling anywhere (`rg` finds no assignment other than the initialiser; B-04). After the
change `fresh` is one more reference to the same objects (not a copy). Lifetime and reachability are unchanged. On
macOS the key stays a local `let macKey` inside `receiveInit`, used for the shared secret and the public point, never
stored (CONFIRMED: `macKey` appears only at lines 279–280 area of the file); the new field holds a closure, not a key.

### U-4, U-5, U-6 — test limits
See sections 6 and 7.

### U-7 — fixed test values in the repository
CONFIRMED: the vector holds two raw ephemeral private scalars (`phoneEphemeralPrivate`, `macEphemeralPrivate`), fixed nonces
and public identity keys with fixed-nonce signatures; no identity **private** key is in the vector (CONFIRMED by listing
`inputs`). The reference script computes with test scalars (`ecdsa_sign_fixed_k`); whether its test identity keys equal
any real device's key is UNVERIFIED (they are patterned test values, INFERRED). `protocol/` is not part of any app
build: the Swift package excludes every non-Swift path outside the listed sources (`everythingExcept`, CONFIRMED by
reading it) and the Android tests read the file through a test-only system property (`bridgey.repoRoot`, build.gradle:129).

## 4. Answers to the security questions

**1. Does the production path keep the original cryptographically random generation? — Yes (CONFIRMED).**
Android: `QrInitiatorValues.generate` contains exactly the three removed statements in the same order: id from
`UUID.randomUUID()`, an EC P-256 key pair from `KeyPairGenerator` initialised with the `random` argument, a 32-byte nonce
from `random.nextBytes`. The default of `random` is still `SecureRandom()`. Kotlin evaluates the default of `fresh`
when the constructor is invoked, before the property initialisers, so the draws happen at construction as before
(nothing between them used `random`: the only other uses of `random` in the file were the two removed lines).
macOS: the default closure is `{ P256.KeyAgreement.PrivateKey() }`, the same CryptoKit initialiser; `random` is unchanged.

**2. Can the production app use the deterministic test keys by mistake? — Not without a code change (CONFIRMED).**
No configuration, build flag or file feeds the new parameters; the vector is not packaged (section U-7); both
production constructions use the defaults. See U-1/U-2 for the residual convention-only protection.

**3. Can the injected closure be called in a different order than the original generator? — No (CONFIRMED by the diff).**
macOS: `ephemeralKey()` is called exactly where `P256.KeyAgreement.PrivateKey()` was: after the pid check, point
validation and the binder check (step 9), once per handshake, before `random(32)`. A failed binder never calls it.
Android: one call of `generate` per initiator, ID → key → nonce. No test asserts the relative order of
`ephemeralKey()` and `random(32)`; both are independent CSPRNG draws in production, so the relative order has no
security meaning (LIMIT, harmless).

**4. Did the lifecycle of private keys change? — No (CONFIRMED), see U-3.**

**5. Are the original checks and the order of operations preserved? — Yes (CONFIRMED).** The diff touches no message
field, transcript item, algorithm, timer, state transition or check; the point validation, the binder comparison,
the identity-key match (R3-6) and signature steps are outside the changed lines. The Mac test replays the `pid`,
point and binder checks in their original positions (flipping each reaches the original rejection).

**6. Do the tests exercise the real state machines? — Yes (CONFIRMED by reading the tests).**
`QrPairingVectorReplayTest` constructs the production `QrPairingInitiator` and drives `precheck`, `m1`, `receive`, `m6`,
`handOver`; `QrPairingVectorReplayTests` constructs the production `QrPairingResponder` and drives `start`, `receiveInit`,
`receive`, `accept`. Neither uses a `TestMac`/`QrTestPhone` for the replay (the phone helper is used only in the
"production default" test).

**7. Circular dependency on the implementation? — Not in the compared values; two limits remain.**
Compared against values the Python reference computed: the URI; the binder; M3 and M4 records; DONE_M and DONE_P; the
check code; the session id and key; the signature inputs; the pinned key, ids and names recovered from the
reference's encrypted records (these come out of the reference ciphertext, so they are not echoes). CONSISTENCY
only, correctly labelled in the report: the injected ephemeral keys, nonces, `pid` and handshake id in M1/M2.
Limits: U-4 and U-5. A value the machine computes and that only enters a later compared value (for example `z`, the key
schedule, `TH_2`) is checked implicitly: a wrong one would change an AEAD record or a Finished MAC that is compared.
A compensating pair of errors is not excluded but is implausible (HYPOTHESIS, argued in the report).

**8. Is the claim of an independent reference supported? — Largely yes, with one caveat.**
CONFIRMED: the script imports only `base64`, `hashlib`, `hmac`, `json`, `sys`; P-256 arithmetic, ECDH, ECDSA with a fixed
nonce, AES block and GCM/GHASH, HKDF are written out in the file; only SHA-256 and HMAC come from the standard library
(so the vector is independent of CryptoKit and JCA). The script's output was reproduced and equals the committed
vector (the replay report states it; CONFIRMED when it was run in the previous step). Caveat (B-10, CONFIRMED earlier):
the reference, the specification and the implementations share an author, so a shared misunderstanding of the
protocol is not excluded; no third-party vectors (RFC 5869, NIST, Wycheproof) back it. I did not audit the script's
cryptographic code line by line.

## 5. Test isolation

CONFIRMED: the fixed keys appear only in test sources and in the JSON vector under `protocol/test-vectors/`; production
sources contain no vector value (the diff shows none). The Swift test builds the key from the vector's raw scalar via
`P256.KeyAgreement.PrivateKey(rawRepresentation:)` in the test file; the Android test builds a `KeyPair` from the scalar
with `ECPrivateKeySpec` in the test file. The replay tests are not part of any release artifact (test targets).

## 6. What the negative tests do and do not show

CONFIRMED structure: a loop flips one bit of every byte of the M3 record (245), M4 record (260), DONE_M (32), DONE_P (32)
and the binder (32); each case builds a fresh state machine; each is expected to be refused with no write and (Android M3)
no signature made. Other cases: invalid and all-zero points, a changed Mac nonce, a different handshake id, `pid`.
**LIMIT (U-4):** a bit flip in an AEAD record fails at decryption, so these cases show the integrity check, the
Finished/DONE comparisons for the MACs, and that nothing is written; they do not show that a *validly encrypted* record
with a wrong signature, wrong Finished or wrong identity is refused. Those paths are covered by the M2.2 fault-injection
tests (`M4Fault`, the initiator's `finishedFault` and key faults), which use a peer built from the same core, i.e. not
against the independent reference. A reference-based version would need the reference to emit wrong-signature
vectors.

## 7. Limits of the whole approach (not defects)

- One positive vector: mode `new`, an unpinned phone, an ASCII name. Repair and refresh modes, non-ASCII or long names, an
  upper-case Mac id and a check code with a leading zero have no reference values (T6, not approved).
- The signature is an oracle (U-5): the platform's ECDSA signing code is not compared with the reference because the
  reference signs with a fixed nonce.
- Intermediate values inside the state machines are not exposed (no test hook), only their effects.
- No hardware, no coordinator, no network: the replay is the pure state machines.
- Nothing was built or run in this review: the results are as reported by the implementation step (UNVERIFIED by me).
- Independent cryptographic review of the protocol and the reference remains outstanding.

## 8. Conditions and recommendations

Conditions for approval (none requires a code change before continuing):
1. Accept the limits of sections 6 and 7 (single vector, signing oracle, bit-flip negatives) as the stated scope of
   what "verified against the reference" means.
2. Correct the one-line summary in `M2_4_U1_FULL_HANDSHAKE_REPLAY.md` section 1 so that it says "every observable value
   except the injected inputs" (U-6); the table is already accurate. (A documentation edit; I did not make it.)
3. Treat U-1 as a standing rule: no production call site may pass `fresh`, `ephemeralKey` or a custom `random`; a reviewer
   should look for it in any diff touching `PairingCoordinator.kt` or `Pairing.swift`.

Optional, low priority: broaden the scan tests to every main file (U-2); a second reference vector for repair/replace
(T6); reference-emitted negative vectors for a wrong signature inside a valid record (U-4).

## 9. State

HEAD `74550de`, branch `feature/multi-mac-attention`; no commit, stash, reset or branch change; the working tree is
unchanged by this review except this file (62 status entries, the same as after the implementation step).
**Decision: APPROVED WITH CONDITIONS.**
