# Laboratory protocol: Secure Enclave key authorization on macOS (M7, M8)

Date: 2026-12-08. Documentation only. No production code, test, config or build change; no commit, no push; nothing in Telun's Keychain or Keystore was touched. Experiments were run by the assistant on the owner's Mac; the owner performed the Touch ID / lock / unlock actions.

Evidence labels: **VERIFIED** = confirmed in source code, API output or a file that exists; **OBSERVED** = measured in these experiments (every run **n = 1**, one Mac, one macOS build); **INFERRED** = reasoning from observations or documentation, not measured; **UNKNOWN** = not established. Recommendations (sections 11-17) are kept apart from evidence (sections 2-10).

## 1. Executive summary

- **M7 (OBSERVED, n = 1 per run):** after one Touch ID, **separate new processes** that loaded the same key reference signed without another prompt at +10, +30, +60 and +120 s; a prompt appeared at +200 s; at +290 s signing succeeded again (**unexplained anomaly, not a confirmed extension**); prompts at +310 and +330 s. The authorization is shared across processes for **at least about 2 minutes**. Its end lies between about 2 and 3.5 minutes; its exact maximum length is **not established**.
- **M8 (OBSERVED, n = 1):** with only `.privateKeyUsage`, a key protected `WhenUnlockedThisDeviceOnly` stopped signing on a locked Mac after a grace period of **at least 9 s and under 25 s**; a key protected `AfterFirstUnlockThisDeviceOnly` kept signing during the whole lock (about 65-80 s). Both signed again after unlock.
- **Scope caveat (VERIFIED):** the test keys were CryptoKit Secure Enclave keys held in memory, with their `dataRepresentation` in a temporary file. **No Keychain item was involved**, so the Keychain ACL that protects Telun's real identity item was not part of these experiments.
- **What this means (INFERRED):** on the Mac the hardware offers (i) a window of minutes after Touch ID, (ii) use only while unlocked, or (iii) use at any time after first unlock; **none of these is a 12-hour window**. Any process of the same user that holds a key reference could sign within these rules in the lab. Telun's current class (`AfterFirstUnlock`) gives no time limit and no per-process isolation beyond the Keychain ACL and the hardened runtime.
- **Recommendation (section 17, the owner's and a human cryptographic reviewer's decision):** the current implementation may stay on `AfterFirstUnlock` for now, because `WhenUnlocked` breaks background reconnect and the authorization grant is not designed to completion; but an authorization grant limits the **duration** of an unlock only and **does not protect against a compromised process that can sign**.

## 2. Aim of the experiments

1. Does Secure Enclave authentication (Touch ID, `.userPresence`) hold across separate processes, and for how long?
2. Can a Secure Enclave key be used while the Mac is locked, depending on its accessibility class (`WhenUnlockedThisDeviceOnly` vs `AfterFirstUnlockThisDeviceOnly`)?
3. Consequences for Telun: background operation, reconnect, protection of the identity key, and the design in `KEY_USE_LIMITATION_DESIGN.md` (authorization grant).

## 3. Test environment (VERIFIED)

| Item | Value |
|---|---|
| Machine | MacBook, model identifier `Mac16,13` (Apple silicon), `SecureEnclave.isAvailable = true` (checked by the experiment programs) |
| OS | macOS 27.0.1 (Darwin 27.0.0) |
| Toolchain | Xcode 27.2, Apple Swift 6.4.2; programs compiled with plain `swiftc`, run from the shell of the owner's login session |
| Subjects | throwaway command line programs; **not** Telun; unsigned, no entitlements, no Keychain access group; no Telun key or item read or written |
| Sources and raw output | `~/projekty/telun/debug/cases/2026-12-mac-key-auth-lab/` (outside git): `m7*.swift`, `m7d.sh`, `m8*.swift`, `m8.sh`, `m7c.out`, `m7d.out`, `m8.out`. The raw output of the first two M7 runs (A, B) and of M7b exists only in the session transcript, not as files |
| Repetitions | **one run per experiment** (n = 1) |

