# Telun Protocol v1

Status: mixed implementation reference and future design draft. The native
clients currently use newline-delimited JSON over TLS 1.3, **not WebSockets**.
The proposed WebSocket envelope and `core.hello` negotiation below are future
design, not the wire format shipped in 0.5/0.6. JSON is UTF-8 encoded.

## Current native transport (TLS, since `feature/tls-clean` step 5)

The control connection is TLS 1.3 only, on TCP port 42458 (one listener), ALPN
`telun/1`. Both ends authenticate with their long-term P-256 identity keys over
the TLS exporter (`tls.auth`); the peer's key must match the pinned one. The
wire format, the authentication and the use gate (pin, trust generation,
identity key checked on every message) are specified in
`docs/architecture/security/tls13/wire.md`; QR pairing over TLS (ALPN
`telun-pair/1`, pair-v1) in `docs/architecture/security/tls13/pairing-tls.md`.

Inside the TLS session the lines are the same newline-delimited JSON as before:
`PairingMessage` / Android `Message` use `kind`, `sessionId`, optional
`messageId`, and message-specific fields. A feature payload is carried as base64
in `payload`; the TLS session protects it (the former per-message AES-GCM, the
ECDH pairing handshake and port 42459 are gone). Native frames have a
65,536-byte limit. Replay caches of message ids are bounded and session-local.

**`trust.forgotten`** (TLS-30): no payload, only the session's `sessionId`. A
device that is about to Forget its peer sends it over the peer's live session
and stops sending or handling anything else on it; the receiver accepts it only
on its connected session, deletes nothing, ends the session and the Bluetooth
link, stops dialling that device until it pairs again and tells the user. See
wire.md §12.

**`link.mode`** (PROD-57, replaces the unreleased `link.pause`): the user's
connection mode for the pair, kept on both devices across restarts:
`automatic` (Wi-Fi and Bluetooth), `bluetooth_only` (no Wi-Fi dialling; the
Bluetooth link carries the control plane) or `disconnected` (nothing is
shared; the Bluetooth link stays open but carries only `link.mode` and
`net.hotspot`). Over the session: `status` = the mode, `sequence` = when the
user set it (ms since 1970, the setter's clock). Over the Bluetooth link (both
ways): `{"mode":"…","changedAt":…}`. The later change wins on both devices;
a receiver whose own change is newer answers with it; on equal stamps the
more private mode wins (`disconnected` > `bluetooth_only` > `automatic`).
A received stamp is capped at the receiver's clock + 5 minutes, and a user's
own change is stamped at least one more than the state it replaces, so a
skewed clock can never pin a mode. Both devices send their mode on every new
session and when a Bluetooth link comes up without a session. Outside
`automatic` nothing dials Wi-Fi and a session ends; a manual Connect on either
device sets `automatic` on both. Only a trusted device's mode is used. Trust
is untouched; an older peer ignores the kind.
"Off" (TLN-0037, phone to Mac): over the session `status: "off"`, over the
Bluetooth link `{"status":"off"}`. Telun is being turned off on the sender;
the receiver changes no mode, it only shows that Telun is off there until the
phone speaks again (a session, a link or a `link.mode`). Forget clears it.
"Sleep" (PROD-63, Mac to phone): over the session `status: "sleep"`, over the
Bluetooth link `{"status":"sleep"}`, sent at will-sleep. The phone ends that
Mac's session without a reconnect and does not dial, wait for or retry it
(a sleeping Mac stays in mDNS through the Bonjour Sleep Proxy and every dial
woke it) until the Mac speaks again: a session or its Bluetooth link. Other
Macs are untouched; with every Mac asleep the phone only listens. After 16 h
without a word the Mac counts as awake again. Between will-sleep and did-wake
(dark wakes included) the Mac dials nobody; it connects at the full wake. An
older phone ignores the status.

BLE (below) is unchanged and keeps its own encryption.

## Discovery

Browse and publish DNS-SD service type `_telun._tcp.local.`. TXT values are
UTF-8 and advisory:

| Key | Meaning | Limit |
| --- | --- | --- |
| `id` | Stable random UUID, used only as a hint before authentication | 36 bytes |
| `name` | User-visible device name | 64 bytes |
| `version` | Highest supported envelope major version | 8 bytes |
| `platform` | `android`, `macos`, or a future identifier | 16 bytes |
| `type` | Optional device type hint: `computer`, `phone`, `tablet`, or a future identifier | 16 bytes |

The SRV port identifies the TLS WebSocket listener. TXT, hostnames, addresses,
and ports are attacker-controlled until the peer authenticates. `type` is
additive: older peers ignore it, and like `platform` it is descriptive only and
never used for identity, trust, routing or reconnect. Implementations group
discoveries by the advertised `id` (one device may appear under several service
instances; a device's own advert is filtered by `id`), treat each service
instance as one endpoint of that device, and refresh endpoints on every network
change.

## Framing and envelope

After the TLS WebSocket opens, each text frame contains exactly one JSON object:

```json
{
  "version": 1,
  "id": "018f5228-76c7-7b37-a42c-3cfe6f78219a",
  "type": "clipboard.update",
  "timestamp": 1786550000000,
  "replyTo": null,
  "expectsReply": false,
  "payload": {}
}
```

`id` is unique per sender (UUIDv7 recommended). `timestamp` is Unix epoch
milliseconds and is used for diagnostics/expiry, not message ordering. `replyTo`
correlates a response or acknowledgement. Receivers keep a bounded, persistent
window of recently accepted IDs per peer; a repeated ID is acknowledged if
needed but its side effect is not executed again.

Limits before negotiation for the planned capability envelope are 256 KiB per
JSON frame, depth 32, string length 128 KiB, and 1,024 keys. The current native
newline transport intentionally applies a stricter 65,536-byte frame limit
before UTF-8/JSON decoding. A malformed, oversized, or unterminated frame closes
the session before plugin dispatch. File chunks remain bounded independently.

### A message that fails its checks

On an authenticated session a message that fails a check is **dropped and counted in diagnostics; the session stays**.
This covers a payload that does not decode or is out of range, an unknown `version`, and a local failure while handling it (a full disk). A repeated message id
(a retransmission), a message without a usable id and a message for another session or from an unidentified sender are
ignored and not counted against the peer. Only the transport ends a session: a
malformed, oversized or unterminated frame (above), the heartbeat timeout, and one side forgetting the other.

What the message belonged to ends with it, nothing else: an offer that cannot be prepared (the receive folder is gone,
the disk is full) is answered with `files.cancel` for that transfer; a `files.chunk` that cannot be written, or a `files.complete`
whose hash does not match, cancels that one transfer and the receiver sends `files.cancel` to its peer; clipboard,
notifications, telemetry and calls on the same session go on. An unknown message kind is ignored.

One exception: **`features.update` is negotiation**, and a session cannot do without it. A `features.update` that is not
JSON, has no `features` object, lacks a feature every legacy peer sends, or carries a known feature that is not a boolean
**ends the session**. A `features.update` with another `version` than 1 is ignored: a newer peer still talks with what it
negotiated before. Until a `features.update` is accepted, the peer's features are the legacy defaults
(`featureEnabledByLegacyPeer`), not "all off". The Mac classifies it in `FeatureStateMessage`, Android in
`receiveFeatureState`; both give the same answer.

A peer that keeps sending such messages is broken or hostile: more than 16 dropped messages within 60 seconds end the
session (`InvalidMessageBudget`). A slow trickle never does.

Before 2026-12-19 the Mac ended the whole session on such a message. Android's feature router already dropped it, but
Android's older handlers still end the session where they call `failSession`: this rule is the target for them
and they are converted separately.

## Session negotiation

The first authenticated application message is `core.hello`:

```json
{
  "deviceId": "550e8400-e29b-41d4-a716-446655440000",
  "deviceName": "Semyon's MacBook Pro",
  "platform": "macos",
  "protocolVersions": [1],
  "capabilities": ["battery.send.v1", "clipboard.v1", "files.v1", "notifications.receive.v1"]
}
```

The selected version is the highest intersection. Capability negotiation is the
set intersection; absence means disabled. Device ID must match the identity
bound to the pinned key. No common version closes the connection with
`unsupported_version`.

Core types are `core.hello`, `core.ack`, `core.error`, `core.ping`, and
`core.pong`. An acknowledgement payload contains `status` (`accepted`,
`completed`, or `rejected`). Errors contain a stable `code`, safe `message`, and
optional details. Error text must not disclose secrets.

The current native clients also exchange an authenticated, encrypted
`features.update` message after pairing and whenever local policy changes. Its
version 1 payload contains a complete boolean map for `clipboard`, `files`,
`notifications`, `battery`, `find_device`, `ping`, `calls`, `links`, `media`, and (0.7+) `telemetry`.
A UI action is
available only when both peers report the corresponding feature as enabled. Clients
predating this message are treated as enabling the original v1 features for
compatibility; the later `calls`, `ping`, `links`, `media`, and `telemetry` features are disabled unless a peer
advertises them explicitly.

## Pairing flow

Pairing is QR pairing over TLS (pair-v1): the Mac shows a QR code with a
one-time offer, the phone scans it and connects with ALPN `telun-pair/1`, both
prove the offer and their identity keys, and each side writes the other's pin
(compare-and-set) only after the exchange verified. A pin write ends every
existing TLS session of that device. Specification:
`docs/architecture/security/tls13/pairing-tls.md`. The earlier ECDH pairing with
a six-digit code (`pairing.offer`/`pairing.answer`/`pairing.confirm`) is removed.

## Plugin messages

### Quick actions (native 0.6)

`quick.request`, `quick.result` and `media.state` are payloads
accepted only in the current connected session. Requests/results are limited
to 8 KiB plaintext; media state to 32 KiB. The normal 65,536-byte frame bound
still applies. Unknown versions, malformed values and stale sessions are ignored.

Requests contain `version: 1`, UUID `requestId`, `feature`, `action`, string
`value`, and positive integer `sequence` (at most 2^53−1). Receivers retain a
per-feature sequence high-water mark for the entire session, independent of
the outer message ID/replay cache; old encrypted requests cannot re-execute by
changing that ID. Sender sequences increase and requests are not auto-retried.
An authenticated result echoes the inner requestId and feature with boolean
`accepted`. Pending operations time out after eight seconds and are cleared
on disconnect or feature disable. Timeout means “not confirmed”, not an assertion
that an operation definitely never reached the other peer.

- `links` / `offer`: 4,096 UTF-8 bytes maximum, HTTP(S) only, nonempty host,
  no user credentials, whitespace/control characters or backslashes, valid
  optional port. One pending received link per device; a second is declined.
  Acceptance means queued for explicit local Open/Dismiss, **not** opened.
- `links` / `book` (Books Handoff Alpha): `value` is a JSON string, 4,096 UTF-8
  bytes maximum: `{"version":1, "title"?, "chapter"?, "page"?, "pages"?,
  "quote"?, "app"?}` with title/chapter ≤ 200 and quote ≤ 500 characters; at
  least a title or a quote. Invalid pages are dropped. One pending received book
  per device (separate from the pending link); a second is declined. Display
  only: the Mac shows the details and, on an explicit "Continue in Books",
  copies the quote and opens Apple Books — it never automates Books. Older Mac
  apps decline the unknown action.
- `media`: Android → Mac, only `toggle`, `pause`, `next`, `previous`, `seek`
  (integer seconds 0…604800), `volume` (integer 0…100). The Mac must locally
  opt in and select running Music or Spotify. Commands map to fixed player
  AppleScript instructions, never received source code or a remote shell.
  Automation failures and a busy player are reported as rejected. Accepted
  means the player command completed, not that a particular track must exist.
- `media.state`: Mac → Android; `version`, `player`, `title`/`artist` (256
  characters each), boolean `playing`, integer `position`/`duration`
  (0…604800), `volume` (0…100), bounded `detail`. Optional base64 `artwork`
  contains at most 16 KiB JPEG, at most 128×128 pixels. The receiver validates
  both encoded size and decoded dimensions before allocating a bitmap.

Music artwork comes from player automation, not filesystem browsing; it is
optional and may be unavailable. Spotify artwork is not downloaded. Metadata
refreshes after commands/settings changes and on the ten-second heartbeat.

### Media Continuity (`media.remote.v1`)

A separate, dedicated message family for the opposite direction from `media`/
`media.state` above: Android's own currently active `MediaSession` (Spotify,
YouTube, or any other app that exposes one), shown and controllable live on
macOS. Kept distinct from the `media` feature's wire vocabulary so the two
directions — "Mac's player, shown on Android" and "Android's player, shown on
Mac" — can never collide or be confused with each other.

