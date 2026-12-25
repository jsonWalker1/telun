# Architecture facts

Summary of `ARCHITECTURE.md` (authoritative), `ui/README.md` and `docs/protocol.md`. Checked 2026-11-01.
Open the source section before relying on a detail.

## 1. Peer fabric
- Every installation is an equal peer: it can dial, accept, discover, advertise and host features.
  There is no controller and no server (`ARCHITECTURE.md` §Mental model).
- One authenticated session per peer device (`sessions[deviceId]`), any number of devices. Pending
  (unidentified) sockets are separate; duplicate protection is per `deviceId`. On a simultaneous dial,
  both keep the connection initiated by the lower id (§Communication model).
- Each session owns its transport, heartbeat and outbox, so a blocked peer blocks only its own queue.

## 2. Layers (dependencies point down only)
UI → App → Features → Core (Identity, Trust, Presence, Connection, Messaging, Authorization,
Lifecycle) → Platform adapters (TCP, Bonjour/NSD, Keychain/KeyStore, storage).
- Core never depends on a feature, Context, Mode or UI. Core must never know notifications,
  clipboard, files, KVM, media, calls, handoff, third-party apps or any feature payload.
- Features depend on Core APIs and on other features only through documented APIs.
- **UI is never a second networking layer** (`ui/README.md`): UI consumes feature APIs and read-only
  device state; it never talks to sessions, transport or messaging.
- Lifecycle is a mechanism: it emits events and owns no state.
- "Where new code belongs" table: `ARCHITECTURE.md` §Where new code belongs. Wire format changes need
  an approved protocol change (`protocol/` first).

## 3. Security distinctions (never collapse)
Presence ≠ Identity ≠ Trust ≠ Authorization; Capability ≠ Authorization; Connection ≠ Trust;
Mode only restricts; Context changes availability, not permission; Consent ≠ Trust; an ephemeral
relationship is never persisted as trust (`ARCHITECTURE.md` §Security distinctions).
`available = valid relationship ∧ connected ∧ capability ∧ local grant ∧ remote grant ∧ Context permits ∧ Mode permits` — derived, never stored.
Identity invariants: a `deviceId` is bound to exactly one key and never rebound; identity is never
replaced on a storage error; service name, hostname, IP, port, platform and device type are never identity.

## 4. Selection, preference, routing (three separate concepts)

| Concept | Meaning | Status |
|---|---|---|
| Connected peers | The Core's device directory | IMPLEMENTED |
| `selectedDeviceId` | **UI state only** (`DeviceSelection` on macOS, `rememberSaveable` on Android). Never a session, never routing | IMPLEMENTED (MD-4) |
| `preferredDeviceID` / `preferredDeviceId` | Explicit user choice: where **legacy single-peer features** are routed. Never silently replaced | IMPLEMENTED |
| `activePeer` / routed session | The app's routing seam: preferred if connected, else the earliest connected; legacy features use `activeSession` | IMPLEMENTED (transitional) |

Rules (`ui/README.md`):
- Feature actions resolve the target with `DeviceList.target(selected, eligible)`: the selection if
  the feature applies to it, else the only eligible device, else the user chooses — **never the routed
  device**.
- Legacy sections (calls, media, screen share) appear only when the selected peer is the routed peer,
  so one peer's state is never shown under another peer's name.
- "Use <selected> for these features" changes only `preferredDeviceID`; transfers in progress keep
  their peer.
- CONNECTED ≠ ACTIVE: inactive sessions stay connected; features migrate one by one to address
  devices directly.

## 5. Delivery classes and BLE (`docs/protocol.md:759–822`)
- Every addressed feature message goes through one path (`PeerDelivery`) with a delivery class.
  `sessionOnly` (default): only over that peer's authenticated TCP session, otherwise not sent.
- Only kinds on the enabled list may leave the TCP session. Enabled today: exactly
  `media.remote.action`, `media.remote.action.ack`, `media.remote.state` (P5). Enforced by sender and receiver.
- One route per message: a connected session always wins; no dual-send; no automatic fallback; never
  delivered to another peer instead.
- Never unified (stay bound to their session): pairing, heartbeat, `features.update`, clipboard/files
  acks, file transfers, calls, notification commands, video/input channels.
- BLE is EXPERIMENTAL: debug builds, off by default; P3 (SIGMA-I-style handshake + rate limiting)
  required before wider use. Max 8 KiB plaintext per message.
- A new BLE use must be enabled per kind by its feature, with explicit idempotency, size, ordering and
  acknowledgement requirements. The Health Engine observes and proposes; it cannot change routes.

## 6. Wire and transports
- Newline-delimited JSON over TLS 1.3 on TCP 42458 (ALPN `telun/1`; V1 and its application-layer AES-GCM are removed),
  65,536-byte frame limit; Bonjour/mDNS (macOS) and NSD (Android) discovery. No WebSocket (that design is HISTORICAL).
  Details: `TRUST_AND_SECURITY_MODEL.md` §2 and `docs/architecture/security/tls13/wire.md`.
- Capabilities and grants travel in `features.update` (key present = capability; value = grant).
- Auxiliary channels (video/input) derive keys via `ChannelSecurity` from a secret the session supplies; none is supplied today, so they do not open (first release). UDP/QUIC is a future KVM/gaming
  channel, not a general transport.

## 7. Features
A feature owns its payloads, its state (including Peer State keyed by `deviceId`), its platform
integrations and its UI. Peer State is valid only while session, relationship and grant are valid.
Feature folders: `features/<feature>/` (README + `android/` + `macos/` + `tests/`).