## 4. Technology and API (VERIFIED in the program sources)

- CryptoKit `SecureEnclave.P256.Signing.PrivateKey(compactRepresentable:accessControl:authenticationContext:)`, `signature(for:)`, `dataRepresentation`, `init(dataRepresentation:authenticationContext:)`.
- `SecAccessControlCreateWithFlags` with `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` or `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` (the *ThisDeviceOnly* variants were used, not the plain `WhenUnlocked`/`AfterFirstUnlock` constants) and flags `.privateKeyUsage` (M8, M7 base) or `.privateKeyUsage + .userPresence` (M7 family).
- `LocalAuthentication.LAContext` (`localizedReason`, `touchIDAuthenticationAllowableReuseDuration`, `invalidate()`).
- `CoreGraphics.CGSessionCopyCurrentDictionary()["CGSSessionScreenIsLocked"]` as the lock-state indicator in M8.
- Distinct from Telun's production key: Telun stores a CryptoKit `dataRepresentation` **inside a login-keychain generic-password item** with `AfterFirstUnlockThisDeviceOnly` and `.privateKeyUsage` only (IdentityKey.swift:73-84, Pairing.swift:6574).

## 5. Method

**Prompt detection (M7 family, M7d):** a sign that does not return within 4 s is classified as "waiting for an authentication prompt" and the probe process is killed. A plain key load takes about 1.1-1.3 s and an already-loaded sign about 0.01 s (OBSERVED in M7/M7b), so 4 s separates a prompt from a normal call; a prompt answered by a user takes about 3-5 s (OBSERVED), which is why 4 s is only a classification threshold, not a precise detector. The probe cannot see the dialog itself.

**Experiments run:**
- **M7 A/B (preliminary):** one key object, default context vs `reuse=300 s`, signs 3 s apart.
- **M7b C1-C5 (preliminary):** the same key reloaded with a new context (reuse 300 / reuse 0 / none), and after `ctx.invalidate()`.
- **M7c (preliminary, defective):** fresh load without context at about +31, +125 and +311 s from within one process; the +311 s call blocked on an unanswered prompt and the run was cut by its time limit; the owner reported being present only for the first prompt (see 9).
- **M7d (principal M7 result):** one process created a `.userPresence` key, the owner touched Touch ID once, the process wrote the key reference to a temp file and exited; separate new processes then loaded the reference (no context) and tried to sign at nominal +10, +30, +60, +120, +200, +290, +310, +330 s; a probe over 4 s was killed (BLOCKED). The temp file was deleted at the end.
- **M8:** two keys (`WhenUnlocked`, `AfterFirstUnlock`; both `.privateKeyUsage` only, **no user presence**) were created and written to temp files; every 8 s a separate process loaded each one and signed, logging the lock state. The owner locked the Mac (Ctrl+Cmd+Q), left it about a minute and unlocked by Touch ID or password. Temp files deleted at the end.

## 6. Results of M7 (OBSERVED)

### 6.1 M7d: authorization window across processes
`T0` is stamped after the creating process finished its authentication and first sign (a few seconds after the actual touch). Log times are taken when each probe finished; a BLOCKED probe is stamped 4 s after it started.

| Nominal mark | Log time | Offset from T0 (log) | Result |
|---|---|---|---|
| T0 | 18:41:59 | 0 | authenticated (one Touch ID) |
| +10 s | 18:42:11 | 12 s | SIGNED (no prompt) |
| +30 s | 18:42:32 | 33 s | SIGNED |
| +60 s | 18:43:01 | 62 s | SIGNED |
| +120 s | 18:44:02 | 123 s | SIGNED |
| +200 s | 18:45:23 | 204 s (start about 200 s) | BLOCKED (prompt) |
| +290 s | 18:46:52 | 293 s | SIGNED (anomaly) |
| +310 s | 18:47:13 | 314 s (start about 310 s) | BLOCKED (prompt) |
| +330 s | 18:47:34 | 335 s (start about 330 s) | BLOCKED (prompt) |

