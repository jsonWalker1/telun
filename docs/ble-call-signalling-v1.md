# BLE Call Signalling v1 (proposal)

Status: **PROPOSAL - not implemented.** Security review required before any code. Date: 2026-11-15.
Baseline: Calls MVP A over TCP (`7653450`). Scope is **call control/signalling fallback over the
already authenticated BLE channel**. Call audio is **not** part of this proposal (it stays on the
phone; HFP/audio bridging is a separate future POC with its own security review).

No change to: the BLE handshake, `ChannelSecurity`, pairing, trust, QR, BleWire framing, key material.
No new cryptography. P3 (admission ticket / SIGMA-I) is **not** part of v1.

## 1. Goal

When the phone and its attention Mac (Multi-Mac attention, 2026-11-30; formerly the preferred Mac) have no TCP session but an authenticated BLE link, the Mac still
shows an incoming call and its state and can Answer, Decline and Hang up. TCP stays primary; BLE is used
only when the addressed device has no usable session (`PeerDelivery`: one route, never both).

## 2. Existing BLE properties relied on (docs/protocol.md "BLE link")

- Only an already trusted device: the phone refuses an unknown `deviceId` before key work; the presented
  identity key must equal the pinned key; trust is re-read at the confirm; Forget closes the link
  (`closeDevice`, both platforms).
- Ephemeral P-256 ECDH per `linkId`, transcript signature `bridgey-ble-auth-v1` with the identity key.
- Channel: per-direction keys; sealed frame `0x01 || nonce || AES-GCM(u64 sequence || JSON)`; the
  sequence must be exactly the next one, otherwise the link closes (no replay, reorder or drop inside a
  link). New keys for every link.
- Kind tables per direction in `PeerDelivery`; sender sends only its own direction; receiver gate
  `acceptsOverLink`; BleWire drops other kinds. At most 8 KiB plaintext per BLE message.

## 3. Threat model

Attacker capabilities considered: (A1) nearby radio attacker without pairing material (sniff, connect,
replay, flood); (A2) on-path LAN attacker for the TCP path (SV2-F3 replay inside a session); (A3) a
second trusted Mac of the same user; (A4) a stolen unlocked trusted Mac in BLE range; (A5) delayed or
duplicated delivery (transport switch TCP <-> BLE).

Assets: microphone/call acceptance on the phone (Answer), call termination (Decline/Hang up), caller
identity (name/number) and call metadata.

Out of scope: a compromised phone, a compromised trusted Mac's OS beyond A4, availability against an
active radio jammer, link-layer controller exhaustion (SV2-F8 residual, P3).

## 4. Message allowlist

```
BLE_KINDS_PHONE_TO_MAC = media.remote.state, media.remote.action.ack, calls.state, calls.action.ack
BLE_KINDS_MAC_TO_PHONE = media.remote.action, calls.action
```

Never over BLE: `notifications.*` (message content), `calls.request` (dialling from the Mac), any audio,
pairing / features / session messages.

`calls.action` action roles: `answer`, `decline`, `hangup`, `app:<token>` (a VoIP app's own notification
action, chosen by the phone and offered in `calls.state`).

## 5. Message model (calls v2; same on TCP and BLE)

`calls.state` (phone -> Mac), at most 4 KiB plaintext, no icon:

```json
{"version":2,"callId":"<64 hex>","callInstance":"<uuid>","generation":7,"state":"ringing|active|ended|missed",
 "source":"telephony|voip","applicationName":"…","packageName":"…","callerName":"…","callerNumber":"…",
 "actions":[{"role":"answer|decline|hangup|app","token":"<64 hex, app only>","title":"…"}],
 "audioRoutes":["EARPIECE","SPEAKER","BLUETOOTH"]}
```

- `callId`: today's logical call id (one per app). `callInstance`: fresh random UUID per ringing/active
  call on the phone, never reused. `generation`: strictly increasing per `callInstance`; the Mac applies
  a state only if it is newer than the last one it applied (last writer by generation, not by transport).
- `audioRoutes` only for telephony calls (VoIP apps own their audio - known limit).

`calls.action` (Mac -> phone): `{"version":2,"callInstance","requestId":"<uuid>","role","token"?,"route"?}`.
`calls.action.ack` (phone -> Mac): `{"version":2,"requestId","callInstance","accepted",bool,"reason"?}`,
returned the way the command came (session or link). The Mac never retries; a new attempt is a new
`requestId`.

## 6. `sensitiveCommand` delivery class (application-level authorization, no new crypto)

A kind in this class (v1: `calls.action`) is executed by the phone only if **all** hold:

