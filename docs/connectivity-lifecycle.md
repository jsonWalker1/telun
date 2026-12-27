# Connectivity lifecycle

How a Mac and a phone find each other, connect, notice that the connection died and connect again. This page describes
the behaviour as implemented; it is the reference for the connection code on both platforms and the source for the
user-facing pages (website, FAQ). Protocol details: `docs/protocol.md`; TLS and `tls.auth`: `docs/architecture/security/tls13/`.

## Parts

| Part | Mac | Android |
|---|---|---|
| Discovery (mDNS/Bonjour) | `core/presence/macos/Discovery.swift` | `platform/android/discovery/.../NsdDiscoveryService.kt` |
| Who dials, when | `ReconnectPlanner` (`DeviceCore.swift`), `Pairing.swift` `scheduleReconnect` | `ReconnectPlanner` (`DeviceCore.kt`), `PairingCoordinator.kt` `scheduleReconnect` |
| TLS control connection | `core/connection/macos/TlsControlTransport.swift` | `core/connection/android/TlsControlTransport.kt` |
| Attempts and sessions | `TlsConnectionRegistry.swift` | `TlsConnectionRegistry.kt` |
| Timing rules (pure, tested) | `core/connection/macos/ReconnectTiming.swift` | `core/connection/android/ReconnectTiming.kt` |
| Bluetooth link (fallback) | `platform/macos/ble/BleCentral.swift`, `BleLinkLifecycle.swift` | `platform/android/ble/BlePeripheral.kt` |
| App start | `TelunApp.swift` → `PairingCoordinator.init` | `TelunApplication.onCreate`, `BootCompletedReceiver`, `TelunConnectionService` |

## Flow

```
start ─▶ discovery ─▶ dial (lower device id) ─▶ TCP ─▶ TLS 1.3 + ALPN telun/1 ─▶ tls.auth ─▶ registry ─▶ session
                                                                                                          │
   ◀──────── backoff 1, 2, 4 … 30 s (+ up to 1 s jitter) ◀──── session or attempt ended ◀── heartbeat ──┘
```

1. **Start.** The Mac starts Bonjour (browse and publish), the BLE central and the TLS listener on port 42458. The phone
   starts from the app, after a reboot or after an app update (`BOOT_COMPLETED`, `MY_PACKAGE_REPLACED`) when Telun is on
   and the user is the device's primary user; it registers a network callback, the BLE peripheral, the TLS listener and NSD.
2. **Discovery.** Each side keeps the trusted peers it currently sees and their addresses. Only the side with the lower
   device id dials from discovery, so two dials do not race. A side that sees a trusted peer which does not connect within
   35 s dials it once anyway (peer-dials fallback, on the Mac and on the phone). A phone that runs a hotspot tells its Macs the hotspot address over
   the authenticated Bluetooth link (`net.hotspot`); a Mac inside that subnet dials it first. A peer that shows up at a
   new address is dialled there at once, even while a retry aimed at its old address is pending. On the Mac a failed
   browse, resolve or publish is tried again, and a resolve that ends after its service was removed is ignored.
3. **Dial.** At most one dial per device at a time. TCP connect has 5 s. Every attempt, dialled or accepted, that is not
   authenticated 15 s after it started is abandoned (on Android counted from the TCP connection), so a stalled handshake
   never blocks the device's next dial.
4. **Listener admission.** Every accepted TCP connection is admitted before any TLS work: at most 64 pending connections
   in total and 8 per source, and at most 20 new connections per source in 10 s (40 for a source that authenticated before).
   A refused connection is closed at once; a flood is recorded once per 10 s, not per connection.
5. **Authentication.** TLS with a throw-away certificate, then `tls.auth` proves the device identity (hello 2 s, whole
   exchange 5 s). The registry checks the pin, revocation and trust generation and decides between two connections to the
   same device (`ConnectionArbitration`).
6. **Session and heartbeat.** Both sides ping after 10 s without traffic. A peer that answers heartbeats is declared gone
   after 30 s of silence, one that never answered a heartbeat after 90 s. On Android the expiry runs on its own watchdog, independent of the session's reads and writes, so
   a write stuck on a dead link cannot keep the session looking connected; an expiry counts only if it still holds a second
   later (right after the CPU wakes from Doze the reader may not have delivered what arrived), and closing the socket never
   blocks the teardown that schedules the reconnect.
7. **End and reconnect.** A transient end (network, timeout, closed by the peer, heartbeat) is retried per device with a
   backoff of 1, 2, 4, 8, 16 and then 30 s, plus up to 1 s of jitter, without a limit on attempts. On the phone a session
   that lived at least 30 s is redialled at once with a fresh backoff; a shorter one keeps its backoff. A permanent end (no pin,
   revoked, pin changed) is not retried. A dial that never reached the phone makes the Mac resolve the phone's Bonjour
   service again, because Android picks a new mDNS hostname after a network change and the browser does not report it.
8. **Network change and wake.** The phone closes the sessions that ran over the default network when it is lost
   (debounced 3 s; a session over its own hotspot stays) and
   restarts NSD when a network becomes available. When the Mac wakes or joins another network it pings each connected
   phone and ends a session that does not answer within 5 s, dials each paired phone without a session at once (the
   backoff count is kept), retries at once a phone whose hotspot subnet it has just joined, and looks for the Bluetooth
   link at once.
9. **Bluetooth.** Independent of TCP: the Mac keeps one BLE link per trusted phone with its own backoff (after ten failed
   attempts every 120 s) and sleep/wake handling; a phone's TCP session ending, a link ending or a network change makes
   it look for a missing link at once; the phone advertises and, when a start of advertising fails, tries again after 2, 4, 8 … 60 s for as long as
   Bluetooth is on. Over the link go the control plane (notifications, calls, hotspot announcements) when TCP is down.