Reading (OBSERVED + INFERRED): a key authenticated by one process was usable by another new process, with no context, for at least about 120 s. A prompt was demanded no later than about 200 s. The documented upper limit of LocalAuthentication reuse is 300 s (Apple documentation and a third-party course, DOCUMENTED, not re-verified here): the measured window ends **earlier** than that limit, between about 2 and 3.3 minutes (INFERRED, n = 1). **The experiment did not establish the maximum or a guaranteed lifetime.**

### 6.2 Preliminary M7 runs (OBSERVED)

| Run | Observation |
|---|---|
| M7 A (default context) | sign #1 3.21 s (prompt), sign #2 0.01 s |
| M7 B (reuse 300 s) | #1 5.03 s (prompt), #2 and #3 0.01 s |
| M7b C2 (new context, reuse 300, 3 s later) | 1.12 s |
| M7b C3 (new context, reuse 0) | 1.31 s |
| M7b C4 (`invalidate()` then the old key object) | error `CryptoTokenKit -2 "LAContext.externalizedContext failed"` |
| M7b C5 (no context) | 1.11 s |
| M7c (fresh load, no context) | +31 s 3.65 s, +125 s 3.01 s (ambiguous, see 9), +311 s did not return |

Reading: within one key object, further signs needed no new prompt regardless of the configured reuse duration (OBSERVED in 3 s, n = 1); invalidating the context made the key object unusable (OBSERVED). A reloaded key without any context also signed within a few seconds of the authentication (OBSERVED, durations consistent with no prompt; the dialog was not observed).

## 7. Results of M8 (OBSERVED)

Lock state from `CGSSessionScreenIsLocked`; probes every 8 s; all lines of the run:

| Time | Locked | WhenUnlocked | AfterFirstUnlock |
|---|---|---|---|
| 18:49:38, 18:49:46 | false | OK | OK |
| 18:49:54, 18:50:03 | true | OK | OK |
| 18:50:11 to 18:50:59 (7 probes) | true | **ERROR** `-25308 unable to sign digest` (`AKSError -536870174`) | OK |
| 18:51:07 to 18:52:12 (9 probes) | false | OK | OK |

- The lock happened between the probes at 18:49:46 (unlocked) and 18:49:54 (locked). The last locked OK of the `WhenUnlocked` key was 18:50:03 and its first error 18:50:11. Therefore the grace period lasted **at least 9 s (18:49:54 to 18:50:03) and under 25 s (18:49:46 to 18:50:11)**. (An earlier summary said "about 15-20 s"; the data do not support that precision. Corrected in `KEY_USE_LIMITATION_DESIGN.md`.)
- The Mac stayed locked from before 18:49:54 to between 18:50:59 and 18:51:07, about 65-80 s.
- `AfterFirstUnlock` signed in all 9 locked probes.

## 8. Tables of measured values
Sections 6.1, 6.2 and 7 contain all measured values; no values were estimated, averaged or invented. Counts: M7d 8 probes (1 run); M8 20 probe pairs (1 run). There are no repetitions, so no variance or confidence statement is possible.

## 9. Anomalies and unexplained measurements