- `media.remote.state`: Android → Mac, at most 32 KiB. `version`, monotonic
  `generation` (bumped only when the primary session itself changes — a
  different app, or a session appearing/disappearing — never on every
  playback tick), monotonic per-generation `sequence`, boolean `hasSession`.
  When `hasSession`, also `packageName`, human-readable `appLabel` (never the
  raw package identifier — see below), `title`/`artist`/`album` (256
  characters each), `playing`, `position`/`duration`/`playbackSpeed`,
  `positionTimestamp` (epoch milliseconds the position was sampled at, so the
  receiver can extrapolate a live progress bar without polling Android),
  `capabilities` (subset of `play`/`pause`/`next`/`previous`/`seek`/`volume`,
  reflecting what the active session actually supports), optional `volume`
  (0…100, only present when the session's volume is actually adjustable —
  local device-stream volume for ordinary phone playback, or a remote
  `VolumeProvider` otherwise), and optional `artworkHash`/`artwork` (SHA-256
  hex / base64 JPEG, at most 16 KiB, at most 128×128 — sent only when the
  hash changes from what the receiver already has cached).
- `media.remote.action`: Mac → Android. `version`, canonical UUID `requestId` (8-4-4-4-12 hex; Android
  rejects any other form), `action`
  (`play`/`pause`/`toggle`/`next`/`previous`/`seek`/`volume`), integer
  `value` (seek position in milliseconds, or volume percent), and the
  `generation` the Mac last received — Android rejects the action outright if
  its current generation has since moved on, rather than applying a command
  to a session the Mac's UI no longer actually reflects.
- `media.remote.action.ack`: Android → Mac. `version`, `requestId`, boolean
  `accepted`, optional `reason` (`no_session`, `stale_generation`,
  `unsupported`, `invalid`, `execution_failed`, `rate_limited`). At most 4 KiB: a larger ack fails the TCP
  session and is ignored over BLE. The ack echoes `requestId` in lowercase (the form the Mac sends).
- Android executes a `requestId` at most once per sending Mac (keyed by its lowercase form) (kept about two
  minutes, bounded). A repeated request is not executed again and gets the same
  ack (`accepted`/`reason`) as its first execution, failures included; a sender
  that wants another try uses a new `requestId`. Today's Mac sends every command
  with a fresh `requestId` and never repeats one.

MD-10: Android sends `media.remote.state` to exactly one Mac (its preferred
Mac while connected and eligible, never another one; the routed Mac only when
none is preferred) and a `hasSession: false` state once per session to every
other eligible Mac. It accepts `media.remote.action` only from that Mac and
sends the ack on the same session. macOS accepts state from any connected
Android device offered Media Continuity, independent of its own routed peer,
and sends actions only to the device whose state it shows.

`next`/`previous` are rate-limited to one accepted change per 900 ms
regardless of source (GUI or a physical media key): some players (YouTube in
particular) have to fetch and buffer the next item rather than switch
instantly, and issuing another skip before that settles desyncs the player's
own queue position badly enough to surface as a playback error.

Android's app name for the current session is resolved through
`PackageManager`, never shown as the raw reverse-DNS package name — a result
that equals the package name itself (the documented fallback when resolution
fails, most commonly a package-visibility restriction) is treated as "no
name resolved" and macOS falls back to the platform name alone.

macOS also intercepts real hardware media keys (a keyboard's dedicated
Play/Pause/Next/Previous, Touch Bar equivalents) globally, independent of
whether Telun is the frontmost app, and routes them through the same
action path as the on-screen controls — to Android's session or to the
existing Mac-native player (`media`/`media.state` above), whichever is
actually current. This requires the user to separately grant macOS Input
Monitoring; see the Permissions section in the README.

### Battery (`battery.send.v1`)

Either battery-powered peer sends `battery.update` after a secure session is
established and when its battery state changes. Android uses system battery
broadcasts; macOS checks its public IOKit power-source state on connection and
while the heartbeat is active:

```json
{
  "level": 79,
  "isCharging": true
}
```

`level` is an integer from 0 through 100. Receivers reject out-of-range or
malformed values. Battery updates contain no device identifier because the
authenticated session already binds them to the paired sender.

### Device telemetry (`telemetry.update`) — storage slice only

Gated by the separate `telemetry` feature (not `battery`). Either peer sends
`telemetry.update` once a secure session is established and again whenever its
storage usage changes by a meaningful amount (Android checks on the existing
storage-poll cadence; macOS checks on the existing ten-second heartbeat tick,
the same cadence `battery.update` already uses). Android reads its primary
internal storage via `StatFs`; macOS reads its data volume via
`URLResourceValues`. This is the first message in a small telemetry family —
RAM is expected to reuse the same `telemetry` feature flag and message kind
family in a later change; CPU utilization is explicitly out of scope for now
and, per product decision, may never be sent as a reliable cross-platform
metric.

```json
{
  "version": 1,
  "storageUsedBytes": 512000000000,
  "storageTotalBytes": 1000000000000
}
```

`storageUsedBytes`/`storageTotalBytes` are non-negative integers in bytes.
`storageTotalBytes` must be greater than zero and `storageUsedBytes` must not
exceed it; receivers reject malformed or out-of-range values the same way
`battery.update` does (closing the session, matching this transport's existing
per-message validation convention). Available/free space is intentionally not
sent on the wire — it is a UI-layer computation (`total - used`) — to keep this
first telemetry payload minimal. Telemetry updates contain no device
identifier, for the same reason battery updates don't.

### Clipboard (`clipboard.v1`)

`clipboard.update` remains the compatible plain-text form: its decrypted payload
is UTF-8 text. `clipboard.rich` carries versioned UTF-8 JSON:

```json
{
  "version": 1,
  "text": "example",
  "html": "<p><strong>example</strong></p>"
}
```

`clipboard.rich` version 2 is a clip the phone's source app marked sensitive
(Android `EXTRA_IS_SENSITIVE`: a password manager or an authenticator), plain text
only:

```json
{
  "version": 2,
  "text": "123456",
  "sensitive": "code"
}
```

