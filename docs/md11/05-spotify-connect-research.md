# MD-11 / 05 — Research: Spotify Connect (discovery, identity, connectivity)

Research only, sources checked 2026-10-13. **[F]** documented fact, **[C]** our conclusion,
**[H]** hypothesis.

## 1. How Spotify Connect works (evidence)
- **[F] Two discovery paths:** local ZeroConf — mDNS `_spotify-connect._tcp`, TXT `CPath=<path>`,
  then HTTP `getInfo` returning `deviceID`, `remoteName`, `publicKey`, `version`, `availability`, …
  ([ZeroConf API](https://developer.spotify.com/documentation/commercial-hardware/implementation/guides/zeroconf));
  and account-based — a device logged in with the same account appears without working ZeroConf
  ([Connect Basics](https://developer.spotify.com/documentation/commercial-hardware/implementation/guides/connect-basics)).
- **[F] Advertised ≠ reachable:** the FAQ lists separately "does not announce correctly over
  mDNS", "HTTP server cannot accept requests on the announced IP", "invalid getInfo"; with several
  addresses (IPv4 + IPv6) the app tries both and uses the first that works ([FAQ](https://developer.spotify.com/documentation/commercial-hardware/implementation/faqs)).
- **[F] Identity layers:** account (`userName` + encrypted `blob` in `addUser`); device
  (`unique_id`, e.g. MAC, must stay stable across reboots or stored credentials become invalid);
  endpoint (IPs from mDNS); active device (only the device that received
  `kSpPlaybackNotifyBecameActive` plays; Web API `is_active`). Web API device id is "persistent to
  some extent … not guaranteed" ([devices](https://developer.spotify.com/documentation/web-api/reference/get-a-users-available-devices)).
- **[F] Login:** confirm login before answering `addUser`; persist only the resulting
  `credentials_blob`; on reboot log in with it.
- **[F] Connection events:** `kSpConnectionNotifyDisconnect`, `Reconnect`, `TemporaryError`,
  `LoggedIn`, `LoggedOut` ([API reference](https://developer.spotify.com/documentation/commercial-hardware/implementation/reference/3.199));
  every ZeroConf response carries `status`, `statusString`, `spotifyError`, `responseSource`.
- **Not public:** cloud reconnect timing/backoff, IP-change handling mid-session, how long a gone
  device stays listed.

## 2. Differences vs Bridgey
| Area | Spotify [F] | Bridgey [code] |
|---|---|---|
| Discovery vs reachable | HTTP check after mDNS; three failure kinds | presence = mDNS snapshot; no "discovered but unreachable" |
| Multiple addresses | tries all, first wins | Android takes `hostAddresses.firstOrNull()`; Mac dials hostname |
| Outside LAN | via cloud (same account) | LAN only (by design) |
| Identity | stable `unique_id` | stronger: pinned key per `deviceId`, mismatch rejected |
| Error origin | `responseSource`, `spotifyError` | `LinkReason`, no origin |
| Temporary error vs disconnect | separate | only disconnect (SUSPECT exists in POC-1) |
| Active device | `is_active` | per-feature target Mac (MD-9/10) |

## 3–4. What to adopt and where
| Layer | Item |
|---|---|
| Core / Connectivity | try all advertised addresses (first wins); drop stale endpoints; keep identity separate from endpoint |
| Diagnostics | `lastDiscoveredAt` / `lastReachableAt`; address kind & count (no addresses); error origin local/peer/network; short incident history (last N); temporary error vs disconnect |
| Health Engine | SUSPECT vs DEAD, probe, alternative address / discovery restart, health score |

## 5. Top opportunities
1. Try all advertised addresses on Android. 2. "Discovered but unreachable" state. 3. Incident
history with error origin and address kind.

## 6. To verify
- **[H]** Does Android NSD report several addresses for the Macs (IPv4/IPv6, link-local)?
- **[H]** Does `NWConnection` with a hostname race addresses (Happy Eyeballs) in our case?
- Black-box Spotify observation on own devices (`dns-sd -B _spotify-connect._tcp`, `getInfo`,
  re-appearance time after Wi-Fi toggle) — observation, not proof of internals.
- How often a stale endpoint is used after a roam (Diagnostics V1 + address kind).
