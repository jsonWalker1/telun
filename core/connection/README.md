# Connection

**Answers:** do I currently have an authenticated, encrypted session with this device?

**Owns:** one session per peer device and everything inside it — transport ownership, framing
(newline JSON, 64 KiB frame limit), the pairing/auth handshake (ephemeral ECDH, SAS code,
confirmation proof, identity signature over the transcript), the session key and AES-GCM envelope,
replay protection, heartbeat, handshake timeouts, the per-session **outbox**, auxiliary secure
channels (video/input), and the peer's capability facts.
**Does not own:** the trust decision (asks [trust](../trust/README.md)), signing keys (asks
[identity](../identity/README.md)), which device to dial ([presence](../presence/README.md)),
payload meaning (features), routing (app).

## Code today
| | Where |
|---|---|
| Session, handshake, heartbeat, listener/dial | `Session` + `configure/accept/dial/receive` in `Pairing.swift`; `Session` + `handle/receive` in `PairingCoordinator.kt` |
| Session bookkeeping | `PeerSessionManager` in `DeviceCore.*` (pending sockets, one session per `deviceId`, lower-id tie-break) |
| Outbox (Android) | `SessionWriter` in `DeviceCore.kt` |
| Crypto | `ProtocolCrypto.swift`, `Crypto` object in `PairingCoordinator.kt` |
| Framing helpers | `decodeProtocolMessage` / `readProtocolLine` in `Reliability.*` |
| Auxiliary channels | `ChannelSecurity.*`, `ChannelLifecycle.*`, `TCPChannelSupport.swift` (`platform/macos/transport`), `TCP*Transport.*`, `VideoTransport.*`, `VideoChannelController.swift`, `VideoChannelManager.kt` |

## Invariants
- One session per `deviceId`; a connected session always wins over a new one; a simultaneous dial
  keeps the connection initiated by the lower id on both sides. Failure of one session never
  touches another.
- Each session owns its outbox: a peer that stops reading can only block its own queue (P0 #1).
- Heartbeat every 10 s; a session is closed after 30 s without traffic (once the peer is known to
  answer heartbeats). Unidentified sockets time out (Mac 8 s, Android 30 s from creation).
- The **production** handshake and wire format are frozen; changes go through [protocol](../../protocol/README.md). They stay in force until an owner-approved
  migration replaces them: a TLS 1.3 authentication core is being built **beside** the production connection (see "TLS authentication core" below) and is not wired to any transport.
  "Frozen" describes the code that ships today, not the direction: the target architecture is in `docs/architecture/security/tls13/` (status PROPOSAL).

## TLS authentication core (in development, not integrated)
| | |
|---|---|
| Where | [`tls-auth/`](tls-auth): Swift target `TelunTlsAuth` (`tls-auth/macos`), Gradle module `:core:tls-auth` (`tls-auth/android`) |
| What | a pure, I/O-free core for the `tls.auth` handshake of `docs/architecture/security/tls13/wire.md`: frame codec, signed context, acceptor and dialer state machines, signing budget and admission limiter, failure classes and reconnect planner, `SecureChannel` and a minimal router |
| Status | **implemented and automated-tested** (Swift 112 tests, Kotlin 110 tests, fake clock, no network, no hardware keys). **Not used by the app**: nothing depends on it, the production connection above is unchanged |
| Not built | TLS adapters (Network.framework, `SSLSocket`), leaf-certificate factories, integration, migration of paired devices, BLE, video and input channels |
| Design and evidence | `docs/architecture/security/tls13/interfaces.md` (what is implemented, what the tests prove and do not prove), `P9_MEASUREMENTS.md` (limits are measured **starting values**, not approved policy), `HISTORY.md` |
| Identity | the core asks a port for signatures. The additive non-interactive signing of `MacIdentity` and `TelunIdentityKey` exists (`signNonInteractive`), used by nothing in production |

## Known limitations
- The engine still lives inside the coordinators; extraction is planned behind golden wire tests.
- Replay protection (`messageId` window) is applied per handler, not by the envelope.
- Android writes outside the fan-out still happen on the caller's thread.

## Tests
`ProtocolCryptoIntegrationTests.swift` / `ProtocolCryptoIntegrationTest.kt`, `ChannelSecurity*`,
`ChannelLifecycle*`, `TCPInputTransport*`, `TCPVideoTransport*`, `ReliabilityTests.swift` /
`ReliabilityTest.kt`, `MultiDeviceCore*` (sessions, duplicates, tie-break, isolation),
`SessionWriterIsolationTest.kt` (blocked peer vs healthy peer over real sockets).

Related: [messaging](../messaging/README.md) · [lifecycle](../lifecycle/README.md) · [protocol](../../protocol/README.md)
