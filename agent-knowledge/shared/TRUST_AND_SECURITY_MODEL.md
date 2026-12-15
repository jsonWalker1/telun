# Trust and security model (summary)

Authoritative sources: `ARCHITECTURE.md` §Security distinctions, `SECURITY.md`, `docs/protocol.md`,
`docs/SECURITY_STATUS.md` (finding register; read-only for agents). Checked 2026-11-01; §2–3 updated 2026-12-15.

## 1. Concepts
| Concept | Bridgey meaning | Where |
|---|---|---|
| Identity | P-256 signing key + random UUID `deviceId`. Mac: software key in Keychain (not Secure Enclave). Android: AndroidKeyStore | IMPLEMENTED; SECURITY_STATUS §B |
| Trust | A pinned identity key per `deviceId` (Mac: Keychain-backed registry; Android: SharedPreferences) | IMPLEMENTED |
| Presence | Unauthenticated claims from Bonjour/NSD (name, id, endpoints) | IMPLEMENTED |
| Authorization | Per-feature, per-device switches; a newly trusted device gets every globally enabled feature (MD11-F8, open decision) | IMPLEMENTED; policy OPEN |

## 2. Pairing and transport (since TLS step 5, `feature/tls-clean`, 2026-12-14)
- **Transport:** TLS 1.3 only, port 42458, ALPN `telun/1`. The peers authenticate with their identity keys over the
  TLS exporter (`tls.auth`); `TlsConnectionRegistry` checks pin, trust generation and identity key on every
  message (use gate). Spec: `docs/architecture/security/tls13/wire.md`. The V1 ECDH handshake, `HandshakeGate`,
  `RecordLayerV2`, `SecurityVersionPolicy`, per-message AES-GCM and port 42459 are deleted.
- **Pairing:** QR over TLS (pair-v1, ALPN `telun-pair/1`, `docs/architecture/security/tls13/pairing-tls.md`);
  the six-digit SAS pairing is gone (SV2-F1 no longer applies to the shipped path). A QR pin write ends the
  device's TLS sessions (`DeviceRegistry.commitQrPin` / `TrustTransactions.commitQrPin`).
- **BLE is unchanged:** its own handshake and AES-GCM channel keyed by the pairing material
  (`BleTransport`, `ChannelSecurity`, `ProtocolCrypto`). Video/KVM channels are off (no channel key).
- Older SV2 findings about the record layer (F3–F5) refer to the deleted V1 path; check
  `docs/SECURITY_STATUS.md` before citing them (it still describes V1 in places).

## 3. Forget and revocation
- Durable Forget: revocation ledger first, then pin removal and purge; a pending revocation blocks dial,
  accept and signing.
- TLS-30: before Forget, the forgetting side sends `trust.forgotten` over the peer's live session and then
  sends or handles nothing else on it; the Forget runs when the peer closes the session or 2 s after the
  click (also when the app stops). The receiver deletes nothing; it stops dialling that device (in memory).
  Offline Forget: the peer only gets a hint after 5 refused dials. Mac → phone notice is not delivered on
  hardware (TLS-31, accepted).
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
