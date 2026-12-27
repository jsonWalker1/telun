# Production interfaces for `tls.auth` (design, draft 2)

Status: **PROPOSAL with owner decisions applied**, 2026-12-10. Types and contracts for the implementation of [wire.md](wire.md) draft 2. The Swift and Kotlin blocks are **design sketches**, not the
final signatures. Limits are **configuration** whose defaults are the P9 starting values ([P9_MEASUREMENTS.md](P9_MEASUREMENTS.md) §11), not approved production limits. Production TLS is **not authorised**:
this design is implemented only as a new core that lives beside the existing connection and does not change it (§10).
Evidence labels: **[V]** verified in the repository (checked 2026-12-10), **[D]** decided by the owner, **[P]** proposed here, **[U]** unknown / needs validation, **[OBS]** observed in a spike.

Draft 2 changes against draft 1: the module boundary is decided (§2); the signing port is non-interactive with a classified outcome (§3); the known-sources set is never persisted (§4.4); the limiter is
redesigned so that a legitimate NAT burst does not depend on prior knowledge of an address (§4.4); the document separates facts, decisions and open questions (§11).

## 1. Principles

1. **Sans-I/O core.** Frame codec, signed context, state machines, signing budget, admission and failure classification are pure logic with injected ports (clock, timers, byte stream, signer, pins, revocation). They run
   under `swift test` and on the JVM without a network and without hardware keys. Adapters are thin.
2. **Authentication is a type, enforced by a module boundary.** The application can only obtain a `SecureChannel` from the core's authenticator, and an application router can only be built from a `SecureChannel` (wire.md §10).
3. **One specification, two implementations,** checked by the same vectors.
4. **Limits are data.** Every number is a field of one configuration value; none is a literal in the logic.
5. **No secrets in diagnostics.** No type prints an exporter, a signature, a key or a leaf blob (wire.md §13).
6. **Nothing is trusted because of an address.** An address never replaces authentication of the device and never carries a privilege across a restart (§4.4).

## 2. Placement and module boundary [D]

```
core/connection/tls-auth/
  macos/Sources/TelunTlsAuth/*.swift         SwiftPM library target  "TelunTlsAuth"       (pure core + leaf-identity contracts)
  macos/Tests/TelunTlsAuthTests/*.swift      SwiftPM test target     "TelunTlsAuthTests"
  android/build.gradle.kts                   Gradle module           ":core:tls-auth"      (projectDir mapped like ":core:discovery")
  android/src/main/kotlin/dev/telun/core/tlsauth/*.kt
  android/src/test/kotlin/dev/telun/core/tlsauth/*.kt
platform/macos/transport/      macOS adapters   (Network.framework, leaf PKCS#12)   - later phases
platform/android/transport/    Android adapters (SSLSocket, in-memory KeyStore)     - later phases
```

Verified facts [V]: `core/README.md` places "do we have an authenticated session?" in `core/connection` and says platform specifics live behind small ports implemented in `platform/`; the existing Gradle module
`:core:discovery` is mapped with `project(":core:discovery").projectDir = file("../platform/android/discovery")` and is an `com.android.library` module (so a second library module follows an existing pattern, with no new plugin);
`Package.swift` has one executable target and one test target, both with `path: "."` and a computed `exclude`, so a new library target under `core/...` is excluded from them automatically (`everythingExcept`) and the manifest
header requires the lists to stay in sync with `android/app/build.gradle.kts`.

### 2.1 Visibility: what each platform really enforces [Swift: proven by a failing-compile test; Kotlin: source scan only, see §12]

| Question | Swift (separate SwiftPM target) | Kotlin (separate Gradle module) |
|---|---|---|
| Can another module construct `SecureChannel`? | No: `public final class SecureChannel` has **no public initializer**; its `init` is `internal`/`fileprivate` to `TelunTlsAuth` | No: `sealed interface SecureChannel` is public, its only implementation is `internal`; a **sealed** interface cannot be implemented outside its module |
| Can another module subclass/implement it? | No: `final`, no public init | No: sealed (and implementations `internal`) |
| Can another file of the **same** module construct it? | `fileprivate init` limits it to the authenticator's file | **Yes** (`internal` is module-wide; a `sealed` interface only needs the same package and module): enforced by a source-scan test and review |
| Can an adapter in another module reach the core's internals? | No: only `public` declarations; tests use `@testable import` | No: only `public` declarations; the tests live in the module's own `src/test` |
| What the adapters may do | implement the public **ports** (`ByteStream`, `TimerPort`, `IdentitySigner`, `PinDirectory`, `RevocationView`, `MonotonicClock`) and call `TlsAuthenticator.authenticate(...)`, which **returns** a `SecureChannel` or a failure | the same |

So an adapter hands the core an unauthenticated byte stream and receives either a `SecureChannel` or a classified failure; it never has a path that returns application bytes before `ok` ([V] by construction of the public surface, tested in §8).
Public surface of the core is deliberately small: the ports, the configuration, the result types, `TlsAuthenticator`, `SecureChannel`, `ApplicationRouter`.

No other part of the project is restructured. The app targets depend on the new modules **later** (Phase C); in Phase A nothing depends on them and the existing targets are unchanged except for the manifests that list the new module/target.

## 3. Ports [D for the signing port]

Existing facts the ports wrap [V]: public identity keys are Base64 X9.63 strings and signatures Base64 DER (`MacIdentity.publicKey/sign`; Android `TelunIdentityKey.publicKey()/sign()`); pins are read by
`identityKey(for:)` (Mac) and `peer.<id>.identityKey` (Android); `isRevocationPending(deviceId)` exists on both registries; `reconnectDelayMillis(attempt)` is the existing backoff; the Mac protocol `TelunIdentityKey` (`signature(for:) throws -> Data`)
and the Android interface `TelunIdentityKey` are different types from the core's `IdentitySigner` (no name clash across modules, but the names are close: the core uses `IdentitySigner`).

```swift
struct PinnedPeer { let deviceID: String; let identityKey: Data }               // X9.63 point, validated at the boundary
public protocol PinDirectory { func pinnedPeer(deviceID: String) -> PinnedPeer? }     // byte-exact; nil if unpinned or blocked
public protocol RevocationView { func isRevocationPending(_ deviceID: String) -> Bool } // read at EVERY decision point
public protocol MonotonicClock { func now() -> TimeInterval }                          // never wall-clock

public enum SignInteraction { case forbidden, allowed }                      // inbound-triggered and background signatures use .forbidden
public enum SignOutcome: Equatable {
    case signed(der: Data)
    case userInteractionRequired                    // USER_INTERACTION_REQUIRED: refused because the key would need the user
    case temporarilyUnavailable(TemporaryKeyReason) // key store locked/not yet available, hardware busy: may succeed later
    case permanentFailure(PermanentKeyReason)       // key missing/invalidated, signature error that will not heal
}
public protocol IdentitySigner {
    var publicKey: Data { get }                                              // X9.63
    func sign(_ message: Data, interaction: SignInteraction) -> SignOutcome  // ONE attempt, never loops, never falls back to another key
}
public protocol ByteStream: AnyObject {                                      // decrypted TLS bytes, supplied by an adapter
    func write(_ bytes: Data)
    func close()
    var onBytes: ((Data) -> Void)? { get set }
    var onClosed: (() -> Void)? { get set }                                  // EOF, close_notify, half-close, error
}
public protocol TimerPort { func schedule(after: TimeInterval, _ fire: @escaping () -> Void) -> TimerHandle }
```

