# MD-11 / 06 — Research: Optional Cloud Fallback for Basic Continuity

Research only, sources checked 2026-10-13. **[F]** fact, **[D]** recommendation, **[H]** hypothesis.

## 1. Technically possible
- **[F] FCM:** Android, iOS, web — **not macOS** ([Firebase platforms](https://firebase.google.com/docs/ios/learn-more));
  4096 B payload; TTL 0–4 weeks; up to 4 collapsible keys and 100 pending non-collapsible messages
  per device; high priority attempted immediately even in Doze
  ([types](https://firebase.google.com/docs/cloud-messaging/customize-messages/set-message-type),
  [collapsible](https://firebase.google.com/docs/cloud-messaging/customize-messages/collapsible-message-types),
  [priority](https://firebase.google.com/docs/cloud-messaging/customize-messages/setting-message-priority)).
- **[F] APNs:** 4 KB; `apns-expiration`; `apns-collapse-id` (≤ 64 B); priority 10/5/1; provider
  server with `.p8` token or certificate ([APNs](https://developer.apple.com/documentation/usernotifications/sending-notification-requests-to-apns)).
  Background pushes: "two or three per hour", delivery not guaranteed (documented for iOS/watchOS,
  [background](https://developer.apple.com/documentation/usernotifications/pushing-background-updates-to-your-app)); **[H]** macOS behaviour.
- **[F]** Both need server credentials → devices cannot push to each other directly.
- **[F code]** Bridgey identity keys are signing-only (AndroidKeyStore `PURPOSE_SIGN`, Mac P-256
  Signing) → an E2E cloud channel needs a separate per-pair key exchanged over a trusted local
  session (**new protocol message**).

## 2. First functions
1. Peer status ("phone reachable via cloud, not locally", last seen, battery). 2. Important
notifications in reduced form (metadata; content only optional and E2E). 3. Incoming call ringing
(display only). 4. Opt-in remote "find device".
Later / never via cloud: replies, call control, clipboard, files, screen share, KVM, Remote Start,
pairing/settings changes.

## 3. Backend
A minimal relay is unavoidable (FCM + APNs credentials; Mac has no FCM). Device registration bound
to a Bridgey identity-key signature + pairing token, not only a Google account. Queue/dedupe only
if going beyond push. **[H]** APNs for our non-App-Store build (provisioning with push capability).

## 4. Architecture & boundaries [D]
```
Health Engine (local, always running)
  LOCAL_OK → local
  SUSPECT → local recovery only (probe), no cloud
  DEAD (verified) + grace → CLOUD_FALLBACK: allow-listed functions, E2E; local recovery continues
  RECOVERED_VERIFIED → back to local + reconcile
```
- Trust only from Bridgey: every cloud message signed by the sender's identity key, encrypted with
  the pair key; relay / Google account grant nothing.
- No silent escalation: per-function, per-device cloud permission granted locally, default off.
- Dedupe & order: `messageId`, sender sequence, `expiresAt`; receiver seen-set across both paths.
- Return to local only after verified traffic; then reconcile; invalidate cloud queue.
- No LAN and no cloud: limited mode, "offline since …", stale feature state, no blind actions.
- Local only: pairing/trust, files, clipboard (default), screen share, KVM, Remote Start, settings.

## 5. Risks
Relay operations / GDPR / metadata; account or relay compromise can drop/delay (not forge without
keys); stolen push token = noise; replay handled by id/sequence/expiry (clock skew); delivery
reliability (Apple background limits, **[H]** Samsung battery); false failover on mere slowness;
protocol change for key exchange.

## 6. Small POC plan
| # | Goal | Backend |
|---|---|---|
| C1 | S23 receives high-priority FCM in Doze / Samsung restrictions, measure latency | minimal relay |
| C2 | Bridgey build on M4 receives APNs alert + background push | relay + `.p8` |
| C3 | E2E signed envelope + dedupe across two paths (pure unit tests) | none |
| C4 | Health Engine failover decision (simulation, builds on POC-1) | none |
Order: C3 + C4 first, then C1 + C2.
