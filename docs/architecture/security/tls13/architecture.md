# Architecture

Status: PROPOSAL. Decision IDs (D01…) refer to [decisions.md](decisions.md).

## 1. Target layering

```
Telun application protocol          messages, routing, ACK, cancellation, features, heartbeat
 (shared, transport-neutral)         FeatureRouter.kt, PeerDelivery.swift, Pairing.swift receive()
        │  SecureChannel interface (§3)
 ┌──────┴────────────────┐   ┌────────────────────────────┐
 │ TCP adapter           │   │ BLE adapter                │
 │ TLS 1.3, mutual auth  │   │ Noise handshake + transport │
 │ control/video/input   │   │ over GATT (BleWire framing) │
 └──────┬────────────────┘   └──────────────┬─────────────┘
        └───────────── Trust layer ─────────┘
           pins, identity, forget, QR pairing (MacTrustRegistry, MacIdentity, DeviceCore ConfirmGate,
           AndroidKeystoreIdentityKey, PairingCoordinator.forget/resetIdentity)
```

APPROVED direction (D14): one application protocol over separate secured transports. The adapters
differ only in how a peer is authenticated and how bytes are protected. The trust layer is shared.

## 2. Current state (verified, [V])

| Concern | macOS | Android |
|---|---|---|
| Listener | `PairingCoordinator.startListener`: `NWListener(using: .tcp, on: 42_458)` | `PairingCoordinator.start`: `ServerSocket(port)` |
| Dial | `PairingCoordinator.dial`: `NWConnection(host:port:using: .tcp)` | `PairingCoordinator.handle(socket, initiatedLocally…)` |
| Roles | both sides listen and dial; the lower deviceId dials (`ReconnectPlanner`, `DeviceCore.swift`/`.kt`); `PeerDialsFallback` adds one dial after a grace | same |
| Session | `PairingCoordinator.Session` | `PairingCoordinator.Session`, `SessionWriter` |
| Handshake (v1) | `pairing.offer/answer/confirm` in `receive(_:in:)`, `authTranscript`, `verifySignature`, `confirm`, `completeIfConfirmed`; gate `HandshakeGate.swift`; `ConfirmGate`/`PairingAgreement` in `DeviceCore.swift` | same kinds in `PairingCoordinator.kt`; `HandshakeGate.kt`; `DeviceCore.kt` |
| Payload protection | `ProtocolCrypto.swift` `encrypt/decrypt` (AES-GCM, `pairingKey`, random nonce, no AAD) | `PairingCoordinator.kt` `encrypt/decrypt` |
| Framing | JSON line + `\n`, 64 KiB cap (`Reliability.swift`) | `Reliability.kt` |
| Liveness | `heartbeat.ping/pong`; `heartbeatExpired(timeout: 30)` | `HEARTBEAT_INTERVAL_MILLIS = 10_000`, `heartbeatExpired` |
| Secondary channels | `ChannelSecurity.swift`, `TCPInputTransport.swift`, `TCPVideoTransport.swift`, `VideoChannelController.swift` | `ChannelSecurity.kt`, `TcpInputTransport.kt`, `TcpVideoTransport.kt`, `VideoChannelManager.kt` |
| BLE | `BleTransport.swift` (`BleWire`), `BleCentral.swift`, `BleControlPlane.swift` | `BleTransport.kt`, `BlePeripheral.kt` |
| Path changes | `NWPathMonitor` in `PairingCoordinator` | `registerDefaultNetworkCallback` (`onAvailable`/`onLost`) |

## 3. Transport adapter contract (PROPOSED, D32)

The application layer must stop reading `Session.pairingKey` and must stop calling `encrypt/decrypt`. It
sees only:

```
SecureChannel
  peerDeviceId        authenticated, never taken from discovery or an unauthenticated field
  peerIdentityKey     the pinned P-256 key that authenticated this channel
  purpose             control | input | video | ble
  channelId           for input/video: the id negotiated on the control channel
  send(bytes), receive() -> bytes, close(reason)
  bindingValue        optional, transport-specific (§6)
```