```kotlin
class PinnedPeer(val deviceId: String, val identityKey: ByteArray)
interface PinDirectory { fun pinnedPeer(deviceId: String): PinnedPeer? }
interface RevocationView { fun isRevocationPending(deviceId: String): Boolean }
fun interface MonotonicClock { fun nowSeconds(): Double }   // implemented: seconds, like the Swift TimeInterval
enum class SignInteraction { FORBIDDEN, ALLOWED }
sealed interface SignOutcome {
    class Signed(val der: ByteArray) : SignOutcome
    object UserInteractionRequired : SignOutcome
    class TemporarilyUnavailable(val reason: TemporaryKeyReason) : SignOutcome
    class PermanentFailure(val reason: PermanentKeyReason) : SignOutcome
}
interface IdentitySigner { val publicKey: ByteArray; fun sign(message: ByteArray, interaction: SignInteraction): SignOutcome }
interface ByteStream { fun write(bytes: ByteArray); fun close(); var onBytes: ((ByteArray) -> Unit)?; var onClosed: (() -> Unit)? }
interface TimerPort { fun schedule(afterNanos: Long, fire: () -> Unit): TimerHandle }
```

### 3.1 Non-interactive signing [D] and what the existing identity classes do today [V]

Requirements (owner): authentication must never raise a system dialog; if the key would need the user, the request is **refused** in the non-interactive mode; no fallback to a software key; no unbounded repetition; the hardware properties of Secure Enclave and Keystore/TEE are unchanged.

| Fact [V] | Consequence |
|---|---|
| Android `AndroidKeystoreIdentityKey` has no `setUserAuthenticationRequired` / validity period (`IdentityKey.kt`) | with the **current** key, `userInteractionRequired` cannot occur; the outcome exists for the key-use policy that is frozen until SP-03 |
| Mac `SecureEnclaveIdentityKey` is a CryptoKit key stored `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` with no access-control flags (`Pairing.swift`, `IdentityKey.swift`) | same: no prompt today |
| Mac `MacIdentity.sign` returns `String?` and Android `TelunIdentityKey.sign` returns a `String`; neither classifies a failure | **required additive change** (below) |
| Mac can fall back to `SoftwareIdentityKey` when the Secure Enclave is unavailable **at creation** (existing behaviour) | the signing port adds **no** fallback of its own: `sign` uses the key that is currently loaded and never selects, creates or switches to another key |

**Implemented additive change to the production identity classes (2026-12-10, owner approval; no key, format, storage, Trust Registry or pairing change):**

| | macOS | Android |
|---|---|---|
| API | `MacIdentity.signNonInteractive(_:) -> IdentitySignOutcome`; `TelunIdentityKey.signatureNonInteractive(for:)` (default = `signature(for:)`); `SecureEnclaveIdentityKey.signNonInteractively(key:data:)` | `TelunIdentityKey.signNonInteractive(data): IdentitySignOutcome` (default method); `IdentitySigning.classify/sign` |
| How a prompt is excluded | the Secure Enclave key is re-opened **for that one call** with an `LAContext` whose `interactionNotAllowed` is true; the stored reference, the access policy and the key are untouched | Android Keystore never shows a dialog by itself: a key that needs the user throws, which is the refusal (`UserNotAuthenticatedException`) |
| No fallback, no loop | one attempt per call, no retry, no second key; without a loaded key the outcome is derived from `MacIdentity.status` only and nothing is created, replaced or written | one attempt per call; no other key |
| Existing `sign` | unchanged | unchanged |

**Error mapping and its evidence (this replaces the earlier proposal, which was wrong in one row):**

| Platform error | Outcome | Evidence |
|---|---|---|
| macOS LocalAuthentication `-1004` (`LAError.notInteractive`) from a Secure Enclave key that requires user presence, non-interactive context | `userInteractionRequired` | **OBSERVED** on this Mac (macOS 27.0.1): the call returned at once, no dialog (lab `2026-12-nonint-sign`; the repository test `testRealSecureEnclaveKeyThatNeedsTheUserIsRefusedWithoutAPrompt` repeats it on every Mac with a Secure Enclave) |
| macOS `NSOSStatus -25308` (`errSecInteractionNotAllowed`, "unable to sign digest") from a Secure Enclave key while the Mac was locked | `temporarilyUnavailable(keyStoreLocked)` | **OBSERVED** (lab M8, key policy WhenUnlocked, 7 probes). **The earlier draft mapped this code to `userInteractionRequired`: that was wrong**, the observation shows a locked key store, which clears by itself |
| macOS identity-policy key (`AfterFirstUnlock`, no user presence) with the non-interactive context | signs normally | **OBSERVED** (lab and test `testRealSecureEnclaveIdentityPolicyKeyIsNotAffectedByTheNonInteractiveContext`) |
| macOS `MacIdentity.status` `.unavailable` / `.lost` / `.unreadable` / `.conflict` without a loaded key | temporary(`notYetAvailable`) / permanent(`keyMissing`) / permanent(`keyInvalidated`) ×2 | automated test with a scripted Keychain; the states are the existing ones |
| other LocalAuthentication codes (`-2` and the rest) | `userInteractionRequired` | **not observed**, mapped by policy (any LocalAuthentication error means the key wants the user) |
| `IdentityKeyError.malformed` / `.enclaveRefused`, `CryptoKitError` key-size errors | permanent / temporary / permanent | **not observed**, mapped by policy |
| Android `UserNotAuthenticatedException` | `userInteractionRequired` | **OBSERVED** on a Samsung S23 Ultra with an authentication-window key (key-window spike, `KEY_USE_LIMITATION_DESIGN.md` §12); the identity key in production has no such window, so it does not occur today |
| Android `KeyPermanentlyInvalidatedException`, `InvalidKeyException`, `UnrecoverableKeyException`, `NullPointerException` (missing alias) | permanent | **not observed** (documented API behaviour), JVM tests with simulated exception objects only |
| Android `ProviderException`, `KeyStoreException`, `SignatureException`, any unknown error; macOS unknown errors | `temporarilyUnavailable(hardwareBusy)` | **policy**: an unknown error is temporary because the planner bounds it by the key-failure cap (a misclassified permanent error costs a few attempts, never an endless loop) |