`sensitive` is `code` (6 to 8 ASCII digits, sent without separators) or
`password`. The Mac writes it for this Mac only (no Universal Clipboard), marks
it `org.nspasteboard.ConcealedType` and `TransientType`, and clears it after 60 s
unless the pasteboard changed meanwhile; its content is never logged. A Mac that
does this says so with `"clipboard_sensitive": true` in its `features.update` /
`features.link` map (not a user setting); the phone sends version 2 only to such
a Mac and otherwise refuses locally ("Update Telun on <Mac>"). Version 2 goes
over TCP and over the BLE control plane alike. Which sensitive clips the phone
sends is the user's choice ("Don't send passwords", on by default; "Allow 2FA
codes", off by default) and only on an explicit send, never automatically.

The combined text and HTML content is limited to 32 KiB before encryption. The
text field is mandatory and is always written as a fallback; supported clients
also write the HTML representation. Receivers reject malformed, unsupported,
empty, or oversized payloads. Each encrypted update has a unique message ID and
the current transport replies with `clipboard.ack` after the write. If local
policy disabled clipboard handling while a peer still had stale capability
state, it replies with `clipboard.rejected` and immediately resends the
encrypted `features.update`; senders time out rather than displaying an
unbounded sending state.

### Files (`files.v1`)

`files.offer` carries transfer ID, display filename, MIME type, unsigned byte
size, and SHA-256. `files.accept` selects a binary stream; `files.progress` is
advisory; `files.cancel` is idempotent; `files.complete` confirms the final hash.
Paths from a sender are never accepted. Implementations stream through bounded
buffers, enforce negotiated size limits, and delete or clearly mark partials.

The current JSON transport streams encrypted 24 KiB chunks rather than a raw
binary substream. An encrypted `files.offer` contains `transferId`, `name`,
`mimeType`, `size`, and the base64-encoded SHA-256. After `files.accept`, each
`files.chunk` carries the transfer ID, a monotonically increasing sequence
number, and a chunk. `files.complete` repeats the transfer ID and hash; the receiver replies with
`files.complete.ack` only after byte count and hash verification and the atomic
rename of the partial file. The macOS v1 receiver saves collision-safe names in
a user-selected directory (default `~/Downloads/Telun`) and removes partial
files when a transfer is interrupted.

Version 1 does not resume a partial file stream. If a connection is interrupted,
the receiver deletes its pending partial file and both clients mark the transfer
as interrupted. A user-initiated retry creates a new transfer identifier,
recomputes the digest, and sends the file again from byte zero.

The Android v1 receiver writes through `MediaStore` to `Download/Telun` with
`IS_PENDING` set until verification, so partial files are hidden and deleted on
failure without requiring broad storage access.
Either peer can send `files.cancel` with the transfer ID. The sender stops
reading and sending chunks, while the receiver closes and deletes its partial
file. Cancellation is idempotent and leaves the authenticated session usable.
Receivers send cumulative `files.chunk.ack` messages (transfer ID and the
sequence of the last chunk written); macOS senders keep at most 64 chunks
(1.5 MiB) unacknowledged. This bounds memory and cancellation latency without
limiting throughput to one network round trip per chunk. Android receivers have
always sent them; macOS receivers send them since MD-6, which makes Mac-to-Mac
transfers work. Android senders keep no window and ignore them. A sender only
moves its acknowledged position forward and never past a chunk it actually sent,
so duplicate, reordered, late or bogus acknowledgements cannot advance flow
control. A transfer belongs to the authenticated peer it was offered to or by:
its messages are correlated by (sender device ID, transfer ID), never by
transfer ID alone. A macOS sender sending to an older macOS receiver (no
acknowledgements) stops after 64 chunks with a visible failure.
Mac-to-Mac transfers require the local "Allow file transfers with other Macs"
opt-in (off by default) on both ends; a receiver without it answers
`files.rejected`.
An offer repeats its transfer ID in the outer session message so a receiver
whose local file policy is disabled can return `files.rejected` without
decrypting or accepting the offer. It then resends `features.update` to repair
stale UI state on the sender.

#### Photo Sync (reuses `files.v1`)

Photo Sync (Android → Mac only, MVP) reuses `files.v1` wire messages as-is —
there are no new message kinds. The only protocol change is one optional field,
`assetKey`, added to `files.offer`. Its presence is the sync signal:

- `assetKey` absent: today's manual file share, gated by the `files` feature,
  written to the general receive folder.
- `assetKey` present: a Photo Sync asset, gated by the separate `photo_sync`
  feature instead, written to a dedicated sync folder (default
  `~/Pictures/Telun` on macOS), and checked against a dedup index before
  being accepted.

`assetKey` is the same base64 SHA-256 already computed and sent as `sha256` for
transfer verification — content hash doubles as the stable cross-device asset
identity, so no separate identity scheme was introduced. Android keeps a local
SharedPreferences-backed ledger keyed by `(MediaStore id, dateModified, size)`
so it never re-offers an asset it already sent successfully; macOS keeps a
flat, newline-delimited `.telun-sync-index` file inside the sync folder as a
backstop, rejecting (via the existing `files.rejected`) an offer whose
`assetKey` it already has even if Android's ledger were ever lost (reinstall,
data clear). Like general file transfers, Photo Sync has no resume: an
interrupted asset is simply retried from byte zero on the next scan, since it
was never marked synced.

### Notifications (`notifications.send.v1`, `notifications.dismiss.v1`)

`notifications.post` carries package, application name, opaque notification ID,
title, text, timestamp, and an optional size-bounded base64 PNG icon. Content is
sensitive and must not be logged. `source=telun` messages are never forwarded.
`notifications.dismiss` carries the opaque notification ID back to Android when
the user dismisses its mirrored macOS notification. `notifications.remove`
carries the same ID to macOS when the original notification disappears on
Android. Both reference payloads are encrypted, replay-protected, limited to a
512-character opaque ID, and valid only for the authenticated device session.
Clients that do not recognize these messages ignore them. Future
`notification-actions.v1` messages reference the same opaque ID and a separately
scoped, 64-character action token. A `notifications.post` may contain up to four
actions with a 64-character title and `allowsReply` flag. macOS returns
`notifications.action` with the notification ID, action token, and an optional
reply of at most 4,096 characters. Android executes only tokens retained for the
still-active source notification; arbitrary `PendingIntent` data never crosses
the transport.

Per-application forwarding filters are enforced on Android before payload
construction and are intentionally local settings rather than protocol state.
The optional macOS notification history is also local-only, off by default,
bounded to 200 items and seven days, and never synchronized to a peer.

In the current JSON transport, the notification payload contains `packageName`, `applicationName`, `notificationId`, `title`, `text`,
and the Android post time in Unix milliseconds. Android excludes Telun's own
foreground notification, ongoing items, group summaries, secret notifications,
and empty content before encryption. A `CATEGORY_CALL` notification may include
`callType` with one of `incoming`, `ongoing`, `screening`, or `unknown`; calls
are the only ongoing notifications forwarded. Call controls reuse the same
scoped notification action tokens and therefore exist only when the Android
phone application supplies the corresponding `PendingIntent`.

Calls (MVP A, wire format unchanged): a call is a **telephony** call when its
notification comes from the phone process (uid 1001, e.g. Samsung
`com.samsung.android.incallui`) or the default/system dialer; any other
`CATEGORY_CALL` is a **VoIP** call (WhatsApp, Signal, ...). A `CATEGORY_CALL` group
summary is forwarded (WhatsApp posts its call as one); other group summaries are
not. Only telephony calls are dropped while telephony is idle, get the
`TelecomManager` Answer/Decline/Hang Up actions and `availableAudioRoutes`; a VoIP
call carries its app's own actions. All call notifications of one app share one
`notificationId` (`SHA-256("<package> call")`), so a call's summary and child, or
its ringing and ongoing notifications, are one Mac call. macOS may hide calls of
an app locally (Settings → Calls); nothing is sent for that.

#### Notification state reconciliation (`notifications.sync`)

`notifications.post`/`.remove`/`.dismiss`/`.action` remain the fast path. They
are events, and an event lost during a disconnect or an Android listener
re-bind would otherwise leave a stale macOS notification forever. Android is
the source of truth: `notifications.sync` (Android → macOS) carries the
complete set of notification IDs Android currently considers eligible for
forwarding (computed from `NotificationListenerService.getActiveNotifications()`
with exactly the same filters and identity as `notifications.post`).

```json
{"version":1,"syncId":"<uuid>","part":1,"parts":1,"notificationIds":["<64 lowercase hex>"]}
```

- Protected by the TLS session and replay-protected like every other notification message.
- `syncId` is a UUID string (at most 64 characters). `part` is 1-based,
  `1 ≤ part ≤ parts ≤ 32`. Each part carries at most 256 IDs, so one frame stays
  well under the 65,536-byte frame limit. Every ID is 64 lowercase hex
  characters.
- An empty `notificationIds` list is valid and means "Android currently has no
  eligible notifications" (for example after Clear All).
- macOS buffers parts per `syncId` and applies the snapshot only once every part
  of that `syncId` has arrived. Applying it removes every delivered Telun
  notification that belongs to the sending Android device and whose
  notification ID is not in the snapshot, and clears the call card if its ID is
  absent. Notifications of other Android devices are never touched. An
  incomplete sync removes nothing; applying the same sync twice is harmless.
- macOS never creates notifications from a sync: Android re-posts every
  currently eligible notification with `notifications.post` immediately before
  the sync, on the same ordered connection.
