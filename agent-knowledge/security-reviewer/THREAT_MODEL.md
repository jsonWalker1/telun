# Bridgey threat model

Built with the four-question method (OWASP Threat Modeling Cheat Sheet, CC BY-SA 4.0): what are we
working on, what can go wrong, what do we do about it, did we do a good job.

## 1. Assets
| Asset | Where |
|---|---|
| Identity private keys | Mac Keychain (software key), Android KeyStore |
| Trust pins (deviceId → identity key) | Mac Keychain registry; Android SharedPreferences |
| Session keys, channel keys | memory, per session |
| User content in transit | notifications, clipboard, files, photos, call state, media state, links |
| Control authority | answer/decline calls, media commands, input injection (KVM), screen share |
| Privacy metadata | device names, stable TXT id, network addresses, diagnostics |

## 2. Trust boundaries
1. LAN ↔ device: Bonjour/NSD adverts and TCP sockets (unauthenticated until the handshake).
2. BLE radio ↔ phone GATT service.
3. Authenticated session ↔ feature handlers (authorization per device and feature).
4. Bridgey ↔ OS (permissions: notification listener, accessibility, event taps, screen recording).
5. Bridgey ↔ local user/apps (files, logs, exports, clipboard, intents).
6. Screen ↔ observer (codes and QR shown on screen).

## 3. Attacker models (name one per finding, with what it already has)
1. **Nearby network attacker**: same LAN; discover, connect, replay, reorder, drop, inject TCP and mDNS.
2. **Nearby radio attacker**: any BLE device in range; scan, connect, write frames, hold slots, replay.
3. **Malicious or compromised paired peer**: valid keys; hostile but well-formed messages;
   impersonates another device; acts on another peer's state.
4. **Local unprivileged app or user**: reads world-readable files, logs, exports, broadcasts, clipboard, IPC.
5. **Forgotten or revoked device**: must lose all access immediately.
6. **Observer with visual or screen access**: sees or records the screen (shoulder surfing, an app with
   screen-recording permission, screen sharing, a photo); cannot touch the device. Relevant to SAS codes,
   QR pairing secrets and notification previews.

## 4. STRIDE applied to Bridgey
| STRIDE | Typical Bridgey question | Known IDs |
|---|---|---|
| Spoofing | Can an unpinned key be accepted? Can a deviceId be claimed before proof? | SV2-F1, SV2-F9, case-variant ids |
| Tampering | Are kind, sessionId, messageId and sequence authenticated? | SV2-F3, F5, F6 |
| Repudiation | (Low relevance: single owner.) Diagnostics must still be truthful | — |
| Information disclosure | Content in logs/exports; identity revealed before peer authenticates; TXT tracking | SV2-F7, Visibility |
| Denial of service | Slots, queues, prompts, timeouts held by an attacker | SV2-F8, F14, F15 |
| Elevation of privilege | Trusted peer acting on another peer's state; new device gets all features; input injection | MD11-F8, KVM |

## 5. Out of scope (state it when relevant)
A fully compromised OS or root on either device; physical extraction of Keychain/KeyStore; supply-chain
attacks on dependencies (CodeQL and Dependabot cover part of this, see `docs/security-testing.md`).