## Timing

| Rule | Value | Where |
|---|---|---|
| TCP connect | 5 s | both transports |
| Attempt deadline (not authenticated) | 15 s | Mac `dialDeadline`, Android `ATTEMPT_DEADLINE_MILLIS` |
| TLS handshake read (Android) | 10 s per read | `HANDSHAKE_TIMEOUT_MILLIS` |
| `tls.auth` hello / exchange | 2 s / 5 s | `TlsAuthLimits` |
| Listener admission | 64 pending, 8 per source, 20 (known 40) per source in 10 s | `TlsAuthLimits`, `ListenerAdmission` |
| Heartbeat interval | 10 s | both |
| Heartbeat timeout | 30 s; 90 s for a peer that never answered one | `heartbeatExpired` |
| Immediate redial after a loss (Android) | session lived ≥ 30 s | `SHORT_SESSION_MILLIS` |
| TLS listener restart (Mac) | 1, 2, 4 … 30 s | `listenerFailed` |
| Reconnect backoff | 1, 2, 4, 8, 16, 30 s + 0–1 s jitter | `reconnectDelay(Millis)` |
| Peer-dials fallback | 35 s | Mac `peerDialsFallbackGrace`, Android `PEER_DIALS_FALLBACK_GRACE_MILLIS` |
| Session check after wake or network change (Mac) | 5 s | `sessionProbeTimeout` |
| BLE link search (Mac) | backoff, after 10 failures 120 s; at once on a sign | `BleLinkAcquisition`, `lookNow` |
| Network loss debounce (Android) | 3 s | `shouldActOnNetworkLoss` |
| Hotspot address | dropped after 3 refusals or 10 min without a link | `hotspotRefusalLimit`, `hotspotLinkGrace` |
| BLE advertising retry (Android) | 2, 4, 8, 16, 32, 60 s | `bleAdvertiseRetryDelayMs` |

## Reliability changes

Fixes from the connectivity lifecycle audit of 2026-12-26 (branch `fix/connectivity-p0`). Each item names what users saw.

- **A dead connection on the phone is noticed in about 30 s again.** The phone's heartbeat used to be decided by the same
  loop that writes to the connection; a write stuck on a dead Wi-Fi link held it, and the phone showed the Mac as
  connected for up to about 15 minutes. The expiry now runs on its own watchdog.
- **The Mac finds the phone again after the phone changes network.** Re-resolving the phone's Bonjour service after a
  failed dial had stopped running when the connection moved to TLS; the Mac kept dialling the phone's old hostname.
- **Telun on the phone comes back after an app update**, not only after a reboot. It also no longer tries to start in a
  work profile or for a secondary user, where Android would stop the app.
- **A stalled connection attempt never blocks reconnecting.** Every attempt, on both devices, has a 15 s deadline.
- **Other devices on the network cannot exhaust the connection listener.** Connections are admitted per source before any
  TLS work, and an error accepting connections no longer spins the phone's CPU.
- **The phone stays visible over Bluetooth** when Android fails to start advertising: it tries again with a backoff.

Second round (P1, branch `fix/connectivity-p1`):

- **The phone connects to a Mac that cannot reach it.** Only the device with the lower id used to dial; when the Mac could
  not reach or see the phone, both waited. The phone now dials a Mac it sees after 35 s, as the Mac already did.
- **After waking or switching networks the Mac reconnects in seconds.** It used to keep a dead connection until the 30 s
  heartbeat and then wait out the backoff; now it checks each connection within 5 s and dials at once.
- **Bluetooth fallback and the phone's hotspot come back without a two-minute wait.** After repeated failures the Mac looked
  for the Bluetooth link only every 120 s, even right after the Wi-Fi connection dropped; it now looks at once when that
  happens.
- **A phone at a new address is reached at once**, not after the rest of a retry aimed at its old one.
- **The Mac's listener and discovery recover by themselves**: a failed listener, browse, resolve or publish is retried, and a
  late answer about a phone that already left no longer brings back a ghost with an old address.
- **Losing mobile data no longer drops a session over the phone's hotspot.**
- **A Mac that closes the connection right after it starts cannot make the phone redial in a tight loop**, and a connection
  that goes dark before its first heartbeat now expires on the Mac too.

Third round (P2, branch `fix/connectivity-p2`):

- **No addresses or device names in system logs.** Connection lines in the macOS unified log and Android logcat name the
  kind of address and a short device id only; the diagnostics export was already redacted.
- **Quitting Telun on the Mac tells the phone at once**: the listener, discovery and Bluetooth stop, so the phone does not
  keep retrying a Mac that is gone.
- **Turning Telun off on the phone really stops it listening**, and nothing that finishes connecting afterwards becomes a
  session.
- **Reconnecting never stops by itself**: a dial that could not even start is retried, and an error inside one connection
  can no longer leave the device marked as "connecting" for good.
- **Discovery on the phone no longer brings back a Mac's old address** after a network change.
- **Less work on a busy Bluetooth stack**: a busy send is retried with a short backoff instead of 200 times a second.
- **Disconnect means disconnect.** A device you disconnect (on the Mac or the phone) stays disconnected until you connect it
  again or restart Telun; before, it was back within seconds.
- **The phone's listener and the admission limits recover and stay fair**: a failed listener on the phone is reopened, and a
  flood of unknown devices can no longer take the last connection slots a paired device needs.