- A malformed sync (unknown version, bad part numbering, too many IDs, malformed
  ID) is an invalid message, handled like any other.
- Android sends a sync on every authenticated connect/reconnect, after its
  notification listener (re)binds while connected, when notification forwarding
  becomes available again on both peers, and once (debounced by about 500 ms)
  after Android reports a `REASON_CANCEL_ALL` removal. There is no periodic sync.
- Clients that do not recognise `notifications.sync` ignore it.

#### One target Mac per phone (MD-9)

Android mirrors its notifications to exactly one Mac at a time, by choosing the
session it sends on; the payloads are unchanged.

- The target is the phone's **attention Mac** (Multi-Mac attention, Phase 1,
  2026-11-30; `Attention.kt`), shared with incoming calls and Media Continuity. It
  is chosen on the phone from existing state only, with no message of its own: a
  Mac with a session before one reachable only over its BLE link; a user action
  from a Mac (clipboard sent to the phone, Find, Ping) moves it there; losing only
  TCP while the BLE link stays changes nothing; losing both keeps it for 20 s, then
  the best other Mac takes over. A reconnect never takes it back. Only a Mac whose
  notifications grant is on (and that offers notifications) can hold it. There is
  no preferred Mac any more. It is always exactly one Mac.
- When a Mac becomes the target (including when it reconnects), Android re-posts
  every eligible notification as `resync` followed by a `notifications.sync`, all
  on that one session.
- Every other eligible Mac receives one empty `notifications.sync` per session.
  This removes that phone's copies there (and nothing else, since a sync is scoped
  to its authenticated sender), so a former target keeps no stale notifications.
- Android accepts `notifications.dismiss`, `.dismissMany` and `.action` only from
  the current target Mac.
- macOS accepts `notifications.post`, `.remove` and `.sync` from any connected
  Android device for which notification mirroring is offered, independent of
  its own routed peer. It sends dismissals, actions, replies and a Clear All to
  the session of the Android device each notification came from, never to
  another device; a Clear All is split per device.

`notifications.post` may carry an optional string `conversationId` (at most 256
characters): the source app's own conversation identifier
(`Notification.shortcutId`), sent for every app that sets one. It is used only
by the experimental notification tap-routing proof of concept, which maps it to
a native macOS deep link where possible (for example a WhatsApp
`<phone>@s.whatsapp.net` JID); `<id>@lid` and group IDs cannot be mapped. Older
receivers ignore the field.

`notifications.post` may carry an optional boolean `resync`. `true` marks a
re-post of a notification that already existed (reconnect or reconciliation):
macOS replaces its delivered notification without a banner or sound. Absent or
`false` keeps the normal alerting behaviour. Older receivers ignore the field.

Together with `resync`, `notifications.post` may carry an optional boolean
`missed`: the notification alerted on the phone while no Mac was the target.
macOS still shows no banner or sound, but says once, after the reconciliation,
how many were missed (one notch moment). Older receivers ignore the field.

#### Phone & Messages on the Mac (Labs, 2026-11-23)

Off by default on both devices (Android `labs.phoneApps.enabled`, which also needs
READ_CONTACTS, READ_CALL_LOG, READ_SMS and SEND_SMS; macOS `settings.labs.phoneApps`).
The kinds travel on the encrypted session of each Mac the user allowed on the phone
(review 2026-11-24, P1/F4: `labs.phoneApps.macs`, one switch per paired Mac; one paired Mac
is allowed with the Labs switch, several are chosen in a dialog with none ticked; a Mac
paired later has no access; Forget removes it). Android's FeatureRouter lets these kinds in
from any connected, identified peer (`anyPeer`) and the handler checks the grant; it does
not follow the route. macOS sends to, and accepts from, only the phone its windows show
(chosen on purpose: a device card, the toolbar's Phone menu with two or more phones, else
the first reachable one), never the routed phone.

- `phone.enable` (macOS → Android, session only, 1 KiB): `{"version":1}`. The Mac asks to use Phone & Messages with this
  phone. A request only: the phone records it (one per Mac, expires after 15 minutes), shows a notification naming the Mac
  and the data scope, and nothing is on until its user taps Allow in the unlocked app and grants the Android permissions.
  Only a paired Mac is heard; a Mac that asks again while a request is open does not ring the phone again.
- `phone.enable.result` (Android → macOS, session only): `{"version":1,"state":"granted|declined|permission|off"}`, with
  `"error":<state>` unless `granted`. `granted` also answers a request for a Mac that is already allowed; `declined` is
  "Not now"; `permission` is a refused Android permission; `off` is the grant ending on the phone.
- `phone.disable` (macOS → Android, session only, 1 KiB): `{"version":1}`. The Mac turned it off for this phone; the phone
  ends the grant (taking access away needs no consent) and answers `phone.enable.result` with `off`.
- `phone.request` (macOS → Android): `{"version":1,"what":"contacts|calls|threads|messages","requestId":"…","threadId":7,"before":<ms>}`.
  `threadId` is required for `messages`; `before` pages older messages.
  `"what":"contact","contactId":<id>` (2026-11-25, Wi-Fi only) returns one item: that contact's
  whole card (labelled numbers and e-mails, company, job title, nickname, up to 4 addresses,
  dates, websites, a note of at most 1,000 characters and its photo thumbnail of at most 12 KB).
  Read-only: Telun never changes a contact.
- `phone.page` (Android → macOS): `{"version":1,"what":…,"requestId":…,"page":0,"pages":N,"more":false,"items":[…]}`,
  each page under 24 KB of JSON so it fits one frame; or `{"version":1,"error":"off|not_allowed|permission|invalid|read_failed|wifi|media_unavailable|busy",…}`
  with the request's `what`, `requestId` and `threadId` (F3). `not_allowed`: this Mac is not
  allowed on the phone; `busy`: another attachment is still being read for this Mac (one at a time).
  Contacts carry name, up to 6 numbers and 4 e-mails (the e-mails let the Mac match a
  calendar in its own Calendar; they are never sent onwards). Calls: the last 200.
  Threads: SMS conversations (MMS and RCS are not in the SMS provider). Messages: 60 per page.
- `phone.changed` (Android → macOS): `{"version":1,"what":"messages|calls"}` after the SMS or
  call log changed (debounced 1 s); the Mac asks again.
- `sms.send` (macOS → Android): `{"version":1,"address":"+420…","body":"…","clientId":"…"}`;
  the address must be 3–20 digits with an optional +, the body at most 2,000 UTF-16 units
  (both sides count the same way; longer is `too_long`).
- `sms.sent` (Android → macOS): `{"version":1,"clientId":…,"ok":true}` or with `"error"`:
  also `not_allowed`, `duplicate` (P2: the phone sends a text once per Mac and `clientId`, which
  is inside the AEAD, for 10 minutes, so a replayed envelope with a new message id sends
  nothing) and `unknown` (F7: no answer from the radio in 60 s, 120 s for an MMS; it may still
  go out, so the Mac offers no Try Again; an MMS file is kept 10 more minutes).

Calls from these windows use `calls.request` as before. Nothing is stored on the Mac.

MMS (2026-11-24, session only, never over BLE):

- A message item may carry `"attachments":[{"part":<id>,"type":"image/jpeg","name":"…"}]`;
  an MMS item's id is its MMS id + 2^40 and its `body` is its text. `phone.request` with
  `"what":"media","part":<id>` is answered by `phone.media`
  `{"version":1,"requestId":…,"part":…,"type":…,"index":i,"count":n,"data":"<base64>"}` —
  at most 24,000 raw bytes per piece and 5 MB per part — or a `phone.page` error.
- `mms.send` (macOS → Android) `{"version":1,"clientId":…,"address":…,"body":…,"type":…,"name":…,"size":n}`
  is followed by `mms.chunk` `{"version":1,"clientId":…,"index":i,"data":"<base64>"}` in
  order (24,000 raw bytes each). One attachment, at most 2 MB, of image/jpeg, png, gif,
  audio/mp4, aac, amr, 3gpp, mpeg, video/mp4 or 3gpp. The phone builds an m-send-req and
  sends it through SmsManager.sendMultimediaMessage; the answer is `sms.sent` (with
  `"error":"too_large","max":<carrier limit>` when it does not fit).