What the tests prove, per label: **real hardware (this Mac)** rows are automated tests that use the Secure Enclave of the Mac that runs them and are skipped on a Mac without one; **simulated** rows build error objects of the observed shape and prove only the classification; the Android JVM tests cannot touch Keystore, so they prove the classification and the call discipline and **not** the behaviour of Keystore. The remaining Android and macOS states need the hardware procedure in [hardware-tests/non-interactive-signing.md](hardware-tests/non-interactive-signing.md).

## 4. Core types

### 4.1 Frames and context

`TlsAuthCodec` decodes and encodes the four frames of wire.md §3 strictly (cap `preAuthFrameCap`), returns surplus bytes instead of swallowing them (F6), and `TlsAuthContext.bytes(...)` builds the signed context of wire.md §5 with
the `version` field; both are checked against `protocol/test-vectors/tls13/tls-auth-v3.json` (copied at build time, not forked).

### 4.2 TLS facts

`TlsFacts { exporter (32 B, fail closed if missing/short/all-zero), ownLeafPublicKey, peerLeafPublicKey (exactly one peer certificate), remote: RemoteAddress }`, supplied by the adapter once per connection.

### 4.3 State machines (pure)

`AcceptorMachine` and `DialerMachine` implement `handle(event) -> [action]`.

Events: `tlsReady(TlsFacts)`, `bytes`, `signature(SignOutcome)`, `timer(kind)`, `peerClosed`, `revocationChanged(deviceID)`.
Actions: `send(bytes)`, `requestSignature(context, interaction: .forbidden)`, `startTimer`, `closeSilently(reason, deadlineFromAccept)` (acceptor), `close(TlsAuthFailure)` (dialer), `authenticated(peer, leftoverBytes)`.

The machines query the injected environment (own id and identity key, `PinDirectory`, `RevocationView`, `SigningBudget`, clock) synchronously at every decision point, including re-reads before each signature and before `ok` (wire.md §9a).

| Side | State | Event → action |
|---|---|---|
| Acceptor | `awaitHello` | valid `hello` → checks (own id; pinned dialer; no pending revocation; `SigningBudget.reserve`; key usable) → `requestSignature(.forbidden)`; any failed check, wrong first frame, oversize, EOF, `helloTimeout` → `closeSilently` (a failure after `reserve` leaves the permit **charged**, §4.4) |
| Acceptor | `awaitSignature` | `signed` → re-check pin and revocation → `send(auth_acceptor)`; `userInteractionRequired` / `temporarilyUnavailable` / `permanentFailure` → `closeSilently` with the matching reason (no retry of the signature) |
| Acceptor | `awaitDialer` | `auth_dialer` verified against the pin → re-check → `send(ok)`, **settle the permit as authenticated**, `markAuthenticated(address)`, `authenticated` ; anything else → `closeSilently` |
| Dialer | `start` | `tlsReady` → `send(hello)` |
| Dialer | `awaitAcceptor` | `auth_acceptor` verified against the pin of the **intended** id; invalid or no pin → `close` and **never** `requestSignature` |
| Dialer | `awaitSignature` | `signed` → re-check pin and revocation → `send(auth_dialer)`; other outcomes → `close(keyFailure)` |
| Dialer | `awaitOk` | `ok` → `authenticated` (bytes after `ok` in the same read are `leftoverBytes`); EOF or half-close first → `close` |

### 4.4 Limiter and admission [D, redesigned]

**Problem [OBS, P9 §10]:** a per-source limit of 5 refuses a legitimate burst of 8 dials from one address (two devices behind one NAT); 8 passes with no margin. The P9 design avoided the problem for **known** sources, but "known"
was an in-memory address privilege, and it must not become the way a legitimate device gets through after a restart.

**Rules [D]:** the known-sources set is **never persisted**; it is empty after every restart; an address becomes known only after a successful `tls.auth`; the state is temporary; an address never replaces device authentication and
never carries an unlimited privilege.

**Design [P]: charge on signature, release on success.** The cost the limiter protects is the hardware signature and the handshake. Therefore:

1. `SigningBudget.reserve(address)` **charges** one unit to the source key and to the global pool when the acceptor decides to sign, and returns a `SigningPermit`.
2. When the same connection completes `ok`, `permit.settle(authenticated: true)` **releases** the charge and marks the address known (runtime only).
3. In every other outcome (peer never answers, forged or invalid signature, closed early) `settle(false)` leaves the charge in place until the window expires.

Consequence: successful handshakes do not consume the budget, so a legitimate burst of sequential dials passes from the **first** attempt after a restart without any prior knowledge of the address, while an attacker who cannot
authenticate (he does not hold a pinned identity key) only ever accumulates charges. The privilege is therefore **earned by a cryptographic success, per connection**, not granted for an address or for a claimed identity.

| Limit (configuration, P9 defaults, unapproved) | Unknown source | Known source (successful `tls.auth` in this run, TTL 10 min) |
|---|---|---|
| Charged signatures per source per window (10 s) | 5 | 10 |
| Source key | IPv4 full address; IPv6 **/64 prefix** | full address |
| Pre-TLS admission, new connections per window | 20 | **40 [P: finite, 2×; the owner did not specify a value for known sources; not measured]** |
| Pending (unresolved) connections per source | 8 | 8 |
| Pending connections, total | 64 | 64 |
| Global charged signatures per window | 20, of which at most 10 may be used by unknown sources | the reserved 10 are usable **only** by known sources |
| `helloTimeout` / `handshakeTimeout` / silent-close deadline | 2 s / 5 s / 300 ms | same |
| Consecutive signer failures before the planner stops (§5) | 5 | 5 |

**Behaviour in the cases the owner asked for (each is a unit test with a fake clock, §8):**

| Case | Behaviour |
|---|---|
| Shared IPv4 or IPv6 address (NAT, a /64 shared by a whole LAN) | one source key for all devices behind it. Sequential legitimate dials succeed and release their charges, so up to the measured burst of 8 (and beyond) pass. **Concurrent** unresolved attempts from one unknown source above 5 are deferred (transient refusal, the dialer retries by backoff). **Residual:** an attacker behind the **same** address can fill that address's charged budget and delay the legitimate device for the window; the global reserved slice does not help against this because the per-source cap still applies; accepted and documented, fallback is another transport (BLE) |
| After a server restart | the known set is empty. The first legitimate dials are admitted as an unknown source and succeed (they release their charges); the address becomes known after the first success. No state is read from disk |
| IP change | the new address starts unknown, the old address ages out by TTL; a reassigned address inherits at most the finite known limits for at most 10 minutes. No identity is attached to an address |
| Legitimate and attacking connections at once, different addresses | the attacker's charges stay on his key (5 per window, /64 for IPv6) and in the unknown share of the global pool (10); known sources keep the reserved 10; the total number of pending connections is capped at 64 and per source at 8 |
| Legitimate and attacking connections, same address | see the shared-address residual above |
| An unauthenticated client claims a known identity in `hello` | gains nothing: the claim only decides whether a signature is attempted, the charge stays until `ok`, and the privilege requires a completed `tls.auth` |
| Global budget exhausted | refusal is silent (wire.md §6); known sources still have the reserved slice; legitimate peers retry by backoff |

