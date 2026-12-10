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
  android/src/main/kotlin/dev/bridgey/core/tlsauth/*.kt
  android/src/test/kotlin/dev/bridgey/core/tlsauth/*.kt
platform/macos/transport/      macOS adapters   (Network.framework, leaf PKCS#12)   - later phases
platform/android/transport/    Android adapters (SSLSocket, in-memory KeyStore)     - later phases
```

Verified facts [V]: `core/README.md` places "do we have an authenticated session?" in `core/connection` and says platform specifics live behind small ports implemented in `platform/`; the existing Gradle module
`:core:discovery` is mapped with `project(":core:discovery").projectDir = file("../platform/android/discovery")` and is an `com.android.library` module (so a second library module follows an existing pattern, with no new plugin);
`Package.swift` has one executable target and one test target, both with `path: "."` and a computed `exclude`, so a new library target under `core/...` is excluded from them automatically (`everythingExcept`) and the manifest
header requires the lists to stay in sync with `android/app/build.gradle.kts`.

### 2.1 Visibility: what each platform really enforces [V from language rules, to be proven by a failing-compile test in Phase A]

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
fun interface MonotonicClock { fun nowNanos(): Long }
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

**Required additive change to the production identity classes (NOT made in Phase A, needs the owner's approval because it touches the identity classes):**

| | Mac `MacIdentity` | Android `TelunIdentityKey` implementations |
|---|---|---|
| New method | `signNonInteractive(_ data: Data) -> IdentitySignOutcome` | `signNonInteractive(data: ByteArray): IdentitySignOutcome` |
| Mapping [P, to be validated on hardware] | key not loaded or Keychain not yet available (`isAvailable == false`, `reloadIfUnavailable`) → `temporarilyUnavailable`; a thrown error that names user interaction (`LAError.interactionNotAllowed`, `errSecInteractionNotAllowed` with the device locked [U: ambiguous], `errSecAuthFailed`) → `userInteractionRequired`; missing/invalid key → `permanentFailure` | `UserNotAuthenticatedException` → `userInteractionRequired`; `KeyPermanentlyInvalidatedException`, `UnrecoverableKeyException`, `InvalidKeyException` → `permanentFailure`; `ProviderException` / `KeyStoreException` / `SignatureException` while the Keystore is busy → `temporarilyUnavailable` |
| Guarantee | the existing `sign` is untouched; the new method calls the same signing primitive once, never retries, never prompts, never selects another key | same |

The mapping tables above are a proposal: the exact error codes must be validated against the lab protocol (`MAC_KEY_AUTH_LAB_PROTOCOL.md`, where `interactionNotAllowed` probes were found invalid) before the change is made.

## 4. Core types

### 4.1 Frames and context

`TlsAuthCodec` decodes and encodes the four frames of wire.md §3 strictly (cap `preAuthFrameCap`), returns surplus bytes instead of swallowing them (F6), and `TlsAuthContext.bytes(...)` builds the signed context of wire.md §5 with
the `version` field; both are checked against `vectors/tls-auth-v2.json` (copied at build time, not forked).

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
persistence API**), `ListenerAdmission.decide(address, pending: PendingCounts) -> AdmissionDecision` (used by the adapter **before** TLS). `SigningBudget` and `ListenerAdmission` share one `SourceKey` function so they cannot disagree.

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

Rules: a bad signature never creates a permanent state (F1); backoff `min(2^n, 30) s` as today, **plus jitter**; `userInteractionRequired` → `waitForKeyStateChange` (nothing to retry); `temporarilyUnavailable` is retried by the backoff but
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
| Context and codec | every case of `vectors/tls-auth-v2.json`; oversize, truncated, unknown type, surplus bytes returned, fuzz without crash or unbounded allocation |
| Machines | every transition of §4.3; wrong order; application bytes before `ok`; pipelined bytes; half-close before `ok`; forged, replayed, wrong-id signatures; the dialer never requests a signature after a failed verification; acceptor refusals identical in output |
| Revocation / Forget | pending revocation at `hello`, between check and signature (TOCTOU), before `ok`; `revocationChanged` during the handshake |
| Signer outcomes | `userInteractionRequired`, `temporarilyUnavailable`, `permanentFailure` on both sides; exactly one `sign` call per handshake; no second request |
| Failure classes / planner | bad signature at endpoint A then real acceptor at B connects; permanent only from local facts; backoff reset only after `ok`; jitter bounds; consecutive key failures → `stop` → `keyStateChanged` re-arms; `userInteractionRequired` → `waitForKeyStateChange` |
| Limiter | fake clock: charge-and-release; NAT burst of 8 from an unknown source at a restart state passes; concurrent unresolved above the cap deferred; attacker never releases; global exhaustion; reserved slice only for known; pending caps (total and per source); IPv6 /64 key for unknown, full address for known; known TTL; no persistence API exists; claimed identity grants nothing; timeouts (hello, handshake, silent-close deadline) |
| Boundary | `SecureChannel` cannot be constructed outside its file/module: a **failing-compile** check in each language and a source-scan test; no handler runs before `ok` |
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