Dual SIM (2026-11-24): `phone.request` `"what":"sims"` returns the active SIMs
(`subId`, `slot`, `name`, `color` "#RRGGBB", `defaultSms`, `defaultVoice`; never a number);
message items and call items carry `subId` when the phone knows it. `sms.send`, `mms.send`
and `calls.request` take an optional `subId`: an inactive one is refused (`"error":"sim"`;
a call falls back to the phone's choice), and without it the phone chooses as before.

Over the BLE link (2026-11-24, widened 2026-11-25): `phone.request` and `sms.send` (macOS →
Android) and `phone.page`, `phone.changed` and `sms.sent` (Android → macOS) are in the BLE
tables and travel over the link only while the phone has no session to that Mac. The phone
answers every allowed Mac there, as over the session (the per-Mac grant decides, not the
notification target); a Mac that is not allowed gets the refusal. macOS accepts them only
from the phone its windows show. A link page holds at most 4,000 bytes of items, a text in
it is cut to 1,000 characters and a contact card goes without its photo. `contacts` and
`calls` come in at most 25 link pages, everything else in one (the newest; `more` says
older ones exist); only `media` is refused with `"error":"wifi"`. Every message stays
within the link's 8 KiB plaintext limit.

Calls from the Phone window (2026-11-25): `calls.request` goes to the phone the window
shows, routed or not: over its session as before (the answer carries the request's
envelope `messageId`), else over its BLE link with `requestId` in the payload; the answer
`calls.started`, `calls.confirmation_required` or `calls.rejected` then carries
`{"requestId":…}`. The phone applies the same checks either way (security review 2026-11-25, S1/S3): Calls
enabled for that Mac and a valid number; a Mac other than the routed one (over the link:
the notification Mac) only while it is allowed for Phone & Messages, and the phone then
always asks before calling, even with direct calls on; at most one request per Mac in 3 s
and one per second overall. The Mac takes an answer only from the phone it asked. Over the
link the phone sends one paged list at a time per Mac (`"error":"busy"` otherwise), each
page only once the link's queue is at most a quarter full.

#### macOS Clear All (`notifications.dismissMany`)

macOS reports an explicit dismissal of one notification to the app (sent as
`notifications.dismiss`), but clearing the whole Telun stack in Notification
Center produces no callback at all. macOS infers it from observable state and
sends one bulk dismissal (macOS → Android):

```json
{"version":1,"reason":"mac_clear_all","notificationIds":["<64 lowercase hex>"]}
```

- Encrypted and replay-protected like `notifications.dismiss`. `reason` is
  currently always `mac_clear_all`. 1–256 IDs per message; a larger set is sent
  as several independent messages. Any other version, reason, count or ID format
  is an invalid message.
- macOS evaluates only on its existing connected-session heartbeat, only while
  notification forwarding is available on both peers and Telun notifications
  are authorized with Notification Center enabled. It keeps an in-memory
  snapshot of the Telun notifications it has observed as delivered. It never
  evaluates within 60 seconds of a new session, a notification post, or a change
  of notification permissions, because the delivered list lags behind posts. A
  bulk dismissal is sent only when that snapshot was non-empty and the delivered
  list is empty on two consecutive checks. IDs that Telun itself removed
  (Android removal, sync, feature off) or that the user already dismissed
  individually are never included. macOS also silently evicts its oldest
  notifications beyond 100 per app; that never empties the list, so it never
  triggers this message.
- Android handles every ID exactly like `notifications.dismiss`, which cancels
  every Android notification behind it and suppresses the resulting
  `notifications.remove` echo. Unknown IDs are ignored. An ID that Android
  forwarded to macOS within the last 60 seconds is skipped: macOS cannot have
  seen that newer content when it evaluated the clear (for example a new
  message in the same conversation).
- Clients that do not recognise `notifications.dismissMany` ignore it; a Clear
  All on macOS then simply does not reach Android.

When notification forwarding is turned off on either peer, macOS removes every
delivered notification of that Android device and clears its call card. When
it is turned on again, Android re-posts its current eligible notifications with
`resync: true` followed by a sync; no historical notifications are replayed.

### Find device (`find-device.v1`)

Either connected peer can send an encrypted `find.start` payload containing an
opaque `alertId`. The receiver plays a repeating local alert until either user
stops it. An encrypted `find.stop` with the same logical alert scope stops the
local sound. The receiver answers with encrypted `find.started` or
`find.stopped`, and only that acknowledgement changes the sender's displayed
state. All messages use unique message IDs and are accepted only inside an
authenticated paired session.

Android presents a separate ongoing find-device notification with a Stop
action while its alert is active. Stopping from that action, from either app,
or disconnecting stops the local alert; find-device state is never persisted
across sessions.

### Ping (`ping.v1`)

`ping.request` is a lightweight, one-shot presence alert and is intentionally
separate from Find Device. It carries an encrypted `{ "version": 1 }` payload,
uses a unique replay-protected message ID, and causes the receiving device to
play one short system sound. Android also shows a short local toast. The
receiver returns `ping.ack` with the request message ID, so the sender reports
delivery or a bounded five-second timeout instead of leaving an indefinite
status. Ping never starts a repeating sound and has no state to restore after a
disconnect.

### Calls from Mac (`calls.v1`)

macOS sends `calls.request` only when both peers advertise the `calls` feature.
Its JSON payload contains a single `number` string. The
receiver accepts only 3–15 decimal digits with an optional leading `+`; spaces,
parentheses, dots, and hyphens may be present for display formatting and are
removed before use. Letters, extensions, USSD strings, and other dial commands
are rejected. Each request has a unique replay-protected message ID and Android
accepts at most one request every three seconds.

Android answers with the same message ID using `calls.started`,
`calls.confirmation_required`, or `calls.rejected`. Confirmation mode is the
default and posts a local notification whose explicit action opens the system
dialer with `ACTION_DIAL`. Direct mode is a separate local opt-in that requires
`CALL_PHONE`; the same local call-integration opt-in requests
`READ_PHONE_STATE` and `ANSWER_PHONE_CALLS` to identify call state and execute
Answer, Decline, and Hang Up commands sent through authenticated notification
action tokens. Telun uses the platform telecom service and never starts a
number the platform identifies as an emergency number. It does not request
contacts or call-log access. Local feature policy is checked again immediately
before any side effect. Number content is not logged.

### Incoming call state (`calls.v2`) — defined, not currently sent

Designed in 0.7 alongside `calls.v1`; both use the same `calls` feature
toggle, no new capability string. **Status:** both clients implement and unit
test this format, but nothing in the shipped Android client currently sends
`calls.state` — it exists as a documented, ready wire format for a future
call-state source, not as an active second incoming-call path today. The
production incoming-call signal remains the `notifications.post` `callType`
annotation described under Notifications below.

The reason: this was originally designed around a dedicated non-UI
`InCallService`, which would have given Android a real Telecom `Call` object
per call (state, `DisconnectCause`, caller info) independent of notification
parsing. A real-device test showed Telecom will not bind a non-UI
`InCallService` for an app that lacks the `signature|privileged` permission
`android.permission.CONTROL_INCALL_EXPERIENCE`, which a normal
sideloaded/Play-distributed app cannot hold (confirmed on a device with
`dumpsys telecom`). That approach was removed rather
than kept as more dead code; only the message shapes below remain, in case a
future call-state source (becoming the default dialer, an OEM allowlist,
etc.) can populate them without a protocol change.

`calls.state` (Android → Mac) would report one call's state:

```json
{
  "version": 1,
  "callId": "1b0d9e3e-6a63-4a4b-9d21-6e4d7e6a9b3f",
  "state": "ringing",
  "callerName": "",
  "callerNumber": "+15550100"
}
```

`callId` is a lowercase UUID meant to stay stable for one call's entire
lifetime; it is not a system call ID. `state` is one of `ringing`, `active`,
`ended`, or `missed`. `callerName`/`callerNumber` are bounded (128 and 64
UTF-8 bytes) and either may be empty.

`calls.action` (Mac → Android) requests `answer`, `decline`, or `hangup` for a
`callId` from the most recent `calls.state`:

```json
{ "version": 1, "callId": "1b0d9e3e-6a63-4a4b-9d21-6e4d7e6a9b3f", "action": "answer" }
```

Android does implement the receiving side of `calls.action`: it validates the
message, then executes the action via the same `TelecomManager`-backed control
already used for the notification-driven Answer/Decline/Hang Up actions
(`acceptRingingCall()` for `answer`, `endCall()` for `decline`/`hangup`).
Without a tracked `Call` object (no `InCallService`), this acts on whatever
call is currently ringing or active rather than looking up the specific
`callId` — the field is validated but not used for lookup. Android replies
with `calls.action.ack` echoing `callId` and `action` plus `accepted`; Mac
ignores an ack that does not match the call it currently displays.

### Video / Input dedicated channels (`video.channel.v1`) — M1 transport foundation, no encoder/decoder/UI yet

**Off since TLS step 5:** these channels were keyed by the removed pairing key; `channelKeyProvider` returns nil, so no channel opens until a key from the TLS session (exporter) exists. The section below describes the former design.

M1 of the Telun Video Transport + Digital KVM design (the audit and
proposal are in the git history). Establishes two independent, dedicated TCP
sockets — one for video frames, one for input events — alongside the existing
control-channel session, because both carry payloads (encoded video frames;
a continuous stream of pointer/key events) far too large or too frequent for
the 65,536-byte JSON-line control channel. **Status:** the transport,
security, framing, lifecycle, and backpressure machinery below is fully
implemented and unit/integration tested on both platforms; there is no
encoder/decoder, KVM input-injection, or user-facing UI wired up yet — later
milestones consume `VideoTransport`/`InputTransport` as already-solid
building blocks.

Negotiation happens over the existing encrypted control channel, reusing its
established pairing trust — no second bootstrap or key exchange. Video and
input negotiate **independently**: `video.offer`/`video.accept`/`video.reject`/
`video.stop` and `input.offer`/`input.accept`/`input.reject`/`input.stop` are
separate message families, each its own request/response pair, so one media
type can be active without implying anything about the other.

`video.offer` / `input.offer` (either peer → the other, whichever side is
initiating that particular channel):

```json
{ "version": 1, "channelId": "c1b0d9e3-...", "direction": "android_to_mac",
  "width": 1080, "height": 2400, "bitrateKbps": 4000, "fps": 30 }
```

`input.offer` omits `width`/`height`/`bitrateKbps`/`fps`. `direction` is
`android_to_mac` or `mac_to_android` and is decided once by whichever side
sends the offer; it is never re-sent by the acceptor, since both sides derive
the same channel key from the same locally-known value. The receiving side
replies `*.accept` with the ephemeral TCP port it just opened to listen on, or
`*.reject` with a `reason` (`busy` if that channel is already active,
`unavailable` otherwise) — `channelId` is echoed back in both:

```json
{ "version": 1, "channelId": "c1b0d9e3-...", "port": 54321 }
```

The offering side then dials that port on the same host its control session
is already talking to. `*.stop` (either direction, `{version, channelId}`)
requests a clean shutdown; a stop initiated by the peer is treated as a normal
close (not a failure) on the receiving side.

**Security.** The dedicated channel's `channelKey` is derived from a
channel secret that the paired session supplies, binding in the session, the
channel's purpose, and its direction, so a video channel, an input channel, and
the two directions of either can never collide even if several are active at once.
**Today no session supplies a secret**: the V1 pairing key it used to come from was
removed with the V1 transport (TLS clean cut, 2026-12-13), and the key from the TLS
exporter is a later step, so these channels do not open (video, KVM and screen
streaming are off for the first release, owner decision 2026-12-13). The derivation
and framing below are what the code implements once a secret exists:

```
channelKey = HKDF-SHA-256(
  IKM = channel secret,
  salt = SHA-256(sessionId + " " + purpose + " " + direction),
  info = "bridgey-channel-v1", 32 bytes
)
```

Once connected, the socket runs a mutually-authenticated handshake before any
frame is trusted. The initiator sends its raw 16-byte session ID, a 1-byte
purpose tag, a 16-byte random `openNonce`, and a 32-byte `token`; the acceptor
verifies the claimed session ID/purpose match what it independently expects
before checking the token, then proves itself back with an `ackProof` the
initiator verifies before treating the channel as active — a bare
unauthenticated acknowledgement was deliberately rejected during design in
favor of this second HMAC proof:

```
token     = HMAC-SHA-256(channelKey, "bridgey-channel-open-v1 " + sessionId + " " + purpose + openNonce)
ackProof  = HMAC-SHA-256(channelKey, "bridgey-channel-ack-v1 "  + sessionId + " " + purpose + openNonce)
```

Every frame after the handshake is independently encrypted (AES-GCM, random
12-byte nonce, 16-byte tag) under `channelKey` — the channel does not rely on
TCP alone for confidentiality/integrity, matching the rest of the protocol's
application-layer encryption posture.

**Framing.** Both the video and input channels share one binary frame format:

```
[4B frameLength][1B version][1B type][8B streamId][8B sequence][8B captureTimestampMs][12B nonce][ciphertext + 16B tag]
```

`frameLength` counts everything after itself and is validated against the
transport's `maxFrameBytes` cap *before* the declared length is read, so a
malicious or corrupted length prefix cannot force an unbounded read. `type`
distinguishes `CONFIG`/`KEYFRAME`/`DELTA`/`KEYFRAME_REQUEST`/`STREAM_RESTART`
(video) from `POINTER`/`KEY`/`TEXT` (input) — the two ranges never overlap.
`sequence` is per-channel and strictly increasing; a frame at or below the
last accepted sequence is silently dropped (replay/reorder), without closing
the connection. A frame that fails to parse, claims an unknown type, or fails
AES-GCM verification closes the channel as a protocol violation.

Input event payloads (before encryption): `POINTER` is `[1B action][4B x
Float32][4B y Float32]` with `x`/`y` normalized 0.0–1.0 (never absolute
pixels, so either side's actual screen resolution is irrelevant to the wire
format); `KEY` is `[4B keyCode][1B action]`; `TEXT` is raw UTF-8 bytes.

**Lifecycle.** Each channel (video, input) is an independent state machine:
`idle → negotiating → connecting → handshaking → active → closing → idle`,
with `failed` reachable from a connect/handshake failure or an unexpected
socket close while active, and an unconditional `sessionReset` event forcing
`idle` from any state — fired whenever the main paired session itself resets,
tearing down any in-progress or active video/input channel alongside it. A
peer-initiated `*.stop` is routed as a normal `stopRequested` event, not a
socket-closed failure.

**Backpressure.** Each direction has its own bounded send queue. For video,
`CONFIG`/`KEYFRAME` frames are never silently dropped; `DELTA` frames may be,
evicting the oldest droppable entry first when the queue is full. For input,
only pointer `MOVE` is coalescible/droppable; pointer down/up, key down/up,
and text are never dropped — the policies differ because a lost video delta
just costs a frame until the next keyframe, while a lost key or click is a
correctness bug from the user's perspective.

### Multi-Mac attention (`attention.report`, `attention.state`, `attention.setting`)

The phone is the only place that decides which Mac its alerts (notifications, calls, Now Playing) go to, the **attention
Mac**. A Mac is a sensor: it reports its own state and, when its user acts on it, a claim; the phone answers with where
the alerts are. A Mac that never reports (an older build) is ranked as before (reachability and the user's actions on it).
Presence of Phase 2 is learned from the first `attention.report`; there is no separate capability key. Authenticity of the
sender comes from the channel (TLS session, or the authenticated BLE link); `e` and `n` below are not authentication.

| Kind | Direction | Over TCP | Over BLE |
|---|---|---|---|
| `attention.report` | Mac → phone | session | `smallControl` |
| `attention.setting` | Mac → phone | session | `smallControl` |
| `attention.state` | phone → Mac | session | `smallControl` |

Each kind goes in one direction only (`BLE_KINDS_MAC_TO_PHONE` / `bleKindsPhoneToMac`); a kind in the wrong direction is
dropped. On TCP the `kind` is outside the encrypted payload, so the receiver requires `payload.k` to equal the envelope kind.
No kind has an ACK; all are state, idempotent. The sender's `deviceId` is always the authenticated channel's, never a field.

`attention.report` (Mac → phone), exact fields, any other field rejects the message:

```json
{ "v": 1, "k": "attention.report", "e": "<16 hex>", "n": 7, "st": "unlocked", "c": "strong", "ch": "<16 hex>" }
```

- `e` is the epoch (random per app run), `n` a sequence number growing within it, **shared with `attention.setting`**. A report
  with a repeated or lower `n`, a retired epoch or an epoch adopted too often (4 per 10 minutes per Mac) is dropped.
- `st` is `unlocked`, `locked` or `away` (asleep, every display asleep, another user's session). A lock alone is `locked`.
- `c` (`strong` or `input`) makes the report a claim and is valid only with `st = unlocked`. A claim is fresh only through a
  challenge: the first report with `c` and no `ch` is the intent; the phone answers with a one-time `ch` in `attention.state`
  (good for 5 s on the phone's clock, at most one per second per Mac), and the Mac repeats the claim with that `ch`. A claim
  from an epoch the phone has not seen is dropped.
- A snapshot (no `c`) is sent when a session or link comes up and on every change of `st`. It never moves the attention Mac.

`attention.state` (phone → Mac): `{ "v": 1, "k": "attention.state", "here": true, "r": "using", "auto": true, "ch": "<16 hex>" }`.
`here` is whether the alerts are on this Mac; `r` (`using`, `fallback`, `call`) only while `here`; `auto` is the phone's setting
(automatic switching); `ch` only as the answer to a claim's intent. It carries no name of another Mac and no time.

`attention.setting` (Mac → phone) is a **request**, never a command: `{ "v": 1, "k": "attention.setting", "e": "…", "n": 8,
"auto": false }` or `…"use": true }`, exactly one of the two (`use` is only ever `true`).

- `auto: true` (turn automatic switching on) applies at once. `use: true` ("send alerts here") is honoured only while
  automatic switching is on, from an unlocked eligible Mac that does not already hold attention, outside a call and outside the
  protection of a choice the user made on the phone; it is never shown as "chosen by the user". Both are limited to 3 per 10
  minutes per Mac; a request that is not honoured is dropped without a reason to the Mac.
- `auto: false` waits for the user on the phone (60 s on the phone's clock, one waiting request per Mac, at most 3 per 10
  minutes per Mac, never offered during a call). The Mac learns the outcome only from an `attention.state` sent when the
  request's time is up (or at once when the user allowed it); a declined and an expired request look the same, also in timing.
- A request uses the epoch the Mac's reports already established; one from an unseen epoch is dropped without adopting it.
- Forget, a lost session or link, or a grant turned off cancels the waiting request.

Rules the phone applies (Android `Attention.kt`): a strong claim moves the attention Mac at once; an input claim (10 s of quiet,
then input in 4 of 6 consecutive seconds) only 60 s after the last change of the attention Mac; the holder's own claims renew its
quiet window at most once per 30 s; at most 3 strong and 6 input switches per Mac per 10 minutes and 6 in all; a call
(`incoming`, `screening`: ringing, may move if the holder is lost; `ongoing`: never) freezes the attention Mac, and claims are dropped
meanwhile; automatic switching off leaves only the fallback and the manual choice. Nothing here grants access: trust, per-feature grants,
direct calls and the single-peer features do not depend on it. Diagnostics hold counts only, never `st`, `e`, `n` or names.
Specification and decisions: the owner's planning notes (multi-Mac attention, Phase 2); tests `AttentionReportsTest`,
`AttentionSettingTest`, `AttentionPhase2Test`, `AttentionReporterTests`.

### Delivery classes (P4) — routing enabled for Media Continuity only (P5)

Every addressed feature message is sent through one path (`send(to:kind:payload:…)` on both
platforms, `PeerDelivery` in `PeerDelivery.swift` / `PeerDelivery.kt`) with a **delivery class**: a
fixed property of the message or of the call, declared by the sending feature.

- `sessionOnly` (default for every existing message): only over the addressed peer's authenticated
  TCP session; if that peer has no connected session, the message is not sent.
- `smallControl`: a small message whose feature has made it idempotent or versioned (for example
  `media.remote.action`, executed at most once per sender and `requestId`, and its
  `media.remote.action.ack`). It declares intent; such a kind leaves the TCP session only when it is
  also on the BLE kind table below (P5: Media Continuity).

Rules (enforced by `PeerDelivery.route` and its tests):
- Only kinds on the enabled list may leave the TCP session. P4 left it empty; **P5 enables
  `media.remote.action`, `media.remote.action.ack` and `media.remote.state`** (see "Media Continuity
  over BLE" below); the **BLE control plane** adds notification post/remove, call actions,
  clipboard, battery and find (see "Notifications over BLE" and "BLE control plane"). Every other
  message goes over the session or is not sent. The TCP wire format is unchanged.
- **One table, per direction:** `PeerDelivery.bleKindsMacToPhone` / `bleKindsPhoneToMac`
  (`BLE_KINDS_MAC_TO_PHONE` / `BLE_KINDS_PHONE_TO_MAC` on Android) is the only list of BLE kinds.
  Each side sends over BLE only its own outgoing direction (`bleSendKinds` / `BLE_SEND_KINDS`), and
  its accepted kinds (`BleWire.macAcceptedMessageKinds` / `PHONE_ACCEPTED_MESSAGE_KINDS`) are the
  other direction. Tests on both platforms pin the same literal strings; a change must update both.
- **The transport decides, not the feature:** a feature declares only the delivery class. `send()` routes
  on one `PeerTransportState` per peer, built in one place (`Pairing.transportState(for:)` /
  `PairingCoordinator.transportState(to)`): whether a BLE link is ready and, Mac only, whether the
  existing session is suspect ("TCP suspect": the phone already talks over its link). The suspect set
  is transport state (`Pairing.sessionSuspect`); media only reports evidence (`peerReachedOverLink`), and
  anything that shows the session or the link is the truth clears it. `PeerDelivery.deliver(transport:)`
  applies the rule: only a `smallControl` kind the link may carry skips a suspect session; everything
  else has no other route and still tries the session.
- **Receive gate:** a message received over the link is dispatched only if its kind is in this side's
  incoming table (`PeerDelivery.acceptsOverLink`; BleWire already drops the rest), then the feature's
  own checks run (target, grant, size, version). The TCP session keeps its own, separate checks
  (session id, message-id replay, decryption); the two are not merged. Payload validation is shared
  per kind across both transports (`MediaRemoteStatePayload.parse`, `MediaRemoteActionAckPayload.parse`
  at most 4 KiB, `parseMediaRemoteAction`).
- One route per message: a connected session always wins; there is no dual-send and no automatic
  fallback. A message for one peer is never delivered to another peer instead.
- A future BLE use must be enabled for one specific kind by its feature, backed by that feature's
  requirements on idempotency, size, ordering and acknowledgement. The Health Engine observes and
  proposes; it has no authority to change a delivery class or a route.
- Not unified (they stay bound to their session by design): pairing, heartbeat, `features.update`,
  replies that must use the session a request came on (clipboard / files acks), file transfers,
  calls, notification commands (`notifications.sync`, `.dismiss`, `.dismissMany`, `.action`),
  video/input channels.

### Notifications over BLE (BLE control plane; off until the user turns it on)

The phone's notification events reach its Mac over the authenticated BLE link when there is no TCP
session; TCP stays primary and its reconciliation stays authoritative. P3 is still required before BLE
is offered more widely.

- **Messages:** `notifications.post` and `notifications.remove` (phone → Mac), on the BLE table of
  both platforms; a call post (`callType` set) included (see "BLE control plane" → Calls).
  `notifications.dismiss` and `.dismissMany` (Mac → phone, the target Mac only) also travel over the
  link (D3, HW 2026-11-17), so a dismissal or Clear All on the Mac is not lost while there is no session.
  `notifications.sync` and every non-call `.action` stay on the session.
- **Route:** `PeerDelivery`, one route per message: the target's connected session, else its BLE link,
  else not sent; never both, never another Mac. All notification messages of the phone go through one
  ordered queue and, on TCP, through the session's own outbox (a sync never overtakes a post).
- **Target:** the MD-9 target. Without a session, only the explicitly **preferred** Mac can be the
  target, and only while it has an authenticated BLE link, it took notifications in its last session
  (capabilities exist only with a session, so they are persisted per trusted device; Forget and a QR
  replacement remove them, an untrusted or unreadable record is dropped at load - D1) and this
  phone still grants them. A routed-only or any other trusted Mac never gets notifications
  over BLE. When the target becomes reachable over a new link, the phone re-posts its eligible
  notifications silently (`resync: true`) over the link once; the `notifications.sync` follows only on
  the next TCP session (the existing reconciliation).
- **BLE form of a post:** no `applicationIcon`; empty `actions` and no audio routes (they need the
  session) - except a call post, which keeps them; `text`, then `title`, shortened to the longest prefix that fits the 8 KiB plaintext limit
  (deterministic, never a split surrogate pair; no fragmentation); then padded with spaces in an ignored
  `pad` field to 1, 2, 4 or 8 KiB so the frame length does not reveal the content length.
- **Mac:** accepts them over the link only while it shows that phone's notifications (with a session:
  `notificationMirror` offered; without one: the phone took notifications in its last session and this
  Mac still grants them), with the same validation as over TCP (`RemoteNotificationPayload.parse`,
  `NotificationReferencePayload.parse`); a call post drives the call card as over TCP. Arrival over the link marks an existing TCP session to that phone as suspect.
- **Dismissals over the link (D3):** without a session, a notification dismissed or cleared on the Mac
  goes to the phone as `notifications.dismiss` / `.dismissMany` over its link when the phone took
  notifications in its last session and this Mac grants them. The phone applies them with the TCP
  checks without the envelope: this phone grants notifications to the sender and the sender is the
  notification target (BCS-2 rule). Each `.dismissMany` part fits one BLE message (at most 256 ids and
  8 KiB). Clear All detection, which rides a notification phone's session heartbeat, runs on its own
  10 s beat while only BLE-linked notification phones exist, re-seeded after the same 60 s settling.

### BLE control plane (off until the user turns it on)

Small control and state messages of existing features use the same model as notifications: the
feature declares `smallControl`, `PeerDelivery` picks the peer's usable TCP session, else its
authenticated BLE link, else nothing; one transport per message, no dual-send. No new kinds, no new
wire format on TCP. Large data (files, screen, audio, KVM input) stays TCP-only. P3 is still required
before BLE is offered more widely. Code: `BleControlPlane.kt` / `BleControlPlane.swift`.

- **Eligibility over the link alone** (`linkOffered`): no session to that peer, an authenticated link,
  the peer took the feature in its **last session** (`LinkCapabilities`: a session's capabilities are
  gone with it, so they are persisted per trusted device (D1); the next `features.update` replaces
  them, Forget and a QR identity replacement remove them, a record of an untrusted device or one that
  does not decode is dropped at load, and a session that has already ended no longer records them) and
  this side still grants it. A session always decides when it exists.
- **Feature state over the link** (`features.link`, both ways, PROD-36): the plaintext of
  `features.update` (`{"version":1,"features":{…}}`), sent by each side when a link to a trusted peer
  without a session comes up and whenever its local grants change while only the link is up. Accepted
  only from a trusted peer without a session, validated as `features.update` (version 1, every feature
  a boolean; one a legacy peer may omit counts as off; anything else is dropped, never recorded) and
  written to `LinkCapabilities` like a session's. A session's `features.update` always wins. Before
  this a link knew only the last session's state: none after a fresh pairing on another network, and
  a grant changed while only the link was up never arrived. `features.update` itself stays TCP-only.
- **Hotspot address over the link** (`net.hotspot`, phone to Mac only, HOTSPOT 2026-12-25): `{"addresses":[…]}`, at most 4
  private IPv4 addresses of the phone's own hotspot (interfaces that are up and belong to no Android Network, or only to a
  local one: Android 15+ registers the hotspot as a `LOCAL_NETWORK`); an empty list
  says it is off. Sent when a link comes up and when tethering changes, whatever the session does, so it is never taken as
  evidence that a session is dead. Only canonical dotted quads pass (no sign, no leading zero), so the Mac dials exactly
  what it checked. The Mac keeps it per trusted phone and puts an announced address FIRST in the reconnect rotation (before the
  discovered endpoints, which on the hotspot can name the phone's address on another network) when this Mac has an IPv4 address
  in the same /24 on a non-tunnel interface; a new address, or joining that subnet, is tried at once. It is dropped 10 minutes
  after the phone's link went away and after 3 permanent refusals there, until the phone announces again; the retries then go on to the
  remaining endpoints. A dial to one is never
  remembered as the last endpoint, and its refusal neither counts as "forgotten there" nor stops the retries: anything may
  answer at that address, and tls.auth admits only the paired phone. Android does not advertise the service into its own
  hotspot, which is why this exists.
- **Suspect session (both platforms):** a peer whose message arrives over its link while a session to
  it still exists marks that session suspect; link kinds then skip it (no ack into a half-dead TCP).
  Anything over the session, the session ending or the link going clears it.
- **State across a TCP loss:** pending clipboard sends, Find state and the call card end only when
  neither the session nor the link to that device remains.
- **Calls (signalling only, no audio):** the live call path stays the notification one. Phone → Mac: the
  call post (`notifications.post` with `callType`, keeping its actions and routes) and its
  `notifications.remove`, to the notification target (the attention Mac, over its link alone too). Mac →
  phone: `notifications.action` over BLE **only for the current call card** (answer / decline / hang up;
  never a reply); the phone accepts it over BLE only from the target Mac (BCS-2), with the
  notifications grant, and only for a notification it currently forwards as a call. Audio stays on the
  phone. `calls.state` / `calls.action` stay unused (no producer). Known: action tokens are not bound to
  one call instance (CALL-1); over BLE the link sequence prevents replay, a late delivery is still
  possible.
- **Clipboard** (`clipboard.update`, `.rich`, `.ack`, `.rejected`, both ways): over BLE the plaintext is
  `{"messageId": "<the TCP envelope id>", "body": "<the TCP plaintext as UTF-8>"}` (empty body for
  ack/rejected), because a link message has no envelope. Only what fits one BLE message (8 KiB) goes
  over the link; a larger clipboard (the 32 KiB limit stays) is refused locally with "too large to send
  over Bluetooth". A retry with the same id is acknowledged again, never applied twice (bounded per
  sender). Sender and grant checks as over TCP; the reply (ack/rejected) goes through `PeerDelivery`.
- **Battery** (`battery.update`, both ways): latest state wins; sent on change, forced when a link to a
  peer without a session comes up; accepted with the local battery grant.
- **Find** (`find.start`, `.stop`, `.started`, `.stopped`, both ways): same state machine and grant as
  over TCP (`find.start` needs the Find grant); a ringing request survives a TCP loss while the link is
  up and ends when both are gone.

### Media Continuity over BLE (P5; BLE off until the user turns it on)

When the phone and its media Mac have **no TCP session** but an **authenticated BLE link to the same
device** exists, Media Continuity continues over that link. Development only: BLE stays off by
default, and **P3 (SIGMA-I-style handshake + rate limiting) is required before BLE is offered more
widely**.

- **Messages:** only `media.remote.action` (Mac → phone), `media.remote.action.ack` and
  `media.remote.state` (phone → Mac). On the link they travel as the sealed message
  `{"t":"msg","kind":"<kind>","p":"<the same JSON plaintext the TCP session would encrypt>"}`; TCP
  messages are unchanged. Both ends enforce the kind list (sender: `PeerDelivery`; receiver: the
  accepted kinds of `BleCentral` / `BlePeripheral`). At most 8 KiB of plaintext per message.
- **Transport choice:** the TCP session whenever the addressed device has one; otherwise its BLE
  link; otherwise not sent. Never both, never another device.
- **Size:** a `media.remote.state` that does not fit drops only `artwork` (`artworkHash` stays: the
  Mac shows its cached artwork, or none); the next TCP resync sends the artwork again. Anything else
  that does not fit is not sent.
- **Commands and acks:** `requestId` is executed at most once per sending Mac (P1), whichever
  transport delivers it; a repeat gets the first ack again. The ack returns the way the command came
  (session or link). The Mac never retries a command; a new attempt is a new `requestId`.
- **Target (MD-10), phone:** a Mac that was a media candidate over TCP stays a candidate while its BLE
  link is authenticated; a link alone never makes a Mac a candidate. The target is the attention Mac
  (as for notifications) while it is a candidate; a TCP outage with the link up moves nothing. Each
  change of path (TCP ↔ BLE, new link) sends one fresh state.
- **Player, Mac:** when the phone's TCP session ends, its player is kept ("held", at most one
  phone) only if its media flowed over that TCP session, its BLE link is authenticated and media is
  still allowed here. Media over BLE is accepted only from the held phone while its player is still
  shown. The hold ends when the link ends without TCP (the player is released as MD-10 does today),
  when the player is reset or another phone's TCP state takes it over, when media is turned off here,
  or when the phone is forgotten.
- **Media turned off on the phone while only the link holds a Mac:** that Mac gets one "no session"
  state over the link (`features.update` cannot travel over BLE). Commands over BLE run one at a time
  in arrival order, as over TCP.
- **Freshness:** a state is evidence only when it was **applied** (newer `generation`/`sequence`), not
  when it was merely received. `PeerReachability` reports media `verified` from the current TCP
  session, or - without a session - from a state applied over the current BLE link.

### BLE link (`ble.link.v1`) — transport foundation, off until the user turns it on

Status: implemented on both platforms behind a flag that is **off by default**: the user turns it on in the
setup guide or in Settings (Android `transport.ble.enabled` in `telun.settings`; macOS
`settings.transport.ble.enabled`). Android 12+ needs the runtime "Nearby devices" permission
(`BLUETOOTH_ADVERTISE`, `BLUETOOTH_CONNECT`); without it the app shows a "Nearby devices — Allow" card,
and a grant starts BLE at once, without a restart (D2). The traffic routed over it is Media Continuity (P5) and the
BLE control plane (notifications, call signalling, clipboard, battery, find; see "Delivery classes",
"Notifications over BLE", "BLE control plane" and "Media Continuity over BLE" above); TCP is unchanged.
Code: `android/.../BleTransport.kt`, `BlePeripheral.kt`, `BleLinkLimits.kt`;
`macos/.../BleTransport.swift`, `BleCentral.swift`, `BleLinkLifecycle.swift`.

A BLE link is an additional authenticated channel to an **already trusted** device. It is not a
session: it never enters `PeerSessionManager`, never negotiates features and never pairs. Trust,
identity keys and primitives are the production ones of a trusted reconnect.

- **GATT:** the phone is the peripheral and advertises only service
  `8f700001-bbf7-48b7-b961-96ea99d3934c` (no device name). The Mac writes its byte stream to
  `8f700002-…` (write without response); the phone notifies its stream on `8f700003-…`. Each stream is
  a sequence of frames `u32 big-endian length || payload`, chunked to at most 512 bytes per ATT value.
  Payload byte 0: `0x00` handshake JSON, `0x01` sealed. Before authentication a frame is at most
  2 KiB, after it 16 KiB.
- **Handshake** (Mac = initiator, phone = responder; `linkId` is a fresh UUID chosen by the Mac):
  1. `ble.offer {v: 1, linkId, deviceId, publicKey}` — ephemeral P-256. The phone refuses an unknown
     `deviceId` before any key work.
  2. `ble.answer {v, linkId, deviceId, publicKey, identityKey, proof, signature}`.
  3. `ble.confirm {linkId, deviceId, identityKey, proof, signature}`.
  4. The phone sends the first sealed message `{"t":"ready"}`; the Mac uses the link only after it.

  `key = pairingMaterial(ECDH, sessionId = linkId)` (`bridgey-pairing-v1`);
  `proof = confirmationProof(key, linkId, ownDeviceId, ownIdentityKey)`;
  `signature` = identity ECDSA over
  `"bridgey-ble-auth-v1" \0 linkId \0 macId \0 phoneId \0 macEph \0 phoneEph` — the shape of the
  session transcript `bridgey-auth-v1`, with its own label so neither can stand in for the other.
  A presented identity key must **equal** the pinned one; trust is re-read at the confirm.
- **Channel:** `ChannelSecurity.deriveChannelKey(key, linkId, "ble", "i2r" | "r2i")`; a sealed payload is
  `0x01 || nonce(12) || AES-GCM(u64 sequence || JSON)`. The sequence starts at 0 per direction and must
  be exactly the next one: a replayed, reordered, dropped or tampered frame closes the link.
- **Messages (B1):** `ready`, `ping {n}` (Mac, every 5 s) and `pong {n}`. Unknown types are ignored. A
  link silent for 15 s is closed.
- **Limits:** the phone admits at most 4 BLE connections, closes one that has not authenticated within
  10 s and keeps one authenticated link per deviceId (a newer one replaces the older). When all slots
  are taken, a newcomer evicts the oldest unauthenticated connection that is at least 3 s old; an
  authenticated one is never evicted. Outgoing queues are bounded (128 chunks); a frame is queued
  whole or refused.
- **Lifecycle:** the Mac makes one attempt at a time with the existing `reconnectDelay` backoff, waits
  while Bluetooth is off and drops every link on system sleep (no attempt until wake). The phone
  restarts its GATT server only on a Bluetooth adapter off → on transition.
- **Diagnostics:** category `ble` (`started`, `unavailable`, `available`, `bluetooth`,
  `connection_opened`, `connecting`, `auth_started`, `authenticated`, `peer_rejected`, `auth_failed`,
  `auth_timeout`, `connection_limit`, `connection_evicted`, `link_replaced`, `link_lost`, `link_silent`, `connection_closed`,
  `transport_error`, `queue_full`, `reconnect_*`, `sleep_suspended`, `wake_resumed`, `link_test`).
  `session` is the first 8 characters of `linkId`; never a Bluetooth address or a payload.

## Compatibility

Adding optional fields or message types is backward compatible. Changing field
meaning, authentication, or required behavior requires a new capability or
major version. JSON is a codec behind the envelope model; a future protobuf
codec must preserve IDs, types, correlation, and negotiated semantics.