A channel is delivered to the application only after authentication succeeded. A failure before that
point closes the transport and delivers nothing (§9). This inverts today's structure, where a
`Session` exists and carries unauthenticated state (`peers.addPending`) while handshake kinds
are processed by the same `receive` as feature messages.

Prerequisite: `Pairing.swift` (about 6.8k lines) and `PairingCoordinator.kt` (about 5.6k lines) mix
transport, handshake, routing and feature code. Extracting the adapter is milestone M2 in
[migration.md](migration.md) and is the same work as backlog UP-2/UP-3 (explicit session state
machine, message router). TLS must not be wired into the monoliths before that extraction (D32).

## 4. TCP adapter: TLS 1.3

### 4.1 Configuration (PROPOSED unless marked)

| Setting | Value | Evidence |
|---|---|---|
| Protocol | TLS 1.3 only (min = max) | APPROVED D01. Mac: `sec_protocol_options_set_min_tls_protocol_version` [V, macOS 10.15+]; Android: platform Conscrypt TLS 1.3 from API 29 [D] |
| Mutual authentication | server requires a client certificate; both ends verify | APPROVED D05. Mac: `sec_protocol_options_set_peer_authentication_required` [V]; Android: `SSLServerSocket.setNeedClientAuth(true)` [D] |
| Peer verification | verify block / `X509ExtendedTrustManager` that accepts a well-formed certificate and never consults the system trust store; **authentication is the identity proof of [identity-model.md](identity-model.md) §5 (I-B) or §6 (I-C), not the certificate chain** | PROPOSED D17. Mac: `sec_protocol_options_set_verify_block` [V] |
| 0-RTT / early data | never accepted, never sent; verified by test, not assumed (§4.1a) | APPROVED D06; verification requirements PROPOSED D33. The macOS public options in the SDK headers have no early-data switch [V]; the absence of a switch is **not** evidence that early data is off [U, S9] |
| Session tickets / resumption | disabled; verified by test (§4.1a) | PROPOSED D33. Mac: `sec_protocol_options_set_tls_tickets_enabled`, `…_resumption_enabled` [V declarations; header wording "Enable or disable TLS session ticket support" does not say whether this governs server issuance, [U, S9]]; Android: `SSLSockets.setUseSessionTickets` [V, API 29], server-side `SSLSessionContext` behaviour [U, S9]. Rationale: a resumed TLS 1.3 handshake is PSK-authenticated and would bypass the per-session identity proof; cost: every secondary connection pays a full handshake (P1/P3) |
| ALPN | `telun/2` or a dedicated port | OPEN D22. Mac: `sec_protocol_options_add_tls_application_protocol` [V] |
| Certificate | per-launch in-memory leaf; carries no identity under I-B | PROPOSED D17, see [identity-model.md](identity-model.md) |
| Cipher suites | the platform's TLS 1.3 defaults | PROPOSED; no custom suite list |
| Rekey | TLS 1.3 KeyUpdate by the platform; Mac exposes `sec_protocol_options_set_key_update_block` [V] | OPEN: whether sessions are bounded in duration instead |
| Port | existing 42458 stays v1; TLS gets a new fixed port | OPEN D22 |

### 4.1a Verifiable early-data and ticket requirements (review R5)

Principle: no platform API is trusted to behave as its name suggests. Each requirement below has a test that
fails if the behaviour is absent; "the API exists" is never accepted as evidence.