1. It arrived over the addressed device's authenticated TCP session or authenticated BLE link (existing
   transport checks unchanged).
2. The sender is trusted (pinned identity) **and** is the call target: the attention Mac (see 8).
3. The local Calls grant for that device is on (`settings.isEnabled(calls, device)`), and call
   integration is enabled for Telecom roles.
4. `callInstance` equals the phone's **current** call instance (a command for an earlier or other call is
   refused: CALL-1).
5. The role is valid in the current state: `answer` only while `ringing`; `decline` only while
   `ringing`; `hangup` only while `active`; `app:<token>` only if that token was offered in the latest
   `calls.state` of this instance.
6. `requestId` not seen before for this sender (bounded at-most-once cache, as media P1); a repeat gets
   the first ack again and is not executed again.
7. Payload within 4 KiB, version 2, all fields validated (shared parser on both transports).

No automatic retry anywhere; ack only from the phone that executed (or refused) it.

## 7. Replay protection

- Inside a link: AEAD sequence (existing). Across links: fresh ECDH keys per `linkId` (existing).
- Across transports and duplicates: `requestId` at most once per sender.
- Late / replayed command for another call: `callInstance` + state check (fixes CALL-1 on TCP and BLE
  alike; TCP keeps SV2-F3, but a replayed command can no longer reach a later call or a wrong state).

## 8. Target / admission (product decision 2026-11-15)

```
trusted + attention Mac + Calls grant + authenticated BLE link = eligible
```

- Only the explicitly stored **preferred** Mac may receive call signalling over BLE, also when no TCP
  session existed in this run (phone away from Wi-Fi, Mac nearby). Calls grant = the local per-device
  grant plus the Mac's last negotiated `calls` feature, stored on the phone.
- A BLE-discovered Mac is never eligible by discovery alone; another trusted Mac never gets call
  signalling automatically (MD-9 one target).

## 9. Fallback and lifecycle

- One route per message: connected session wins; else the authenticated link to the same device; else
  not sent. Never dual-send, never another device. Mac suspect-session rule applies (`PeerDelivery`).
- Every path change (TCP -> BLE, BLE -> TCP, new link) makes the phone send one fresh `calls.state` with a
  new `generation` for the current instance.
- Mac: a call card is **held** when the phone's TCP session ends while its BLE link is authenticated
  (today `clearRemoteCall` on session end); cleared without outcome when neither path exists. Outcome
  (ended/missed) only from a `calls.state` `ended`/`missed` of the same instance.
- When both peers advertise capability `calls.state.v2`, the Mac takes the call card only from
  `calls.state` and ignores `callType` on `notifications.post` (no double card).

## 10. Relation to P3

P3 = BLE availability / privacy / admission: SV2-F8 (slot exhaustion), SV2-F7 (phone identity revealed
before the Mac authenticates), SV2-F9 (displacement). It does not authenticate commands; command
authority comes from the pinned-identity handshake and `sensitiveCommand`. Without P3 an active nearby
attacker can deny BLE call signalling (fail-safe: the phone still rings) and a passive observer may infer
"call activity" from traffic timing.

## 11. Required changes (for the implementation step, after review)

- Android: call instance tracking and `calls.state` v2 producer in `CallsController` / listener;
  `calls.action` v2 executor (Telecom roles for telephony, stored PendingIntent for `app`); per-sender
  `requestId` cache; `PeerDelivery.kt` tables + `sensitiveCommand`; call target tracker (attention Mac +
  stored grant).
- Mac: `Calls.swift` v2 consumer (generation, instance), card hold on TCP loss with an authenticated link,
  actions with `requestId`; `Pairing.swift` receive over the BLE gate; `PeerDelivery.swift` tables.
- Docs: `docs/protocol.md` (calls v2, BLE kinds), `docs/SECURITY_STATUS.md` (CALL-1, BLE allowlist).

## 12. Tests and HW plan

Unit: identical kind tables on both platforms; `sensitiveCommand` gate (no grant, not target, wrong
instance, answer outside ringing, unoffered token, repeated requestId, oversized, wrong version); ack
path; generation ordering; card hold on TCP -> BLE; shared parser limits (exact 4 KiB boundary).
HW (S23 + Mac, BLE flag on): ring over TCP then Wi-Fi off -> Answer over BLE; ring over BLE only ->
Decline; active call over BLE -> Hang up; TCP -> BLE -> TCP during a call (one card, correct end);
WhatsApp call over BLE (`app` role); Forget during a call (link closes, command refused); second Mac
gets nothing; BLE flag off = TCP only.