1. **M7d +290 s SIGNED** between prompts at +200 s and +310 s. Hypothesis (**unconfirmed**): the owner touched a still-visible prompt at that moment (the owner was asked to touch only once and states having been present only for the first prompt). Alternative hypotheses not excluded: the reuse window is not a fixed length from the first authentication, or a prompt from the +200 s probe left state behind. **Not to be presented as an extension of the authorization window.**
2. **M7c at +31 s and +125 s took 3.65 s and 3.01 s**, longer than a plain load (about 1.1 s). Whether these were answered prompts is **UNKNOWN**: the owner's answer to "did you see a prompt there" was ambiguous ("at the first one, then I was not here"). M7c is therefore not used for the conclusions; M7d replaced it.
3. **Probe timing precision:** M7d marks are nominal; the log offsets are 2-5 s later because of process start and the 4 s wait (table 6.1). The end of the window is therefore known only within about +120 to +200 s.
4. **Lock timing in M8** is known only to the 8 s probe interval.
5. **Authentication sharing across keys is untested** (see 16).

## 10. Technical interpretation

- **Authentication is shared between processes for a limited time (OBSERVED, INFERRED mechanism).** The mechanism (system-level reuse of the user-presence result) is not documented by these experiments.
- **Within one process the authentication is held by the context/key object (OBSERVED, n = 1, 3 s).** Whether this persists beyond a few seconds was not tested.
- **`WhenUnlocked` denies use on a locked Mac after a grace period; `AfterFirstUnlock` does not (OBSERVED).** The denial came from the Secure Enclave / AppleKeyStore layer (`AKSError`).
- **Both classes allowed signing by an arbitrary separate process that held the key reference (OBSERVED in M8, no user presence set).** In production the reference is protected by the Keychain item's ACL; that layer was not exercised here (UNKNOWN for this lab, but see `SECRET_LIFETIME_AND_KEYCHAIN_ACCESS_AUDIT.md`, section 3.1, for the read ACL).
- Documentation vs measurement: nothing documented contradicts M8. Regarding M7, third-party sources state a 300 s cap; the measured window ended by about 200 s (INFERRED, n = 1), i.e. **not contradicting the cap but shorter than it**.

## 11. Security consequences (INFERRED from the observations)

1. A key reference leaked to, or loaded by, another process lets it sign: without a prompt under `.privateKeyUsage` only (M8), and for the length of the shared window after any Touch ID given for that key (M7d).
2. The accessibility class (`AfterFirstUnlock`) gives **no time bound** and does not distinguish processes.
3. `WhenUnlocked` reduces exposure to unlocked periods only, and with a delay after locking.
4. The authorization window is **minutes**, so a 12 h hardware window does not exist on the Mac.
5. A time-limited **software** grant cannot restrain a process that is allowed to call the key: that process can skip the check (see 14).

## 12. Impact on Telun's architecture (INFERRED; requirements from the task)

- Background work, BLE heartbeat and reconnect require the key to be usable while the Mac is locked and nobody is present: `AfterFirstUnlock` supports this; `WhenUnlocked` and `.userPresence` do not (OBSERVED for `WhenUnlocked`; for `.userPresence` by design of the prompt).
- The identity key must stay protected: today by the Keychain ACL (read in the Keychain audit), the hardened runtime without `get-task-allow` (VERIFIED on the installed app), and the enclave (not exportable).
- The user must not confirm each signature: a long-lived signing path cannot depend on a prompt.

## 13. Comparison of variants

| Property | A: `AfterFirstUnlock` (current) | B: `WhenUnlocked` | C: separate time-limited authorization grant |
|---|---|---|---|
| Usable on a locked Mac | yes (OBSERVED, whole lock) | no after a grace period of 9 to under 25 s (OBSERVED) | identity key as in A; grant is checked by the peer |
| Background reconnect while locked | works | blocked once locked (INFERRED from M8) | works inside the grant, blocked after expiry |
| Time limit on key use | none | only "while unlocked" | 12 h enforced by the **peer**, not by hardware |
| Other process holding the reference | can sign (OBSERVED in the lab) | can sign while unlocked and during the grace | can sign **and present the grant** inside the window |
| Compromised Telun process | can sign | can sign while unlocked | can sign inside the window |
| Needs Touch ID | never | never | once per grant (visible UI) |
| User-visible cost | none | reconnect lost while locked | "waiting for unlock" state at expiry |
| Protocol change / review | none | none | new credential, handshake binding, human cryptographic review |
| Evidence | M8 | M8 | design only; not implemented; hardware window shown too short (M7d) |

