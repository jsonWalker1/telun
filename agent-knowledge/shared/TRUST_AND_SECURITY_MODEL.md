# Trust and security model (summary)

Authoritative sources: `ARCHITECTURE.md` §Security distinctions, `SECURITY.md`, `docs/protocol.md`,
`docs/SECURITY_STATUS.md` (finding register; read-only for agents). Checked 2026-11-01.

## 1. Concepts
| Concept | Bridgey meaning | Where |
|---|---|---|
| Identity | P-256 signing key + random UUID `deviceId`. Mac: software key in Keychain (not Secure Enclave). Android: AndroidKeyStore | IMPLEMENTED; SECURITY_STATUS §B |
| Trust | A pinned identity key per `deviceId` (Mac: Keychain-backed registry; Android: SharedPreferences) | IMPLEMENTED |
| Presence | Unauthenticated claims from Bonjour/NSD (name, id, endpoints) | IMPLEMENTED |
| Authorization | Per-feature, per-device switches; a newly trusted device gets every globally enabled feature (MD11-F8, open decision) | IMPLEMENTED; policy OPEN |

## 2. Pairing security vs session record security — keep separate
- **Pairing** (first contact) establishes trust: today a six-digit code compared by the user (SAS).
  Weakness: the code can be ground by an active attacker (SV2-F1, High, OPEN). QR Pairing v1 is the
  planned fix (SPECIFIED only).
- **Trusted reconnect** proves the pinned identity with an ECDSA signature over a transcript with fresh
  ephemerals (IMPLEMENTED). Its session state machine is gated by `HandshakeGate` (SV2-F12 fixed in
  `189462f`).
- **Session record layer** protects messages after the handshake: one AES-GCM key for both directions
  (SV2-F4), `messageId`/`kind` outside the AEAD (SV2-F3/F5), some plaintext control messages. OPEN;
  record layer v2 is the direction.
- A fix in one layer does not fix the other. QR v1 hands over to the v1 record layer, so F3–F5 remain
  after QR (maintainer decision recorded in the QR spec §0).

## 3. Forget and revocation
- Forget is **local only** (MD11-F2). The other side keeps its pin and may keep dialing; the
  forgetting side then sees an unsolicited code prompt (MD11-F1). No revocation protocol, no identity
  rotation (SV2-F11).
- A forgotten or revoked device must lose all access immediately on the forgetting side.

## 4. Current security posture (honest statement)
Bridgey is **not secure against an active attacker on the LAN** today (SECURITY.md:31–36,
SECURITY_STATUS §A). No human cryptographic review has taken place. AI reviews are not audits.

## 5. Privacy rules
- Diagnostics, exports and logs never contain IPs, hostnames, SSIDs/BSSIDs, notification or clipboard
  content, file names; identifiers only as short prefixes (`README.md` "Diagnostics without content").
- Known privacy gap: Bonjour TXT carries a stable `id` and the device name, enabling tracking across
  networks (`ARCHITECTURE.md` §Visibility).
- Clipboard and notification content leave the phone only to the trusted peer the user addressed.

## 6. Permissions (Android manifest, 2026-11-01)
Declared include: INTERNET, ACCESS_NETWORK_STATE, CHANGE_WIFI_MULTICAST_STATE, WAKE_LOCK,
REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, POST_NOTIFICATIONS, FOREGROUND_SERVICE (+ CONNECTED_DEVICE,
MEDIA_PROJECTION, DATA_SYNC), CALL_PHONE, READ_PHONE_STATE, ANSWER_PHONE_CALLS, READ_MEDIA_IMAGES/VIDEO,
RECEIVE_BOOT_COMPLETED, SYSTEM_ALERT_WINDOW, ACCESS_NOTIFICATION_POLICY, WRITE_SECURE_SETTINGS (see
manifest comment), plus a notification listener and an accessibility service (KVM). macOS: Local
Network, Notifications, optional Accessibility (media keys), Input Monitoring / event taps (KVM),
Screen Recording (screen share). **Any new permission needs the user's explicit approval.**