| ID | Requirement | Platform | How it is verified (tools) | Evidence today |
|---|---|---|---|---|
| E1 | The Telun TLS **server** issues no NewSessionTicket | macOS `NWListener`, Android `SSLServerSocket` | `openssl s_client -tls1_3 -sess_out f` against each server; success = no "Post-Handshake New Session Ticket" and an empty session file | [U, S9] |
| E2 | A saved session cannot be resumed | both servers | `openssl s_client -sess_in f` (from a server with tickets deliberately on, as a control); success = a full handshake ("New", not "Reused") and the verify path runs | [U, S9] |
| E3 | The server never accepts early data | both servers | `openssl s_client -early_data data -sess_in f` against a **control build with tickets on**; success = early data rejected or unusable because no ticket exists. Together with E1 this shows no ticket can ever exist | [U, S9] |
| E4 | The Telun **client** never sends `early_data` or `pre_shared_key` | macOS `NWConnection`, Android `SSLSocket` | packet capture (`tcpdump` + Wireshark) of the ClientHello (plaintext in TLS 1.3) toward an OpenSSL server; success = neither extension present on a second connection to the same peer | [U, S9] |
| E5 | No application byte is accepted or emitted before the peer is authenticated | both | negative test: a raw client sends application bytes immediately after the handshake; success = connection closed, zero bytes returned | [P], test T2/T13 |
| E6 | The server never sends application data first (no 0.5-RTT data to a not-yet-authenticated client) | both | capture: after the server's Finished the first application bytes on the wire come from the dialer; under I-B the acceptor's `tls.auth` follows the dialer's | [P], by design of identity-model.md §5 |
| E7 | A TLS alert or reset after the handshake is treated as "not accepted", never as a trusted "forgotten" signal | both | unit test of the close-reason mapping; the diagnostic reason is local only | [P] |

Defence in depth that does not depend on E1–E4: under I-B every session needs a `tls.auth` signature over a
live-session exporter, so replayed early data cannot authenticate anything; E5/E6 hold on the application side
regardless of the TLS library. The prohibition in D06 (APPROVED) is therefore enforced by two independent
mechanisms; the platform-API one is unproven until S9.

### 4.2 Application framing on TLS

TLS gives a byte stream; it does not give message boundaries or idempotence. PROPOSED (D15): the control
channel keeps newline-delimited JSON and the 64 KiB frame cap, so the router and every feature handler
stay untouched. Inside TLS the envelope drops the fields that existed only for the custom crypto
(`nonce`, `ciphertext`; `PairingMessage` on the Mac, `Message` on Android) and carries the payload as a
JSON object. `kind`, `sessionId`, `messageId` remain. `messageId` stays as correlation and idempotence
for application commands; its role as the only replay defence (`acceptMessageID`, set of 256) ends,
because TLS records are ordered and authenticated per connection. Replay across connections is
prevented by connection-unique keys; application commands that must not repeat (`files.offer`,
`calls.*`) keep their own ids.

The plaintext control kinds listed in the removed record-layer analysis (git history, see docs/removed-material.md) §3.1 (`heartbeat.*`,
`pairing.cancel`, `files.accept/rejected/cancel…`, `clipboard.ack`, `ping.ack`, `calls.rejected`) stop
being forgeable (finding F5) because everything is inside TLS.

### 4.3 Secondary connections (video, input)