## 14. Threat model of the authorization grant

Grant = design in `KEY_USE_LIMITATION_DESIGN.md` section 4: a separate enclave key with `.userPresence` signs, after a Touch ID, a credential (both device ids, fingerprints of the identity and grant keys, notBefore/notAfter up to 12 h) that the peer verifies and expires with its own clock. **This is a proposal; none of it exists in code. All statements below are INFERRED.**

Premise stated first: **expiry of a grant is not sufficient protection against a compromised process that can sign.** Inside the window such a process can use the identity key and present the valid credential. The grant bounds the **time** of exposure, not the **capability**.

1. **Replay attack.** Threat: a recorded credential or handshake replayed to the peer. Assumptions: network attacker, no key access. Impact: none by itself (the credential carries no secret; the handshake needs the identity key's fresh signature). Mitigation: bind the credential to both device ids and key fingerprints; bind every handshake signature to fresh nonces/transcript; the peer keeps the highest accepted grant serial. Residual: low if the handshake is fresh per connection; **needs crypto review** of the binding.
2. **Theft of the grant token.** Threat: credential read from disk or memory. Assumptions: same-user process or malware. Impact: useless without identity-key use, but combined with a process that can sign it gives full use inside the window. Mitigation: treat the credential as non-secret but pair it with a signer-side limit (3, 4); bind it to the peer's device id; short windows for sensitive capabilities. Residual: medium inside the window.
3. **Compromise of a process on the Mac.** Threat: Telun process or injected code. Assumptions: code runs as the app (hardened runtime defeated, or a build with `get-task-allow`). Impact: signs freely under `AfterFirstUnlock` for as long as the grant runs; the grant gives no isolation. Mitigation: keep signing behind one narrow component (e.g. an XPC helper with a code-signing requirement), rate-limit and log signatures, user-visible signing indicator, keep the installed build free of debug entitlements, scope the credential to capability classes (short windows for KVM, screen share). Residual: **high inside the window; not removed by the grant**.
4. **Another process obtains the identity key reference.** Threat: reading the Keychain item or the blob. Assumptions: same-user process; for a non-listed app the Keychain would prompt (VERIFIED ACL, audit section 3.1) unless the same signing team is used. Impact: M8 shows such a process can then sign under `AfterFirstUnlock` at any time (lab, no ACL). Mitigation: keep the Keychain ACL tight and the signing certificate guarded; do not distribute the signing identity; consider a stricter ACL. Residual: depends on the ACL; **not tested against a second signed process (see 16)**.
5. **Revocation.** Threat: a grant that must be withdrawn before notAfter. Assumptions: user suspects compromise. Impact: without a mechanism the credential stays valid. Mitigation: peer-side revocation by grant serial and by forgetting the pair; an explicit "revoke authorization" action; the peer rejects serials below a floor it stores. Residual: an **offline peer cannot be told**; revocation is only as fast as the peer next sees the update; low to medium.
6. **macOS restart.** Threat: grant persisting across reboot with an unlocked-looking state. Assumptions: reboot by the user or by an attacker. Impact: the grant keeps working on the peer until notAfter because the peer cannot see a reboot. Mitigation: policy on the Mac that discards the stored credential at boot (Mac-side, not enforceable by the peer); `AfterFirstUnlock` already requires a first unlock after boot (VERIFIED by the platform definition, not measured here). Residual: low to medium; a design decision.
7. **System time change.** Threat: moving the peer's clock back to extend a grant, or the Mac's clock forward. Assumptions: attacker controls a clock. Impact: window extended if the peer uses wall-clock time. Mitigation: the peer measures validity with a monotonic clock from the first receipt of the credential (persisting the first-seen instant across restarts); the Mac's clock is not trusted. Residual: a peer reboot or a compromised peer clock; **Android Keystore behaviour under a clock change was not tested (UNKNOWN, A13)**.
8. **Expiry.** Threat: expiry during use. Assumptions: normal operation. Impact: reconnect fails; a running call is cut. Mitigation: no new handshake after expiry; a running call or transfer finishes up to a cap (owner chose 30 min); sensitive capabilities are not renewed without a new grant. Residual: a live session older than the window; limited by the cap.
9. **Reconnect after a long disconnect.** Threat: reconnecting with an old credential after days. Assumptions: user away. Impact: expired grant is rejected (intended). Mitigation: "waiting for unlock" state, renewal only from visible UI with Touch ID, no remote-triggered prompts (prompt bombing: rate limit, only on local user action). Residual: low.
10. **Loss or compromise of the Android device.** Threat: thief with the phone. Assumptions: phone possibly unlocked. Impact: Android's own key window is hardware-enforced (observed on the S23 spike, section 12 of the design document); within an unlocked period the thief can use Telun. Mitigation: user removes the phone's pin on the Mac (forget); phone lock with biometric strong or PIN; the Mac's grant does not help here. Residual: medium until the pair is removed on the Mac.
11. **Reuse of an old grant.** Threat: an old credential restored from backup or copied. Assumptions: attacker has an old file. Impact: valid until its notAfter. Mitigation: monotonic serial with a floor on the peer; notAfter at most 12 h; no re-issue of the same serial. Residual: the old credential stays valid until expiry or until a newer serial is seen.
12. **Renewal after expiry.** Threat: renewal piggy-backing on a Touch ID the user gave for something else. Assumptions: the Mac's authentication reuse is shared (M7d). Impact: **if authentication is shared across different keys** (not tested), another prompt in the system could authorize the grant key too. Mitigation: bind the prompt text and the grant to a visible, specific UI action; verify cross-key behaviour (16); rate-limit renewals. Residual: **UNKNOWN until cross-key reuse is measured**.

## 15. Open questions (UNKNOWN)

1. The exact length and variability of the shared authentication window (n = 1; the +290 s point).
2. Whether authentication for one key authorizes a different `.userPresence` key.
3. Whether a second, differently signed process can read Telun's real identity item (the lab used a file, not the Keychain item).
4. Whether the `WhenUnlocked` grace period is fixed, and how it behaves for `kSecAttrAccessibleWhenUnlocked` (non-`ThisDeviceOnly`) and for a Keychain-stored `SecKey` with `kSecAttrTokenIDSecureEnclave`.
5. Behaviour across sleep, display sleep without lock, fast user switching and a Mac with the lid closed (clamshell).
6. Whether the shared window depends on how the key was created (`LAContext` configuration at creation).
7. Behaviour across macOS versions and Macs.
8. Android: window under a clock change (A13), Smart Lock (A4), Direct Boot.
9. Human cryptographic review of the credential design.

## 16. Recommended further experiments (not run)

- **M9 cross-key reuse:** authenticate key X; probe a different `.userPresence` key Y at +5, +30 s. Decides threat 12.
- **M10 Keychain-stored key and item:** repeat M7d/M8 with the key reference stored as a Keychain item with the same attributes as Telun's, and read it from a second process signed by another identity; observe prompts and ACL behaviour.
- **M7e repeats:** the M7d protocol at least 5 times, probes timed individually, probes also at +150 s and +170 s, with the owner **away** from the machine (or with prompts suppressed) to remove the +290 s ambiguity.
- **M8b:** repeat with lock-state sampling every 2 s to bound the grace period; also display sleep without lock, sleep/wake, clamshell.
- **M11 `WhenUnlocked` non-`ThisDeviceOnly` and `SecKey` token variant.**
- **A13** by hand on the phone (clock change), **A4** Smart Lock.

## 17. Conclusions and recommendations

### 17.1 Confirmed conclusions (each with its experiment)
1. Secure Enclave authentication is shared across separate processes for at least about 120 s (M7d, n = 1).
2. A prompt was demanded by about 200 s; the window is shorter than the documented 300 s cap in this run (M7d, n = 1); the exact maximum is not established.
3. `WhenUnlockedThisDeviceOnly` denies signing on a locked Mac after a grace of 9 to under 25 s; `AfterFirstUnlockThisDeviceOnly` does not deny it at all during the lock (M8, n = 1).
4. In the lab, a separate process holding a key reference signed without Touch ID when the key had no user presence (M8).
5. Invalidating the `LAContext` made its key object unusable (M7b C4).

### 17.2 Unresolved questions
Section 15.

### 17.3 Recommended experimental plan
Section 16, in the order M9, M10, M7e, M8b, then the Android items; none destructive to the owner's pairing; none touches Telun's keys.

### 17.4 Recommendation on the current implementation
- **Staying on `AfterFirstUnlock` is acceptable for now (INFERRED, owner decision):** `WhenUnlocked` would cut background reconnect while locked (the grace period ends within about 25 s), which the product relies on; no measurement in this protocol shows `AfterFirstUnlock` to be weaker than the alternatives for the stated attacker, other than the absence of a time limit.
- **The authorization grant must not be sold as protection against a compromised process.** It limits how long a user's unlock is honoured by the peer. It needs a human cryptographic review, a binding to the handshake, and the experiments M9/M10 before it is relied on.
- **What reduces the real risk now, independently of the grant (INFERRED):** keep the signing path narrow (single signer component), keep debug entitlements out of release builds, keep the Keychain ACL and signing team under control, log and rate-limit signatures, and shorten windows for sensitive capabilities. These are proposals, not implemented, and require the owner's approval.
- Whether the grant must be **finished before** any release claim about key protection: this protocol cannot decide that; it is a risk decision for the owner and the reviewer. This protocol shows only that the hardware on the Mac does not provide a 12-hour window.

## 19. Addendum (2026-12-08, later the same day): M8b, M9, M10, M7e
The owner stopped the experimentation after these runs ("the tests are sufficient as they are"). Experiments that were not repeated or finished are marked. All OBSERVED, n = 1 per run; sources and raw output in `~/projekty/telun/debug/cases/2026-12-mac-key-auth-lab/`.

### 19.1 M8b: finer sampling of the lock grace period
Same keys and probes as M8, sampled about every 1.5 s. The last unlocked probe was at 19:23:17.96, the first locked one at 19:23:19.52. The `WhenUnlocked` key signed in the first 6 locked probes (last OK 19:23:27.39) and failed from 19:23:28.96 on. **Grace period: at least 7.9 s and under 11.0 s.** From the first locked probe on, `WhenUnlocked` had 64 errors and 6 OKs; it had 0 errors while unlocked; `AfterFirstUnlock` signed in **70 of 70 locked probes** over about 109 s (the Mac was not unlocked before the sampling ended). The M8 bound (9 s to under 25 s) and this one are consistent with a grace of roughly 9-11 s (two runs, not a proven constant).

### 19.2 M9: does authentication carry over to a different key?
Two keys X and Y (`.userPresence`, `WhenUnlockedThisDeviceOnly`) created by one process. One Touch ID given for X only; then separate new processes signed with each key (no context, 4 s kill rule). Result: **Y, which never received its own authentication, signed at +3 s, +20 s and +60 s, as X did.** OBSERVED: authentication is shared across different keys of the same user session, at least for keys created together. Not tested: keys of another app, authentication given for an unrelated system prompt, a negative control for Y without any prior authentication in the same run. A first attempt with `interactionNotAllowed` probes was **invalid** (the authenticated control key also failed, so that mode does not use the shared authentication); its output is kept but not used.
Consequence (INFERRED): threat 12 in section 14 is real: any prompt for a `.userPresence` key can open the grant key too for the length of the shared window; a grant key's Touch ID does not by itself prove the user meant to renew the grant.

### 19.3 M10: Keychain item read by another process
A generic-password item (own service name `lab.telun.m10`, `AfterFirstUnlockThisDeviceOnly`, like Telun's code) was created by a test app and read by others; probes over 4 s were killed and called BLOCKED (waiting for a dialog; the dialog itself was not seen). Test apps: ad-hoc signed with identifiers `lab.m10.a`/`lab.m10.b`, and the same two signed with the owner's Apple Development certificate (team YLZAY7AFSU). The test item was deleted and verified absent.

| Case | Reader | Result |
|---|---|---|
| Item created by ad-hoc app A | A (creator) | read OK |
| | ad-hoc app B (other identifier) | BLOCKED |
| | same-team app, other identifier | BLOCKED |
| Item created by dev-signed app A | A (creator) | read OK |
| | dev-signed B (same team, other identifier) | BLOCKED |
| | ad-hoc app | BLOCKED |

Reading (OBSERVED + INFERRED): a different application, even one signed by the same team, did not read the item silently; the Keychain ACL protects the item against other apps. **This corrects the earlier statement** that any code signed by the same certificate is trusted without a prompt (see the note in `SECRET_LIFETIME_AND_KEYCHAIN_ACCESS_AUDIT.md`). **Not tested:** code with the **same identifier and certificate** as the creator (would match the ACL requirement), the real Telun item, and macOS behaviour after "Always Allow" was clicked.

### 19.4 M7e: repeat of the authorization window (INCOMPLETE, run 1 only)
Three runs were planned (probes at +30, +90, +120, +150, +170, +190, +210, +250, +290, +330 s). A first attempt failed at once because the Mac was still locked (a `WhenUnlocked` key cannot be created on a locked Mac): no data. The second attempt was stopped by the owner during run 1:

| Probe start (after authentication) | Result |
|---|---|
| +30 s, +90 s | SIGNED |
| +120 s, +150 s, +170 s | BLOCKED |
| +190 s | SIGNED (unexplained, as +290 s in M7d; the owner may have touched a visible dialog, unconfirmed) |
| +210 s | crash of the probe program (`Fatal error`, output cut), no result |

So the window was **shorter in this run (between 90 and 120 s) than in M7d (at least 123 s)**: the length of the shared authentication window varies between runs, and two isolated SIGNED results after BLOCKED ones (+290 s in M7d, +190 s here) are unexplained. The experiment still does **not** establish a maximum or a guaranteed length; **do not rely on any value above about 90 s** and do not read the windows as a promise.

### 19.5 Updated conclusions
1. Confirmed (OBSERVED): shared authentication across processes and across keys; window about 90 s to 200 s, variable, with unexplained outliers (M7d, M7e, M9).
2. Confirmed (OBSERVED): `WhenUnlocked` stops signing roughly 8-11 s after locking; `AfterFirstUnlock` never stopped (M8, M8b).
3. Confirmed (OBSERVED): another application, even from the same team, did not read a Keychain item silently (M10).
4. The earlier recommendation stands: staying on `AfterFirstUnlock` is acceptable for now; the grant limits the duration of an unlock only, does not stop a compromised process, and its renewal prompt can be satisfied by an unrelated Touch ID (M9).
5. Remaining unknowns: exact window length, same-identifier code, other macOS versions and Macs, the Android items A4/A13. The owner decided that further repetition is not needed now.

## 18. State of this document
Documentation only; not committed. Related: `KEY_USE_LIMITATION_DESIGN.md` (sections 13, 13.1, 14 hold the raw results and were corrected where stated), `HW_IDENTITY_KEY_AUDIT.md`, `SECRET_LIFETIME_AND_KEYCHAIN_ACCESS_AUDIT.md`. The branch is `spike/hw-key-auth-window`, uncommitted.