**Contracts:** `SigningBudget.reserve(address) -> SigningPermit?`, `SigningPermit.settle(authenticated:)` (idempotent, a permit that is dropped without settling counts as failed), `KnownSources` (in memory, TTL, `markAuthenticated`, `isKnown`, **no
persistence API**), `ListenerAdmission.admit(address) -> AdmissionDecision` (`admit(ticket)` or `refuseBeforeTLS(reason)`; the ticket's `release()` ends the pending accounting, so the limiter owns the pending counts; used by the adapter **before** TLS). `SigningBudget` and `ListenerAdmission` share one `SourceKey` function so they cannot disagree.

**Status [U]:** the charge-and-release rule was **not** measured in P9 (P9 validated the known-source reserve and the burst numbers). It is a design change made for the owner's requirement and is validated only by unit tests with a fake
clock until backlog TLS-27 repeats the P9 scenarios on the production code. The 40 per window for known sources is an assumption of this design.

### 4.5 `SecureChannel` and the router

`SecureChannel { peerDeviceID, peerIdentityKey, send(Data), setReceiver(handler), close(reason) }` (the receiver first gets the leftover bytes). It is created only inside `TlsAuthenticator` on the success path (§2.1).
`ApplicationRouter` has exactly one initializer, `init(channel: SecureChannel)`, and dispatches received payloads to registered handlers; there is no API that feeds it bytes from a pre-authentication stream.
The app's real router will embed or wrap it in a later phase; Phase A contains only this minimal router so that the rule is testable.

## 5. Failure classes, key failures and reconnect

```swift
public enum TlsAuthFailure: Equatable {
    case transient(TransientReason)          // network, acceptorClosedSilently, acceptorBudget, keyTemporarilyUnavailable
    case endpointRefused(EndpointRef)        // wrong signature or no pin match at an address: block that address:port only
    case keyNeedsUserInteraction             // USER_INTERACTION_REQUIRED: do not retry until the key state changes
    case keyFailed(PermanentKeyReason)       // permanentFailure from the signer
    case permanent(PermanentReason)          // noPin, forgotten, revocationPending (local facts only)
}
public enum ReconnectDecision: Equatable { case retry(after: TimeInterval), stop, tryOtherEndpoint, waitForKeyStateChange }
public protocol ReconnectPlanner {
    func next(after: TlsAuthFailure, attempt: Int) -> ReconnectDecision
    func authenticated(peer: String)         // resets the backoff ONLY here, never on TCP connect
    func keyStateChanged()                   // unlock, reload, user action: re-arms keyNeedsUserInteraction / exhausted key failures
}
```

Key block state (implemented 2026-12-10): the planner remembers `keyNeedsUserInteraction` (wait), a permanent key failure and the consecutive-failure cap (stop); **late results of attempts that were already in flight do not resume retries**, key failures are not counted while blocked, failures that are not about the key (network) are unaffected, and `keyStateChanged()` / `authenticated(peer:)` are idempotent, so duplicate unlock notifications re-arm exactly once. Rules: a bad signature never creates a permanent state (F1); backoff `min(2^n, 30) s` as today, **plus jitter**; `userInteractionRequired` → `waitForKeyStateChange` (nothing to retry); `temporarilyUnavailable` is retried by the backoff but
after `maxConsecutiveKeyFailures` (default 5) in a row the planner returns `stop` until `keyStateChanged()` (no infinite signing requests); `permanentFailure` → `keyFailed`, no retry; the signer is called **once per handshake** and the
machine never re-requests a signature; no fallback to another key at any layer.

## 6. Adapters (later phases; contracts only here)

macOS (`platform/macos/transport`): `NWListener`/`NWConnection`, TLS 1.3 min = max, tickets off, verify block accepting the throw-away certificate, leaf PKCS#12 in memory, exporter by `sec_protocol_metadata_create_secret`,
admission by cancelling the unstarted connection. Android (`platform/android/transport`): `SSLServerSocket`/`SSLSocket`, trust-all manager for the throw-away certificate, in-memory `KeyStore`, exporter by `SSLSockets.exportKeyingMaterial`,
admission by closing the accepted socket before `startHandshake`, timers by a scheduled executor (never a sleeping thread). An adapter implements `ByteStream` and the facts, calls `TlsAuthenticator.authenticate`, and contains no protocol decision.
The adapters are **not** implemented in Phase A.

## 7. Forget and lifecycle

`TlsConnectionRegistry` per platform tracks handshakes in progress and open sessions per peer; `forget` calls `abort(peer)` (handshakes get `revocationChanged`, sessions are closed); the machines also read `isRevocationPending` at every
decision point, so a forget between two checks cannot produce a signature or an `ok` (F7). Phase A implements the machine-level behaviour; the registry and the hook into `TrustLifecycle`/`DeviceForget` belong to Phase C.

## 8. Test plan (tests are written first)

| Area | Tests (Phase A) |
|---|---|
| Context and codec | every case of `protocol/test-vectors/tls13/tls-auth-v3.json`; oversize, truncated, unknown type, surplus bytes returned, fuzz without crash or unbounded allocation |
| Machines | every transition of §4.3; wrong order; application bytes before `ok`; pipelined bytes; half-close before `ok`; forged, replayed, wrong-id signatures; the dialer never requests a signature after a failed verification; acceptor refusals identical in output |
| Revocation / Forget | pending revocation at `hello`, between check and signature (TOCTOU), before `ok`; `revocationChanged` during the handshake |
| Signer outcomes | `userInteractionRequired`, `temporarilyUnavailable`, `permanentFailure` on both sides; exactly one `sign` call per handshake; no second request |
| Failure classes / planner | bad signature at endpoint A then real acceptor at B connects; permanent only from local facts; backoff reset only after `ok`; jitter bounds; consecutive key failures → `stop` → `keyStateChanged` re-arms; `userInteractionRequired` → `waitForKeyStateChange` |
| Limiter | fake clock: charge-and-release; NAT burst of 8 from an unknown source at a restart state passes; concurrent unresolved above the cap deferred; attacker never releases; global exhaustion; reserved slice only for known; pending caps (total and per source); IPv6 /64 key for unknown, full address for known; known TTL; no persistence API exists; claimed identity grants nothing; timeouts (hello, handshake, silent-close deadline) |
| Boundary | `SecureChannel` cannot be constructed outside its file/module: a **failing-compile** check in Swift (done) and a source-scan test in both languages (Kotlin has **no** failing-compile check); no handler runs before `ok` |
| Not in Phase A | adapters, hardware keys, network, production reconnect, the non-interactive identity methods (§3.1) |

## 9. Phasing

| Phase | Content | Touches the shipped app? |
|---|---|---|
| A | new Gradle module and SwiftPM target; core types, machines, limiter, failure classes, boundary; tests; **no production dependency** | only the manifests that list the new module/target |
| B | additive non-interactive signing in the identity classes (needs approval), leaf factories, adapters, hardware harness | identity classes (additive), no behaviour change |
| C | integration behind a flag via the transport seam (milestone M2), forget hooks, planner | yes, flagged |
| D | revalidation of limits (TLS-27), later milestones of [migration.md](migration.md) | |

## 10. Scope fence for Phase A [D]

Phase A does **not**: change the production transport; switch any production connection to TLS; change QR pairing; change the Trust Registry; change or regenerate identity keys; implement production TLS adapters; remove the current
encryption; change Durable Forget beyond the contracts the machines read (`RevocationView`). It is not committed without a separate evaluation and the owner's agreement.

**Exception approved by the owner on 2026-12-10:** the additive non-interactive signing methods of `MacIdentity` and `TelunIdentityKey` (section 3.1). It changes no key, no key format, no storage, no access policy beyond the non-interactive call, no Trust Registry and no pairing. Everything else of the fence stands.

## 11. Facts, decisions and open questions

**Verified facts [V]:** the module layout and manifests of §2; no key requires user authentication today (§3.1); existing names and encodings (§3); `core/README.md` rules; `core/connection/README.md` lists the current engine as living in `Pairing.swift` and `PairingCoordinator.kt`.

**Decisions [D] (owner, 2026-12-10):** structure `core/connection/tls-auth`, `platform/*/transport`; separate Gradle module and SwiftPM target; non-interactive signing with classified outcomes and no software fallback; no persistence of known sources or addresses; known state only after
a successful `tls.auth`; P9 values as default **configuration**; phase A fence of §10.

**Design proposals [P]:** charge-and-release limiter; finite known-source admission limit; `maxConsecutiveKeyFailures`; planner shape; the mapping of platform errors (§3.1).

**Conflicts and discrepancies found in the repository (not fixed here):**

1. `core/connection/README.md` states "the handshake and wire format are frozen; changes go through [protocol]". `tls.auth` is a new transport beside the frozen handshake; the README and the protocol documents need an owner-approved update before any integration (Phase C), not in Phase A.
2. Existing unidentified-socket timeouts are Mac 8 s and Android 30 s (`core/connection/README.md`), while wire.md specifies `hello` 2 s and handshake 5 s for the new path. They coexist because the new path is separate; they must be reconciled at integration.
3. `Package.swift` and `android/app/build.gradle.kts` list domain directories "in sync"; the new module/target is **not** a domain directory of the app targets, so those lists do not change, but `android/settings.gradle.kts` and `Package.swift` gain one entry each.
4. The names `TelunIdentityKey` (Mac protocol, Android interface) and the core's `IdentitySigner` are distinct on purpose; the adapter in Phase B maps one to the other.

**Open questions:** (1) validation of the error mapping in §3.1 on hardware; (2) is 40 per window the right finite limit for known sources, and does charge-and-release hold under real load (TLS-27); (3) deviceId self-certifying (wire.md §5, F8); (4) logging policy and a debug-build scan test; (5) monotonic clock source per platform;
(6) IPv6 on the Android listener (TLS-23); (7) when the key-use policy (SP-03) is unfrozen; (8) update of `core/connection/README.md` and the protocol documents (discrepancy 1).

## 12. Status of the implementation (2026-12-10)

Labels used below: **implemented** (code exists), **automated** (an automated test passes), **hardware** (observed on real hardware, say which), **proposed** (design only), **unmeasured**, **open risk**.

| Item | Status |
|---|---|
| Core: configuration, ports, addresses, frame codec, signed context, `KnownSources` / `SigningBudget` / `SigningPermit` / `ListenerAdmission`, failure classes, planner, acceptor and dialer machines, driver, `SecureChannel`, minimal `ApplicationRouter` | implemented; automated (Swift 112 tests, Kotlin 110 tests, 0 failures) |
| Module boundary | Swift target `TelunTlsAuth`, Gradle module `:core:tls-auth`; Swift: compiler refusal proven by a failing-compile test on the built module (automated); Kotlin: sealed interface + private implementation + source scans (automated), **no compiler-enforced boundary inside the module** (open risk) |
| Charge-and-release | implemented; automated with a fake clock and parallel callers (section 13); **unmeasured** under load, real timing, NAT or IPv6 in the field (TLS-27) |
| Limit values (P9 defaults, known-source admission 40) | configuration; the 40 is an **unmeasured working assumption**, not approved |
| Non-interactive signing in `MacIdentity` / `TelunIdentityKey` | implemented; automated (macOS 11 tests, of which 4 use the real Secure Enclave; Android 7 JVM tests); hardware: macOS `-1004` and `-25308` observed, Android `UserNotAuthenticatedException` observed in a spike; other mappings **not observed**, procedure in `hardware-tests/non-interactive-signing.md` |
| Adapters, leaf factories, `TlsConnectionRegistry`, integration, production listener/dialer | **not implemented** (out of scope, §10) |
| Production transport, QR pairing, Trust Registry, identity keys and storage | unchanged |

Manifest changes outside the new directories: `Package.swift` (one library target and one test target), `android/settings.gradle.kts` (one include and one `projectDir`), `.gitignore` (`core/**/build/`).
Deviations of the implementation from the sketches: Kotlin clock and timers use seconds (`nowSeconds`, `afterSeconds`); the limiter owns the pending counts through `AdmissionTicket`; the machines, codec, context and verifier are `internal`; ids are 1 to 128 printable ASCII bytes (an open value of wire.md §5, fixed here as a proposal).

Boundary enforcement in detail: Swift: `final` class, `fileprivate` initializer, separate target; a test compiles Swift snippets against the built module and requires the compiler to refuse `SecureChannel.init` ("inaccessible") and a subclass ("final"); if its control program does not compile the test is skipped, not passed.
Kotlin: other modules cannot implement the sealed interface; inside the module a file of the same package could, so the rule rests on scan tests and review. **Possible tightening, not done:** declare `SecureChannel` as an `abstract class` with a private constructor and the implementation as a nested class, which makes a second subclass a compile error inside the module too; the factory would still be reachable from the module, so the scan test stays. A further step (moving the authenticator into its own module) was judged a larger restructuring than this phase warrants.

## 13. Audit of charge-and-release and the TLS-27 revalidation scenarios

Audit of the eight points (tests `LimiterAuditTests` / `LimiterAuditTest`, fake clock, parallel callers):

| Point | Finding |
|---|---|
| 1. Charge taken atomically before the signature | the machine reserves under the budget's lock and only then emits `requestSignature`; test: at the moment the signer is asked the charge exists |
| 2. Parallel handshakes cannot get past the limit | 400 racing reservations from one unknown source grant exactly 5; 200 racing sources grant exactly 10 (the unknown share of the global budget); 2000 racing reserve+settle leave no leak |
| 3. Released exactly once | `settle` is idempotent, first call wins; a double settle never releases another permit's charge; a charge that expired is not released again by a late success |
| 4. Failed, interrupted or duplicate handshakes do not damage the budget | timeout, EOF, revocation and a refusing signer all keep the charge and never mark the address known; an abandoned machine (dropped without any event) keeps its charge until the window expires |
| 5. Exceptions and early termination | every termination path inside the machine settles as failed; **a permit that is never settled counts as failed** (a design rule, tested) |
| 6. Success is not unlimited pre-authentication signing | an authenticated source can have at most `knownPerSource` (10) unresolved signatures per window (tested through the machine) |
| 7. Reserved capacity is not obtainable by claiming an identity | 14 unknown addresses with a valid pinned `hello` obtain exactly 10 signature requests: only the general share (G − R) |
| 8. Same-address attacker | **open risk, documented and tested as a known limitation**: an attacker behind the legitimate peer's address can use up its per-source allowance and the peer is refused until the window passes |

What these tests **prove**: the accounting rules of the pure limiter and the machines, including parallel callers within one process, with a fake clock. What they **do not prove**: behaviour under real network load or real timing, other schedulers and memory models than the two test runs, NAT in the field, IPv6 /64 on real networks, the effect of the pre-TLS admission on real connection handling, energy, or that 10 / 5 / 20 / 40 are the right numbers.

TLS-27 scenarios (to repeat on the production implementation, on a Samsung S23 Ultra and a Mac, later on a second Android vendor and API 31/32): (1) cost of a hardware signature and a throw-away leaf; (2) unbudgeted flood versus defended flood, CPU and signatures actually produced; (3) two flooding sources against a real known peer, with and without the reserved slice;
(4) charge-and-release: burst of 8 sequential dials from an unknown source right after a restart, expected 8 of 8 (P9 measured 8 of 8 only for the earlier design); (5) the same burst while an attacker holds the per-source allowance from the same address (expected refusal, the documented risk); (6) concurrent legitimate dials above the per-source cap, expected deferral and success on retry;
(7) IPv6: three attacker addresses in the peer's /64, expected the peer succeeds because a known source is keyed by its full address; (8) 300 idle pre-authentication connections, expected cap and timeout instead of 68 KB each held forever; (9) a restart during a flood: the known set is empty, the legitimate peer competes in the unknown share (documented); (10) known-source admission 40 per window: measure whether a legitimate reconnect storm ever reaches it.

## 14. Open items

Adapters and leaf factories; validation of the unobserved error mappings on hardware; a compiler-level boundary in Kotlin (optional tightening above); the update of `core/connection/README.md` and the protocol documents when the migration begins; wire-level negative frame vectors (TLS-16); deviceId self-certifying (wire.md §5); logging policy; monotonic clock source per platform; IPv6 on the Android listener (TLS-23).

## 15. Phase B: adapters and leaf factories (plan, 2026-12-10, before the code)

Scope (owner): per platform a **throw-away TLS leaf identity factory** (key, certificate, in-memory container) and the **TLS adapter pieces** the core needs: TLS 1.3-only configuration with tickets and resumption off, the "accept any certificate" verify policy of wire.md §2,
extraction of `TlsFacts` (exporter, both leaf public keys, remote endpoint) and a `ByteStream` over the TLS connection. **Out of scope:** a production listener or dialer (accept loop, admission wiring, connect and retry), switching the transport, wiring the complete `tls.auth` into the transport, QR pairing, the Trust Registry, long-term identity storage, resumption/0-RTT, BLE, video, KVM. Nothing is committed in this phase.

**Discrepancy recorded (not rewritten above):** §2 places adapters in `platform/macos/transport`, but `Package.swift` lists that directory in `platformSources`, i.e. it is **compiled into the shipping app target**; unused new code there would change the production binary. The decision below deviates from §2 for that reason and must be confirmed.

| Decision | Choice made (a proposal; alternatives) |
|---|---|
| Location | new directories `platform/macos/tls-transport` (SwiftPM target `TelunTlsTransport`, tests `TelunTlsTransportTests`) and `platform/android/tls-transport` (Gradle module `:core:tls-transport`, package `dev.telun.core.tlstransport`). Alternatives: put the code in the existing `platform/macos/transport` (rejected: changes the app binary), or inside the `TelunTlsAuth` target (rejected: it must stay free of Network and Security, enforced by a test) |
| Android `minSdk` | the new module has `minSdk` 31 (the owner confirmed 31; the exporter API is 31). The app has 26 today and does **not** depend on it; raising the app's `minSdk` is a Phase C decision |
| Leaf certificate | self-signed, ECDSA P-256 / SHA-256, random 8-byte positive serial, random subject `CN=telun-tls-` plus 8 random hex characters, `notBefore` = now − 1 day, `notAfter` = now + 30 days, no extensions, one certificate, **no authority**. Validity and subject are proposals; the verify policy ignores them, so they carry no security meaning |
| macOS container | PKCS#12 built in memory (MAC HMAC-SHA256, key in a PBES2 shrouded bag: PBKDF2-HMAC-SHA256 + AES-256-CBC), imported with `SecPKCS12Import` and `kSecImportToMemoryOnly`; the password is random per leaf and never logged; no `SecIdentityCreate` or other private SPI |
| Android container | in-memory `KeyStore` of type PKCS12 and a `KeyManagerFactory`; the key pair comes from the default `EC` provider, never from `AndroidKeyStore` |
| Verify policy | the platform accepts any certificate; the adapter requires after the handshake exactly one peer certificate with a P-256 key, TLS 1.3, no early data (macOS: read-only API), otherwise it returns a typed error and the caller closes |
| ALPN / port | none: D22 is open |
| Long-term identity | the factories take **no** identity or signer argument: a leaf cannot be derived from or signed by the device identity (tested) |

Evidence plan: macOS tests run real Security and Network.framework on this Mac (leaf identity import, keychain item counts before and after, TLS 1.3 mutual handshake over loopback in test code, exporter equality, facts). Android: JVM tests for the factory and for a JDK TLS handshake with the produced certificates; tests on a real device with the real Conscrypt and `AndroidKeyStore` alias listing are written as `androidTest` and were NOT RUN when this plan was written and passed on a phone later the same day (15.2). Anything not observed stays labelled.

### 15.1 Phase B results (2026-12-10, not committed)

Labels: **implemented**, **automated** (a test passes), **hardware** (observed on real hardware, which), **unobserved**, **NOT RUN**.

| Item | Status |
|---|---|
| macOS leaf identity factory (`TlsLeafIdentityFactory`): P-256 software key, hand-built self-signed certificate, PKCS#12 built in memory (MAC + shrouded key), `SecPKCS12Import` with `kSecImportToMemoryOnly`, no private SPI | implemented; **automated on this Mac (macOS 27.0.1)**: identity imported, certificate public key proved to be the private key's by a signature, P-256 and fields checked by Security.framework **and** an independent parser (`/usr/bin/openssl`), every identity different, no keychain write (item counts of key, certificate, identity and password classes in the legacy and data-protection keychains before and after, with a **negative control** that adds an item and sees the count change), wrong PKCS#12 password refused, failure injections (generation, signing, rejected certificate, import status, import without identity, memory-only unavailable) |
| macOS adapter pieces: `TlsTransportParameters` (TLS 1.3 only, tickets and resumption off, accept-any verify policy, peer authentication required), `NetworkTlsFacts`, `NWByteStream`, `SystemMonotonicClock`, `DispatchTimerPort` | implemented; **automated with real Network.framework over loopback (listener and dialer exist in test code only)**: mutual TLS 1.3 completes with certificates nobody trusts, exporters equal on both ends and different per connection, peer leaf keys cross-match, TLS 1.2-only client refused, a dialer without a certificate cannot use the connection, byte stream both ways, close reported once, receiver replacement inside a callback loses no byte |
| Adapter contract test (test code only): the Phase A core driven through these facts and streams over real loopback TLS | automated: genuine pair authenticates and exchanges application bytes, an impostor is closed silently. **Not** production wiring |
| Android leaf identity factory, `TlsContextFactory`, `SslFacts`, `SslSocketByteStream`, `PlatformTls`, `ExecutorTimerPort` (module `:core:tls-transport`, `minSdk` 31) | implemented; **automated on a host JVM (22 tests)** with the JDK TLS provider: certificate content, key pair, in-memory PKCS#12 key store, distinct identities, no use of the platform key store in the sources, failure injections, mutual TLS 1.3 loopback, TLS 1.2 client refused, facts, byte stream |
| Android on a real phone (real Conscrypt, real `AndroidKeyStore` alias listing, real exporter equality, `setUseSessionTickets`, contract test, non-interactive identity signing) | **hardware (2026-12-10, Samsung SM-S918B, Android 17 (API 37), security patch 2026-11-05, Wi-Fi ADB)**: 8/8 passed, 0 skipped; details in 15.2 |
| Tickets and resumption off | set on both platforms; **unobserved**: no packet capture was made, the platform behaviour on the Android server side and on macOS is not verified here (S9 of migration.md) |
| 0-RTT | macOS: no setter exists in the public SDK; the adapter fails closed if `sec_protocol_metadata_get_early_data_accepted` is true (automated: false in the tests). Android: the adapter never sends before authentication; early data on the Conscrypt server is **unobserved** |

**Findings that the design did not contain:**

1. **`kSecImportToMemoryOnly` exists only from macOS 15**, while `Package.swift` sets macOS 13 as the deployment target. Without the flag `SecPKCS12Import` adds the key to the default keychain, so there is **no fallback**: the factory returns `memoryOnlyImportUnavailable` before it generates a key (tested). TLS pairs therefore cannot work on macOS 13 and 14 with this design. **Open decision (owner):** raise the deployment target for the TLS path to macOS 15, accept that older Macs stay on the current protocol, or choose another container mechanism (a temporary keychain file, rejected earlier as deprecated; the private `SecIdentityCreate`, rejected as primary).
2. **Location discrepancy:** `platform/macos/transport` is part of the shipping app target (`platformSources`), so the adapters live in `platform/macos/tls-transport` instead (section 15). The Android module is `platform/android/tls-transport` with `minSdk` 31; the app (`minSdk` 26) does not depend on it.
3. The leaf certificate is a **proposal** (validity 30 days from now − 1 day, random subject and serial, no extensions): it has no security meaning because the verify policy ignores it, but a leaf that outlives its `notAfter` in a long-running process is a Phase C concern (rotation).
4. On Android a **blocking reader thread per connection** is used by `SslSocketByteStream`; the threading model is an integration decision.

Where the throw-away keys live and for how long: the private key exists in the process only, from `create`/`make` until the identity object and the connections that use it are released. On macOS the key was imported with `kSecImportToMemoryOnly` and is held by Security.framework in this process (no keychain item; it is a software key). On Android it is a `PrivateKey` of the default provider held by an in-memory PKCS#12 `KeyStore` and the `KeyManager`s. There is no code that serialises or writes it, and no logging in either adapter (a source scan test on each platform). Keys are not zeroised on release (the platforms do not expose it): the protection is process memory only.

What remains for Phase C: the listener and dialer lifecycle (accept loop with `ListenerAdmission`, connect and retry with the planner), leaf rotation, the macOS minimum-OS decision and the Android `minSdk` change for the app, the threading model, the hook of `TlsConnectionRegistry` to forget, running the device test and a packet capture for tickets/early data, and wiring the identity ports to `MacIdentity.signNonInteractive` and `TelunIdentityKey.signNonInteractive`.

### 15.2 Phase B closure (2026-12-10, not committed)

**D-M1 (owner, 2026-12-13): the whole app now requires macOS 15** (V1 removed, no fallback); the rest of this section describes the earlier split and is kept as history. **Decision D-B1 (owner, 2026-12-10): the TLS transport requires macOS 15 or later.** Reason: `kSecImportToMemoryOnly` exists from macOS 15; without it `SecPKCS12Import` writes the key to the default keychain, so there is no safe fallback. On macOS 13 and 14 the TLS transport is **unavailable**: the leaf factory returns `memoryOnlyImportUnavailable` before a key is generated (automated test), and the caller must refuse the connection. There is no automatic fallback to the previous transport; whether and how an older Mac talks to a peer at all is a Phase C product decision, never a silent downgrade.

*Application minimum versus TLS minimum.* The app's deployment target stays macOS 13 (`Package.swift` `platforms: [.macOS(.v13)]`); it is **not** raised. Proposed enforcement, for Phase C to implement:
1. Build time: `platforms` is package-wide in SwiftPM, so the TLS minimum is expressed with `@available(macOS 15.0, *)` on the public entry points of `TelunTlsTransport` (the factory and `TlsTransportParameters`). Any caller built for macOS 13 then fails to compile unless it is inside `if #available(macOS 15, *)`. Today only the import call carries the check; moving it to the entry points is a small change deliberately left for Phase C, because the target has no caller yet.
2. Run time: the integration code asks one question, `TlsTransportAvailability.isAvailable` (true from macOS 15), before it creates a listener or dialer. Unavailable means: no TLS listener, no TLS dial, one typed reason surfaced to the owner-facing state, and the existing transport is used **only** where the protocol design already allows it, not as a fallback for a failed TLS attempt.
3. Android is the same rule with `minSdk` 31 for the TLS path: the app (`minSdk` 26) must check `Build.VERSION.SDK_INT >= 31` at run time before touching the module.
Tested today: the refusal on macOS < 15 is covered by an injected availability flag only; **no macOS 13/14 machine was available**, so the real behaviour there is unobserved.

**Structure confirmed:** `platform/macos/tls-transport` and `platform/android/tls-transport`. Neither is referenced by an app target (`rg` over the repository: only `Package.swift` and `android/settings.gradle.kts` name them; `TelunMac` and `:app` have no dependency). `git diff` over `macos/`, `android/app/`, `platform/macos/transport`, `core/connection` is empty.

**Android hardware validation: PASSED, 8/8, 0 skipped (2026-12-10, Samsung SM-S918B, Android 17 (API 37), security patch 2026-11-05, Wi-Fi ADB).** The earlier "no device" in this session was the sandbox blocking LAN/mDNS discovery, not an absent phone. Observed on the real Conscrypt and AndroidKeyStore: TLS 1.3 mutual handshake with certificates nobody trusts; equal exporter on both ends and a different one per connection; a TLS 1.2-only client refused; the leaf key is not an AndroidKeyStore key and creating leaves adds no alias; the Phase A core authenticates over the adapter and an impostor is refused; the production identity class signs non-interactively on the real Keystore without a new alias, an authentication-bound key is classified as user-interaction-required, a missing alias as permanent failure. The test APK was removed afterwards (no `tlstransport` package on the phone); Telun (`dev.telun.android`) was not touched. Still unobserved: tickets, resumption, early data; other phones and OS versions.

### 15.3 Phase B audit (static unless stated)

| Check | Result | Evidence kind |
|---|---|---|
| No persistent write of temporary TLS keys | macOS: keychain item counts unchanged around real imports, with a negative control. Android: sources have no store/file/preferences use; the Keystore alias list was unchanged on the phone (hardware) | macOS automated; Android hardware plus static |
| No logging of sensitive material | no logging call in either adapter (source scan tests) | static (+ scan tests); runtime logs not captured |
| No private SPI | no `SecIdentityCreate`, `dlsym`, private symbol in the macOS sources | static |
| Long-term identity keys unchanged | the factories take no identity or signer; no diff in identity files | static (diff) |
| QR pairing, Trust Registry unchanged | no diff | static (diff) |
| App has no dependency on the new modules | see 15.2 | static |
| No implicit downgrade | the factory refuses on unavailable platforms; no code path chooses another transport | static + automated refusal test (injected) |
| No TLS listener/dialer in production | listener/dialer exist in test code only | static |

Static checks are not claims about runtime security: a source scan does not prove that Network.framework or Conscrypt never log or cache something internally.

**Known limitations:** (a) the platforms do not guarantee zeroing of a throw-away private key on release; protection is process memory only; (b) Android JVM tests use the JDK provider and a test double for the exporter and ticket calls; they do not replace the Conscrypt test, which has run once, on one phone (Android 17); (c) switching tickets and resumption off is a configuration, **not** an observation: it is verified only by capturing the traffic (no NewSessionTicket after the handshake, no resumed handshake, no early data), which has not been done.

### 15.4 Phase C proposal (not implemented)

Entry conditions: D-B1 recorded (above); the Android device run (passed 8/8, see 15.2); the macOS leaf factory and adapters stay as tested; app `minSdk` decision (raise to 31, or load the module only on API 31+).
Scope, in order:
1. **Availability gate and error surface** (15.2 items 1-3) before any socket.
2. **Listener (acceptor)**: NWListener / SSLServerSocket with `ListenerAdmission` and limits before the handshake finishes and before any signing; one `SigningBudget`; `tls.auth` is the first and only thing read; **no application byte is readable or writable until `Authenticated`** (the channel hands the stream over only then; test with a hostile peer that sends application data first).
3. **Dialer** with the Phase A planner for retry; acceptor-first order exactly as the wire spec.
4. **Leaf rotation**: one leaf per listener start and per N hours or connections, never shared between roles; overlap rule for connections in flight.
5. **Durable Forget**: closing live TLS sessions and refusing pinned-key removal races; hook to the existing forget path.
6. **`signNonInteractive` wiring** as the `IdentitySigner` on both platforms; outcomes mapped to the Phase A planner (user-needed, temporary, permanent).
7. **Ticket and early-data evidence**: packet capture on loopback and LAN for both roles (no NewSessionTicket, no resumption, no early data accepted), recorded as hardware evidence.
8. **Tests**: both directions (Mac dials phone, phone dials Mac) and both roles per device, on real devices; impostor, wrong pin, replay of another connection's `tls.auth`, cut connection at each stage, locked store, revoked peer; Android on API 31+ phones and the Mac on macOS 15+; the app on macOS 13/14 proves the TLS path is absent and the old path unchanged.
Out of Phase C: production switch-over default, QR changes, Trust Registry changes, BLE, resumption/0-RTT.

## 16. Phase C plan (2026-12-11, revision 2, plan only)

Phase C integrates TLS into the **control connection** after Phase B (`e1cf4fc`). The plan, with every item labelled APPROVED / PROVISIONAL / OPEN / UNVERIFIED / BLOCKING, is [phase-c-plan.md](phase-c-plan.md): port 42459 (PROVISIONAL), discovery TXT `tls=<port>`, per-device state machine (rules R1-R4: `TLS_ANNOUNCED` informational, `TLS_REQUIRED` only after a successful `tls.auth`, no time-based transition) and its remaining open questions, the `features.update` announcement (also in `docs/protocol.md`, marked not implemented), leaf rotation, the real retry scheduler, the verification strategy for API 26-30 and macOS 13/14, milestones C1-C11 and the open questions. Nothing in sections 1-15 changes; no production code was edited for this plan. **Update 2026-12-11:** the Android floor became API 31 (D-P1); the Android availability gate described for C1 is removed and the Android API 26-30 verification is moot: see [phase-c-plan.md](phase-c-plan.md) section 16. D35 (end of v1) stays OPEN and removing v1 is not part of Phase C.