Today: `video.offer/accept` and `input.offer/accept` on the control channel, a second TCP socket on an
ephemeral port, `ChannelSecurity.perform{Initiator,Acceptor}Handshake`, AES-GCM per frame, binary frame
`[len][ver][type][streamId][seq][ts][nonce][ct‖tag]` (`docs/protocol.md` "Video / Input dedicated
channels").

PROPOSED (D20):
1. Keep separate TCP connections (head-of-line blocking between control, video and input is a real
   concern; there is no evidence yet that one multiplexed stream is acceptable, see §10).
2. Each secondary connection is its own TLS 1.3 connection with the same mutual authentication as the
   control channel. No weaker or different trust path.
3. Binding to the control session: the acceptor issues a random `channelToken` (32 bytes) in
   `*.accept` over the already authenticated control channel. The dialer presents it as the first
   bytes inside TLS. The acceptor checks that the token, the `channelId`, the purpose and the
   authenticated peer identity all match its record of the negotiated channel. A token is single-use.
   This needs no TLS exporter. If the exporter spike succeeds (D19), the same value may be derived
   from the control connection's exporter instead of a random token; that is an optimisation, not a
   requirement.
4. The binary frame header loses `nonce` and the 16-byte tag; `type`, `streamId`, `sequence` and the
   timestamp stay because they carry application semantics (keyframe request, drop policy). They are now
   inside authenticated records, which closes finding F6.
5. Lifecycle (`ChannelLifecycle.swift`, `VideoChannelManager`) is unchanged: `sessionReset` still tears
   the channels down.

## 5. Heartbeat, reconnect, roaming

TLS has no keepalive and does not detect a half-open path. The application heartbeat stays
(`heartbeat.ping/pong`, Mac `heartbeatExpired` 30 s, Android interval 10 s) and is now authenticated.
Reconnect logic is transport-independent and stays: `ReconnectPlanner`, `reconnectDelay`,
`PeerDialsFallback`, endpoint refresh, `NWPathMonitor` and `registerDefaultNetworkCallback`. A TLS
connection cannot survive an IP change, so roaming means close, reconnect and a full handshake (tickets
are disabled, §4.1). Consequence: reconnect latency after a Wi-Fi change rises by one TLS handshake
compared with today's two-message v1 handshake; whether that is acceptable is a measurement (§10), not an
assumption. No MPTCP, no QUIC (D10, not chosen).

## 6. TLS exporter and channel binding

Exporter API: macOS `sec_protocol_metadata_create_secret` and `…_with_context` [V]; Android
`SSLSockets.exportKeyingMaterial(SSLSocket, label, context, length)` since API 31 [V]. Equal output for the
same label and context on both platforms is [U] and is spike S3 (third implementation: OpenSSL `-keymatexport`).

Policy: the earlier position "the exporter is not a prerequisite for deploying TLS" **no longer holds for the
primary identity path**. Option I-B ([identity-model.md](identity-model.md) §5), the only option that does not weaken
today's per-session proof (identity-model.md §3), depends on it, and so does the bootstrap check code. Two
statements cannot both be true for the primary path: "no weakening of existing authentication" and "exporter not
required". The owner chooses (D19, OPEN). If S3 fails, I-C applies with a bounded weakening the owner must
accept, or the affected pairs stay on v1. Secondary connections never need the exporter (§4.3).

## 7. BLE adapter: Noise (revision 2, review R2)

GATT stays the physical transport with the existing framing `[u32 length][type][payload]` (`BleWire.frame`,
`maxFrame` 16 KiB, handshake frames capped at 2 KiB `maxHandshakeFrame`) and the service `8f700001-…` [V].
Replaced: `ble.offer/answer/confirm` and the sealed frames (`ChannelSecurity.seal/open`,
`deriveChannelKey(…,"ble",…)`). Native Swift and Kotlin implementations with shared vectors are preferred
over Rust FFI (D08, APPROVED); the implementation source is OPEN (D09).

### 7.1 Admission and the early-rejection property

Today the phone rejects an offer naming an unpinned deviceId **before any key work**
(`BleTransport.kt` `respond`: `trustedKey(remoteId) ?: throw BleHandshakeException("not_trusted")`) [V]. That gate is
spoofable (the deviceId travels in clear, SV2-F7) but cheap. Noise XX alone loses it (message 1 carries only an
ephemeral key) and makes the phone perform Keystore signing for any anonymous radio peer (review R2).

Proposal [P]: **`Noise_XXpsk0_25519_<cipher>_SHA256`** with a per-pair 32-byte admission key as the `psk`.
The Noise specification defines the `psk` token and the `psk0` modifier, which puts `psk` first in message 1
(`psk, e, …`), calls `MixKeyAndHash(psk)`, and follows every `e` with `MixKey(e.public_key)` (`security-knowledge/protocols/noise.md` §9.2–9.4 [V]). The
payload of message 1 is encrypted once `k` is set (spec text at "encrypting it if `k` is non-empty" [V]), so even an empty payload carries an
AEAD tag that depends on `psk` and on the initiator's ephemeral key [D: standard Noise behaviour; to be confirmed by S6 vectors].

| Step | Phone (responder, GATT peripheral) | Mac (initiator, GATT central) |
|---|---|---|
| 1 | | message 1: `psk, e` + AEAD tag |
| 2 | for each paired Mac's admission key (a small, bounded number), recompute the tag with HKDF only; **no DH, no signature, no Keystore access**. No match → close. This is the preserved early rejection, now keyed by a secret instead of a spoofable deviceId. | |
| 3 | message 2: `e, ee, s, es` | verifies message 2's tag: a rogue peripheral without the key cannot produce it; the Mac reveals nothing before this |
| 4 | | message 3: `s, se` + payload `{deviceId, identityKey, signature}` (identity signature over `h`) |
| 5 | verifies the pin and the signature (ECDSA verify only). Only now does it sign. | |
| 6 | first transport message: `{deviceId, identityKey, signature}` signed over the **final** `h` (Noise §11.2) | verifies against the pin; the link is then usable |

Properties [P, to be reviewed]:
- **Admission cannot be spoofed by an attacker without the key.** Sniffing does not reveal the key; a replayed message 1 passes only the cheap tag
  check, the attacker cannot complete message 3 (no ephemeral private key and no identity), and the cost to the phone is bounded to
  HKDF plus two X25519 operations, with no Keystore signing.
- **No identity disclosure to anonymous peers**: identities travel only inside encrypted payloads, and the responder's identity only after the initiator was verified.
  The cleartext `deviceId` of `ble.offer` (SV2-F7) disappears from the wire.
- **Forward secrecy** from the ephemerals; compromise of the admission key alone yields only the ability to cause the cheap work above, never an identity.
- Replay of a whole handshake fails: fresh ephemerals per link, prologue binds `linkId`.

The statics `s` are per-link X25519 keys (no long-term X25519 key to store or rotate). The prologue is `"telun-ble-noise-v1" ‖ linkId`; how `linkId` reaches both ends before the first message is a specification
gap to close in M1. A decryption failure is fatal to the link (no resynchronisation).

### 7.2 Admission key lifecycle [P]

- Generated by the **phone** (the responder that must check it), 32 random bytes per paired Mac, delivered to the Mac inside the **authenticated TLS control channel**
  (a message such as `ble.admission.update`), rotated on each delivery; the phone accepts the previous key for a grace period so a Mac that missed a rotation still connects
  (the p3 proposal's rule; the proposal is in the git history, see docs/removed-material.md).
- Stored with at least the protection of the pin store; whether it is wrapped by Secure Enclave / Keystore is OPEN (D38). Android's `SharedPreferences` is not an encrypted store [V:
  `AndroidTrustRegistry` uses plain `SharedPreferences`].
- Deleted by forget and by QR repair `.replaced` ([migration.md](migration.md) §3.1 rows 9, 10); part of the per-device state of [migration.md](migration.md) §5.
- Consequence: a pair that has never had a TLS session cannot use BLE (there is no key). Pairing is over Wi-Fi/QR, so a fresh pair obtains the key during its verification connection
  ([pairing.md](pairing.md) §3.2 step 7). BLE admission thus depends on TLS being up at least once.
- `psk` modifiers must be supported by whatever Noise implementation is chosen (D09); interoperability including `psk0` is [S6].

### 7.3 What this does not solve

Link-layer slot exhaustion by rotating addresses (SV2-F8, the p3 admission proposal in the git history) happens before any Noise message. The two-tier admission of the p3
proposal (a provisional slot evictable at once, a slot reserved for connections that passed the admission tag) is
**still required** for M10; with `XXpsk0` the "tag valid" test of that proposal is the message-1 check above, so no second ticket
mechanism is needed. It also keeps the existing connection limits (`connection_limit`, `minEvictAgeMs` in `BlePeripheral.kt` [V]).

### 7.4 Scope correction to T0

`PeerDelivery.bleKindsMacToPhone` / `bleKindsPhoneToMac` allow much more than media: notification post/remove/action/dismiss,
clipboard, battery, telemetry, find, phone/SMS (`phone.request`, `sms.send`, `phone.page`, `sms.sent`), calls
(`calls.request/started/confirmation_required/rejected`) and `features.link` [V]. Comments on `BleWire.macAcceptedMessageKinds` ("media only") and
`Pairing.swift` are stale. Public statements about what Bluetooth carries must come from `PeerDelivery`. Narrowing the set is D30 (OPEN).

## 8. What disappears after migration (only after the criteria in migration.md §8)

`ProtocolCrypto.swift` and the `encrypt/decrypt/pairingMaterial/confirmationProof` functions in
`PairingCoordinator.kt`; `HandshakeGate`; `pairing.offer/answer/confirm` for reconnect;
`ChannelSecurity` (TCP use); the AES-GCM fields of the envelope; `RecordLayerV2` (its TCP role; BLE
adopts Noise instead). Must stay: identity keys, pins, `ConfirmGate`-style pin decisions, QR pairing
(re-based, see [pairing.md](pairing.md)), heartbeat, reconnect, routing, features, authorization.
Nothing is deleted until every responsibility in the T0 replacement matrix is accounted for.

## 9. Error handling and failure behaviour (PROPOSED)

- Any failure before the peer is authenticated (TLS alert, certificate/pin mismatch, bad Noise message,
  bad signature, timeout) closes the connection. No application bytes are read, no error detail is sent
  to the peer, and no fallback to a weaker protocol is attempted (see [migration.md](migration.md) §3).
- The local diagnostics record a stable reason (`LinkReason`, `LinkDiagnostics`) without secrets.
- A pinned-key mismatch marks the device blocked exactly as `ConfirmGate.decide` → `.blocked` does today
  (`blockedDeviceIDs`); the pin changes only through a QR pairing session with a local Accept.
- Handshake timeout reuses `HANDSHAKE_TIMEOUT_MILLIS` (Android, 30 s) and `scheduleConnectionTimeout`
  (Mac); the value is not re-decided here.
- Connection limits for unauthenticated sockets (QR §7.3, `admitIncoming`) apply to the TLS listener too;
  a TLS handshake is more expensive than a v1 `pairing.offer`, so the limits must be re-measured (§10).

## 10. Performance validation plan (hardware; no numbers are assumed)

Every item below is measured on real devices and recorded with device, OS build, Telun build, network
and repetition count. Acceptance thresholds are set by the owner after the first measurements (D28);
this document states none.

| Test | What is measured | Compared with |
|---|---|---|
| P1 Initial TLS handshake | time from `connect` to authenticated channel, Mac→phone and phone→Mac, Wi-Fi 5 GHz and 2.4 GHz | today's v1 `pairing.offer` → `markConnected` (`diagnostics` `connect`/`session` events) |
| P2 Noise BLE handshake | time from central connect to first sealed frame, three messages over GATT at the measured ~14 KB/s | today's `ble.offer/answer/confirm` |
| P3 First video frame | `video.offer` → first keyframe displayed, with a fresh TLS connection | today's `ChannelSecurity` handshake path |
| P4 Video throughput | sustained bitrate and CPU on Mac and phone at the configured bitrates | AES-GCM per frame today |
| P5 KVM input latency | event capture on Mac → injection on phone, p50/p95/p99, with video running | today's input channel |
| P6 Wi-Fi roaming | access-point change and IP change: time to re-established control, then to video | today's reconnect (`RetryShadow`, `LinkDiagnostics`) |
| P7 Reconnect | sleep/wake, app restart, listener restart, phone Doze | today's reconnect and `PeerDialsFallback` |
| P8 Simultaneous channels | control + video + input together; head-of-line effects of heartbeat and ACK under video load | single-channel results |
| P9 Handshake load | N concurrent unauthenticated TLS connections on the Mac listener, CPU and listener recovery | `admitIncoming` limits today |
| P10 Battery | phone drain with BLE Noise links idle and active | current BLE link (not defined here; a baseline must be taken first) |

Hardware named in the repository: Samsung Galaxy S23 Ultra and a Mac as the main test pair; no device
with Android 12 as the lowest supported API is recorded in `debug/devices.md` (the Huawei there runs
Android 8 and cannot run the new transport). A minSdk 31 device or emulator must be added before P1/P3
results are representative.
