# Record Layer v2 — analysis of the current record layer and preliminary design

> **History (2026-12-25).** The record layer analysed here (application-layer AES-GCM over the V1 transport) was removed in the TLS clean cut (2026-12-13); `RecordLayerV2` does not exist in the code. The findings describe the code of 2026-11-01.

Analysis 2026-11-01 against `feature/multi-device` at `189462f` (plus uncommitted working tree). Read-only:
no code, test, specification, knowledge-base or agent file was changed. This is **not** an approved design
and not an audit; it prepares a specification that still needs a security review and a human
cryptographic review.

Labels: **CONFIRMED** = traced in current code (file:line given) · **POTENTIAL** = follows from confirmed
behaviour, not demonstrated · **UNKNOWN** = needs a test or a code path not traced here.

Knowledge-base citations use `[source §, file:lines, read]`; `not read` marks a citation from memory.

---

## 1. Executive summary

- The main TCP session encrypts each payload with AES-GCM. The envelope fields **`kind`, `sessionId`,
  `messageId`, `transferId`, `sequence` and `status` are plaintext and not authenticated** (no AAD). One key
  is used in both directions with random nonces. CONFIRMED (`ProtocolCrypto.swift:51–68`,
  `PairingCoordinator.kt:3831–3850`).
- **F3 is still present.** Replay protection is a 256-entry, per-session set of the *plaintext* `messageId`.
  - An on-path attacker can re-send a captured ciphertext under a new `messageId`, and it is accepted again.
  - The attacker can also move a ciphertext under another `kind` whose payload has the same shape. Example:
    `find.start` and `find.stop` both carry `{"alertId":"active"}`.
  - CONFIRMED by code reading; not demonstrated.
- **F6 is still present.** On the input and video channels, the frame header carries `type`, `streamId`,
  `sequence` and timestamp. **None of these is authenticated.** The sequence check runs before decryption
  and accepts any higher number.
  - A captured input frame (a tap, a key press) can be re-sent with a higher sequence. It is then injected
    on the phone through the Accessibility service.
  - A single replayed frame with a very large sequence silently freezes all later input.
  - Reopening a channel in the same session reuses the same key and restarts the sequence at 0, so frames
    from an earlier channel instance replay unchanged.
  - CONFIRMED by code reading; not demonstrated.
- **KVM input injection is live** (`KvmInputInjector`, `KVM_MOUSE_V1_STATUS.md`), so F6 is no longer
  theoretical. `docs/protocol.md:650–655` still says there is no injection. It is gated by an explicit
  per-device opt-in (`KVM_INPUT`) and by the Accessibility permission.
- **Two good patterns already exist in the repository:**
  - The BLE link puts the sequence number *inside* the AEAD and requires exactly the next one
    (`BleTransport.kt:114–131`).
  - The Gaming UDP POC authenticates its header as AAD (`GamingUdpFraming.kt:15–22`, not wired into
    production).
- **Recommended direction:**
  - one record format for TCP, input/video and BLE: header as AAD, per-direction keys,
    channel-instance-bound keys, and counter nonces with strict ordering on reliable transports;
  - `kind` authenticated inside the record;
  - a version gate so that downgrade cannot strip it.
- Record layer v2 is a **wire change**. It does not replace QR Pairing v1, and pairing does not fix it.

---

## 2. Current architecture

| Transport | Purpose | Code (Mac / Android) | Key | Status |
|---|---|---|---|---|
| Main TCP session | All control and feature messages (JSON lines) | `Pairing.swift` (`Session`, `receive`, `send(to:)`), `Reliability.swift` / `PairingCoordinator.kt`, `Reliability.kt` | `pairingKey` = HKDF(ECDH, salt = SHA-256(sessionId), info `bridgey-pairing-v1`) (`ProtocolCrypto.swift:8–27`) | IMPLEMENTED |
| Input channel | KVM pointer/key/text, Mac → Android | `TCPInputTransport.swift` / `TcpInputTransport.kt`, `VideoChannelManager.kt`, `KvmInputInjector.kt` | `channelKey` = HKDF(pairingKey, salt = SHA-256(sessionId‖purpose‖direction), `bridgey-channel-v1`) (`ChannelSecurity.swift:deriveChannelKey`) | IMPLEMENTED, live behind opt-in |
| Video channel | Screen frames, Android → Mac | `TCPVideoTransport.swift` / `TcpVideoTransport.kt` | as input, purpose `video` | IMPLEMENTED |
| BLE link | Ping and media continuity to an already trusted device | `BleTransport.swift`, `BleCentral.swift` / `BleTransport.kt`, `BlePeripheral.kt` | `ChannelSecurity.deriveChannelKey(key, linkId, "ble", "i2r"/"r2i")` — separate keys per direction (`BleTransport.kt:139–140`) | IMPLEMENTED, flag off by default |
| Gaming UDP (POC) | Realtime fragments | `GamingUdpFraming.kt` | — | POC, not wired |

---

## 3. Message lifecycle

### 3.1 Main TCP session (Mac; Android mirrors it)

| Step | What happens | Evidence |
|---|---|---|
| 1. Create | A feature builds a `Codable` payload, e.g. `FindDevicePayload(alertId: "active")`, and calls `send(to:kind:payload:)` | `Pairing.swift:1434–1437, 3386–3404` |
| 2. Serialize | `JSONEncoder().encode(payload)` → plaintext bytes | e.g. `Pairing.swift:1435, 869–870` |
| 3. Key | `session.pairingKey`: one key per session, **the same for both directions** | `Pairing.swift:3394`; `ProtocolCrypto.swift:8–27` |
| 4. Encrypt | `AES.GCM.seal(plaintext, key)`, random 12-byte nonce, **no AAD**; output base64 nonce and ciphertext‖tag | `ProtocolCrypto.swift:51–57`; Android `PairingCoordinator.kt:3831–3840` |
| 5. Metadata | `messageId = UUID().uuidString.lowercased()` (random); `kind`, `sessionId` (and for files `transferId`, `sequence`, `status`) set as plaintext JSON fields | `Pairing.swift:3386, 3395–3401, 4384–4399` |
| 6. Transmit | `JSONEncoder().encode(PairingMessage)` + `\n` over `NWConnection`; Android writes a line with `BufferedWriter` from an outbox queue | `Pairing.swift:4315–4320`; `PairingCoordinator.kt:3259–3272, 3590–3594` |
| 7. Parse | Read up to 64 KiB, split on `\n`, `decodeProtocolMessage`; a malformed line or an oversized buffer closes the session | `Pairing.swift:4334–4367`; `Reliability.swift:4, 87`; `Reliability.kt:11–16` |
| 8. Dispatch gate | Routing seam (only the active session consumes feature messages); handshake kinds go through `HandshakeGate` | `Pairing.swift:2624–2660, 3490–3499` |
| 9. Replay check | `acceptMessageID(messageId)`: insert into a per-session `Set` of 256; a duplicate returns false. The Mac evicts an arbitrary entry (`Set.first`), Android the oldest (`LinkedHashSet`) | `Pairing.swift:4377–4381`; `PairingCoordinator.kt:3586, 3606–3608` |
| 10. Authenticate | `decrypt(nonce, ciphertext, pairingKey)`, AES-GCM open with **no AAD**; a failure throws and closes the session | `ProtocolCrypto.swift:59–68`; `Pairing.swift:3281–3287` |
| 11. Handler | JSON decode of the payload type, then feature logic | e.g. `Pairing.swift:1439–1461` |

**Order matters.** The replay check (step 9) runs *before* decryption (step 10), and only the plaintext
`messageId` is checked.

**A duplicate `messageId` is handled differently on the two platforms.** The Mac find handler throws, which
closes the session. Android returns silently (`PairingCoordinator.kt:1104–1105`).

**Plaintext control messages** carry no ciphertext at all, so anyone on-path can forge them:
`heartbeat.*`, `pairing.cancel`, `files.accept/rejected/cancel/cancel.ack/chunk.ack`,
`clipboard.ack/rejected`, `ping.ack`, `calls.rejected`. Sources: MD-11/09 F5; `Pairing.swift:2645,
3130–3135`.

### 3.2 Input/video channel

| Step | What happens | Evidence |
|---|---|---|
| Negotiation | `input.offer` / `video.offer` over the encrypted TCP session; the acceptor opens an ephemeral port. Android accepts `input.offer` only with `KVM_INPUT` opted in | `docs/protocol.md:657–687`; `PairingCoordinator.kt:2821–2830`; `VideoChannelManager.kt:95–107` |
| Key | `channelKey = HMAC-HKDF(pairingKey, salt = SHA-256(sessionId \0 purpose \0 direction), "bridgey-channel-v1")`; **no channel instance id** | `ChannelSecurity.swift` `deriveChannelKey`; `VideoChannelManager.kt:106, 173` |
| Channel handshake | Initiator sends sessionId, purpose, 16-byte `openNonce` and an HMAC token; the acceptor returns an HMAC `ackProof` | `ChannelSecurity.swift` `performInitiatorHandshake` / `performAcceptorHandshake` |
| Create | `InputEventCodec.encode(event)` → (type, payload) | `TCPInputTransport.swift` `send(_:)` |
| Encrypt | `ChannelSecurity.seal(key, payload)`: AES-GCM, random nonce, **no AAD** | `ChannelSecurity.swift` `seal` |
| Metadata | `sendSequence += 1` (starts at 0 after each handshake); frame `[len][ver][type][streamId][sequence][timestamp][nonce][ct‖tag]` | `TCPInputTransport.swift:96–102`; `docs/protocol.md:721–725` |
| Transmit | Bounded queue; pointer MOVE can be dropped; writer thread | `TCPInputTransport.swift` `send`, `writeLoop` |
| Parse | Read 4-byte length (cap 64 KiB), body, `parseFrameBody`, version and type check | `TCPInputTransport.swift:150–167` |
| Replay/order | `if sequence <= recvSequence { continue }`, **before** decryption, silent drop | `TCPInputTransport.swift:168–170`; `TcpInputTransport.kt:152–154` |
| Authenticate | `ChannelSecurity.open`; a failure closes the channel | `TCPInputTransport.swift:171–174` |
| Accept | `recvSequence = sequence` (any higher value, gaps allowed) | `TCPInputTransport.swift:175`; `TcpInputTransport.kt:160` |
| Handler | `InputEventCodec.decode(header.type, plaintext)` → `onEventReceived` → `VideoChannelManager` → `KvmInputInjector` → `BridgeyAccessibilityService.dispatchGesture` | `TcpInputTransport.kt:161–167`; `VideoChannelManager.kt:216`; `PairingCoordinator.kt:177–179`; `KVM_MOUSE_V1_STATUS.md` |

Video uses the same envelope and checks (`TCPVideoTransport.swift:176–183`, `TcpVideoTransport.kt:162–170`).

### 3.3 BLE link (shared concepts only)

- Separate send and receive keys per direction (`BleTransport.kt:139–140`).
- The sealed plaintext is `u64 sequence ‖ JSON`, and the sequence must be **exactly** the next one, checked
  after decryption. Any replay, reorder or drop closes the link (`BleTransport.kt:114–131`).
- `kind` travels inside the encrypted JSON.
- **This already provides the properties v2 needs**, except header authentication: the nonce is random and
  a frame type byte sits outside.

---

## 4. F3 analysis — replay inside a TCP session

### 4.1 Questions and answers

| Question | Answer | Status |
|---|---|---|
| What is `messageId`? | A random UUID string generated by the sender for each message; used for de-duplication and for correlating acks | CONFIRMED (`Pairing.swift:3386`; `PairingCoordinator.kt:3252`) |
| Encrypted? | No — a plaintext JSON field of the envelope | CONFIRMED (`Pairing.swift:4384–4399`) |
| Authenticated by AES-GCM? | No. `seal`/`open` take no AAD, and the plaintext payload of most kinds does not repeat it | CONFIRMED (`ProtocolCrypto.swift:51–68`) |
| In AAD? | No AAD at all on the TCP session | CONFIRMED |
| Replay cache | Per session, 256 entries, plaintext ids; checked before decrypt; Mac evicts an arbitrary entry, Android FIFO; lost at session end | CONFIRMED (`Pairing.swift:4377–4381`; `PairingCoordinator.kt:3606–3608`) |
| Same ciphertext, different `messageId` | Passes the id check, decrypts correctly (no AAD), and the handler runs again | CONFIRMED by reading; not demonstrated |
| Same ciphertext under another `kind` | Decrypts; executes if the target kind accepts that payload shape (e.g. `find.start` ↔ `find.stop`, both `{"alertId":"active"}`) | CONFIRMED for find (`Pairing.swift:1434–1461, 2854–2856`); others UNKNOWN |
| Across sessions | Fails: each session has a fresh `pairingKey` | CONFIRMED (fresh ECDH per session) |
| Other protections | `quick.request`: encrypted, strictly increasing per-feature sequence (`QuickActions.swift:4–12`). `media.remote.action`: `requestId` inside the ciphertext, executed at most once (`docs/protocol.md:803–805`). Files: chunk sequence must equal the next one and the file's SHA-256 is verified at the end (`Pairing.swift:4612–4630`). Calls on Android need local confirmation by default (`SECURITY.md:91–93`) | CONFIRMED for files and quick; media and calls per documentation, not re-traced |

### 4.2 Affected kinds

- **Encrypted kinds that are likely replayable**, because no inner id or sequence was found: `find.start`,
  `find.stop`, `ping.request`, `clipboard.update`/`clipboard.rich` (de-duplication uses the outer
  `messageId`), `notifications.post`/`remove`, `battery.update`, `telemetry.*`, `features.update`,
  `calls.request`.
  - Replay re-runs the handler with **old** content. The impact differs per kind: ringing the phone again,
    restoring an old clipboard value, resurrecting a notification, rolling back a feature state.
  - Status: POTENTIAL; each kind must be tested.
- **`files.chunk`:**
  - What happens: a replayed chunk with an edited plaintext `sequence` is appended. The SHA-256 check then
    fails and the file is discarded. A wrong sequence closes the session.
  - Result: **denial of service, no silent corruption**. CONFIRMED by reading.
- **Plaintext control messages** do not need replay at all: they can simply be forged (F5). That is
  CONFIRMED by design and is a separate problem with the same root cause.

### 4.3 Example (fictional values)

```text
1. Mac → phone (attacker records it):
   {"kind":"find.start","sessionId":"s-1","messageId":"m-A","nonce":"N1","ciphertext":"C1"}
   phone rings, then the user stops it.

2. Attacker → phone, same TCP session, injected:
   {"kind":"find.start","sessionId":"s-1","messageId":"m-B","nonce":"N1","ciphertext":"C1"}
   m-B is new → id check passes; C1 decrypts under pairingKey → phone rings again.

3. Kind swap:
   {"kind":"find.stop","sessionId":"s-1","messageId":"m-C","nonce":"N1","ciphertext":"C1"}
   C1 decrypts to {"alertId":"active"}, which is valid for find.stop → a ringing phone is silenced.
```

### 4.4 Exploitability and unknowns

- **Prerequisite:** an attacker on-path between the devices who can inject into an established TCP stream
  (the A1 model). A passive observer cannot do it. CONFIRMED (design).
- **Impact:** replay of past commands and state within one session; no decryption and no new content.
  POTENTIAL.
- **UNKNOWN (needs tests):**
  - the per-kind effect of replay on Android and Mac handlers;
  - whether clipboard or notification de-duplication uses any inner identifier;
  - how practical TCP injection is on the user's typical networks.

---

## 5. F6 analysis — input/video channel

### 5.1 Questions and answers

| Question | Answer | Status |
|---|---|---|
| Sequence generation | `sendSequence += 1` per frame, reset to 0 after every channel handshake | CONFIRMED (`TCPInputTransport.swift:99–101`, `completeHandshake`) |
| Stored | Sender: `sendSequence`; receiver: `recvSequence` (memory only) | CONFIRMED |
| Authenticated / AAD | No. The sequence is in the plaintext header, `seal` takes no AAD, and the encrypted payload holds only the event | CONFIRMED (`ChannelSecurity.swift` `seal`; `TCPInputTransport.swift:100–102`) |
| When checked | Before decryption: `sequence <= recvSequence` → silent drop | CONFIRMED (`TCPInputTransport.swift:168–170`) |
| Modifiable independently of the ciphertext | Yes — and the same holds for `type`, `streamId` and the timestamp | CONFIRMED |
| Duplicate | Silently dropped, before any tag check | CONFIRMED |
| Skipped (gap) | Accepted; `recvSequence` jumps to the received value | CONFIRMED |
| Out of order (lower) | Silently dropped | CONFIRMED |
| Replay protection elsewhere | None per frame. The channel key is bound to session, purpose and direction, but **not to the channel instance** | CONFIRMED (`deriveChannelKey`) |
| Directions and types | Input: Mac → Android `POINTER`/`KEY`/`TEXT` (+ scroll in Mouse V2). Video: Android → Mac `CONFIG`/`KEYFRAME`/`DELTA`/… | CONFIRMED (`docs/protocol.md:729–740`; `PairingCoordinator.kt:2821`) |

### 5.2 What an on-path attacker can do on the input channel (POTENTIAL, not demonstrated)

1. **Replay a click or a key.** Re-send a captured frame (same nonce and ciphertext) with
   `sequence = recvSequence + 1`. It decrypts, and the phone injects the tap or key press again through
   `dispatchGesture`.
2. **Freeze input.** Re-send one captured frame with a sequence of 2^63 − 1. Every later genuine frame has
   a lower sequence and is **silently dropped**. The channel stays "active", so the user sees a dead mouse
   with no error.
3. **Channel-instance replay.** After `input.stop` and a new `input.offer` in the same TCP session:
   - the key is identical, because nothing in its derivation names the instance;
   - the receiver's `recvSequence` restarts at 0;
   - so recorded frames from the earlier instance are accepted **unchanged**.
4. **Type relabelling.** Change `type` (e.g. KEY → TEXT). The decoder then interprets the decrypted bytes
   as another event type. The result is UNKNOWN: most likely "undecodable" and the channel closes, but it
   depends on the payload.

**Video equivalents:** replaying stale frames, or freezing the display. Lower impact: the result is
misleading content, not an action.

### 5.3 Why it matters for KVM

- An input frame is an *action*. Replaying a "tap at (0.62, 0.81)" can press a button a second time, for
  example confirm, send, or delete.
- Integrity of a single frame is not enough. **Order and exactly-once delivery** are part of what a user's
  input means: down/up pairs, drags, typed text.
- The injector runs through an Accessibility service with system-wide reach on the phone (opt-in,
  `PairingCoordinator.kt:2821–2830`; `KvmInputInjector.kt:51`).

---

## 6. F3 vs F6

| | F3 (TCP session) | F6 (input/video channel) |
|---|---|---|
| Transport | JSON lines over TCP | Binary frames over a dedicated TCP socket |
| Metadata involved | `kind`, `sessionId`, `messageId` (+ `transferId`, `sequence`, `status`) | `type`, `streamId`, `sequence`, timestamp |
| Authenticated? | Payload yes; envelope **no** | Payload yes; header **no** |
| Replay protection | 256 plaintext ids per session, checked before decrypt | `sequence > last`, checked before decrypt, gaps allowed |
| Consequences | Re-run commands, swap kinds with the same payload shape, forge plaintext controls | Re-inject input, freeze input, replay across channel instances |
| Correction | Authenticate the header (AAD), put kind and counter inside the record, per-direction keys | Header as AAD, strict counter nonce, key bound to the channel instance |

**Four separate properties, with practical examples:**

- **Encryption (confidentiality):** the courier cannot read the letter. GCM gives this today on both paths.
- **Integrity / authentication:** the courier cannot change the letter, or the label on the envelope,
  without it being noticed. Today only the letter is protected; the envelope label (`kind`, `messageId`,
  `sequence`) is not.
- **Replay protection:** the courier cannot deliver a *photocopy* of yesterday's genuine letter as new.
  This needs something unique per letter that the recipient tracks *and* that is protected by integrity.
  GCM alone does not provide it [SP 800-38D App. D, `_cache/nist/nistspecialpublication800-38d.txt:1615–1635`, read].
- **Ordering:** letters are acted on in the order they were written, and none silently go missing. TLS
  derives the nonce from a per-direction counter, so a reordered or replayed record fails decryption
  [RFC9846 App. F.2, `standards/rfc9846.txt:6725–6786`, read].

---

## 7. Preliminary Record Layer v2 design

This is a **direction, not a specification**. Each item states what it solves, what it gives, what it
costs, and what must be tested.

### 7.1 One record format for all transports

Proposal: `record = header ‖ AEAD(key_dir, nonce(seq), aad = header, inner)` where:

- `header` = version, transport/channel type, length;
- `inner` = `kind` or frame type ‖ payload ‖ optional padding.

| | |
|---|---|
| Solves | F3 kind swap, F5 metadata tampering, F6 type and header tampering; one implementation instead of three |
| Property | Integrity of everything the receiver acts on. TLS 1.3 uses the record header as additional data and hides the real content type inside the ciphertext [RFC9846 §5.2, `standards/rfc9846.txt:3540–3650` (AAD at 3608–3611), read] |
| Trade-offs | Wire change on every path; JSON envelope fields such as `kind` move inside; routing before decryption must rely only on the authenticated header |
| Tests | Shared vectors (Swift = Kotlin); a flipped header bit must fail; a swapped kind must fail; fuzzing of the parser |

### 7.2 Direction-specific keys and IVs

| | |
|---|---|
| Solves | F4 reflection; key separation for counter nonces |
| Property | A record sent by A cannot be accepted by A as coming from B. TLS keeps one key and IV per sender [RFC9846 §7.3, `standards/rfc9846.txt:4211–4250`, read] |
| Trade-offs | Two keys per transport instead of one; the derivation must label the roles unambiguously (initiator/responder, not platform) |
| Tests | Reflect a record back to its sender → rejected; vectors for both labels |

### 7.3 Channel-specific and instance-bound keys

Derive per transport *instance*, e.g. `Expand(session_secret, "bridgey rl2 " ‖ purpose ‖ direction, channelId ‖ handshake transcript hash)`.

| | |
|---|---|
| Solves | F6 replay across channel instances; F17 (one key for both senders of a channel) |
| Property | A record is valid only on the channel instance it was made for |
| Trade-offs | Needs a unique channel id that both sides authenticate, already carried in the encrypted `*.offer`; the key derivation becomes part of the channel handshake |
| Tests | Stop/reopen in the same session and replay old frames → rejected; two parallel channels never share a key |

### 7.4 Authenticated sequence numbers and nonces

Counter nonce `nonce = iv_dir XOR seq` (seq 64-bit, from 0 for each key, never wraps).

| | |
|---|---|
| Solves | F3 and F6 replay, reorder and silent drop; removes the random-nonce limit (~2^32 messages) |
| Property | Each nonce is unique per key by construction [SP 800-38D §8.2.1, `_cache/nist/nistspecialpublication800-38d.txt:1196–1226`, read; RFC9846 §5.3, `standards/rfc9846.txt:3651–3683`, read]. Replay and reorder then fail decryption [RFC9846 App. F.2, :6725–6786, read]. Noise uses the same `n` counter design [Noise §5.1, `protocols/noise.md:348–380`, read] |
| Trade-offs | Sender state must never repeat a sequence, including after a crash inside a session; requires a reliable, ordered transport, or explicit windowing (7.5) |
| Tests | Duplicate, gap and reorder each close the connection; the counter near its limit forces a rekey or close; vectors with a fixed seq |

### 7.5 Strict sequencing versus a replay window

| Option | Fits | Trade-off |
|---|---|---|
| Strict: exactly the next seq, else close | TCP session, input, BLE (already done, `BleTransport.kt:123–131`) | Simplest, gives exactly-once in-order delivery; any loss is fatal (fine on TCP) |
| Window: accept unseen seq within N, reject repeats | Future UDP (gaming, video) | Out-of-order allowed; needs a bitmap per key; Noise describes sending `n` explicitly and rejecting repeats [Noise §11.4, `protocols/noise.md:1680–1696`, read] |

Recommendation: strict for every reliable transport. A window only for a future datagram transport, which
needs its own review.

### 7.6 Session and transport binding

- Derive the record secrets from the authenticated handshake output, not from `pairingKey` reused for
  everything.
- Include a transcript hash so that a record cannot move between sessions.
- **Solves:** cross-session confusion and F2 key reuse (code and session key from one output).
- **Trade-off:** coupling to the handshake, legacy or QR. That coupling is in fact the point.
- **Tests:** a record from session A on session B fails; the QR hand-over yields different record keys.

### 7.7 Message type authentication and authorization

- `kind` sits inside the AEAD, and the receiver checks it against an allowlist per transport and per
  direction. Today an allowlist already exists for BLE (`docs/protocol.md:793–797`).
- **Solves:** F3 kind swap and kinds arriving on the wrong transport.
- **Trade-off:** a per-kind allowlist must be maintained.
- **Tests:** an unknown kind is rejected; a kind on the wrong transport or direction closes the connection.

### 7.8 Rekey and reconnect

- Close or rekey before the key-usage limits: for AES-GCM, about 2^24.5 full-size records per key in TLS
  [RFC9846 §5.5, `standards/rfc9846.txt:3737–3755`, read].
- A one-way update is possible [RFC9846 §7.2, `standards/rfc9846.txt:4190–4210`, not read in detail;
  Noise §11.3, `protocols/noise.md:1663–1679`, read].
- Reconnect = new handshake = new keys. Nothing persists across sessions, which removes the need for a
  persistent replay cache.
- **Trade-off:** a rekey message and its state.
- **Tests:** the counter limit is reached and the connection rekeys or closes; reconnect never reuses
  record keys.

### 7.9 Error handling

- Any AEAD failure, out-of-order sequence or malformed record → close the transport with one uniform
  error. TLS terminates on `bad_record_mac` [RFC9846 §5.2, `standards/rfc9846.txt:3642`, read].
- No silent drops: silent drops are what make the F6 freeze invisible.
- **Trade-off:** less tolerance; a buggy peer disconnects instead of degrading.
- **Tests:** every negative test closes the connection and logs one diagnostics event, with no payload in
  the log.

### 7.10 Versioning and downgrade

- Negotiate v2 inside an authenticated v1 session, then store `minVersion = 2` per pinned device. Never
  fall back for that device afterwards.
- This follows the Security v2 doc's section 7 proposal (private Claude Docs document, read 2026-11-01).
- **Solves:** F10 (downgrade surface appears as soon as negotiation exists).
- **Trade-off:** the first v2 contact relies on v1 authentication; mixed-version fleets need a deprecation
  date.
- **Tests:** an attacker strips v2 hints → a v2-capable pinned peer refuses v1.

### 7.11 Not decided here

- Whether to adopt an existing protocol rather than design one: TLS 1.3 with pinned raw public keys, or a
  Noise transport phase.
- This trades custom-design risk against dependency and platform cost, and needs an explicit owner
  decision.

---

## 8. Migration and compatibility

- **v1 and v2 must coexist** until all of a user's devices update. A v2-capable pair upgrades only through
  an authenticated signal (7.10).
- **Pins and identity keys stay valid.** The record layer does not change identity.
- **BLE** already has per-direction keys and strict sequences. Moving it to the common format mostly adds
  header AAD and counter nonces.
- **Input/video channel:** gate KVM input on v2. Until then, document F6 as a known risk for the KVM opt-in.
- **Files** keep the end-to-end SHA-256; v2 adds integrity of chunk metadata.
- **Diagnostics** must not log record headers containing ids beyond the existing short-prefix rules.

---

## 9. Open questions

1. Build our own (this direction) versus adopt TLS 1.3 / Noise transport? (7.11)
2. Should KVM input stay available before v2, given F6 is confirmed by reading?
3. Which kinds really suffer from replay today? This needs per-kind tests (4.2).
4. Do the Android clipboard and notification handlers use any inner identifier? UNKNOWN.
5. Strict sequencing on video, or a window to allow dropped deltas?
6. Should `pairing.cancel` and other control messages move inside the record layer as authenticated
   alerts? This finishes F14 and F5.
7. Is the role of the dialling side stable enough to label directions, given simultaneous dials
   (`DeviceCore.swift:208–215`)?

---

## 10. Recommended next steps

1. **Test F3 and F6 in a lab** on your own devices with an injecting proxy, kind by kind. Turn the results
   into regression tests that v2 must pass.
2. **Decide what happens to KVM before v2:**
   - keep the opt-in with a documented risk;
   - or require a trusted network;
   - or disable it until v2.
3. **Write the Record Layer v2 specification** from section 7: shared vectors, negative tests, a
   versioning plan.
4. **Review:** security-reviewer, then a human cryptographic review, before implementation.
5. **Fix documentation drift** together with v2:
   - `docs/protocol.md:650–655` says there is no KVM injection;
   - `PairingCoordinator.kt:167` has a stale comment;
   - `docs/SECURITY_STATUS.md` section B row "Video/input channels" also says no injection consumer.
     **That row is wrong**, as this analysis shows.

---

## 11. References and evidence

**Code (at `189462f`):**

- Mac:
  - `macos/Sources/BridgeyMac/ProtocolCrypto.swift:8–68`
  - `Pairing.swift:1434–1461, 2624–2660, 2854–2856, 3112–3135, 3281–3287, 3386–3404, 4264–4381, 4384–4399, 4612–4630`
  - `Reliability.swift:4, 87`
  - `QuickActions.swift:4–12`
  - `ChannelSecurity.swift` (`deriveChannelKey`, `seal`, `open`, handshakes)
  - `TCPInputTransport.swift:96–175`
  - `TCPVideoTransport.swift:176–183`
- Android:
  - `android/app/src/main/java/dev/bridgey/android/PairingCoordinator.kt:167–179, 1098–1112, 2070–2085, 2818–2830, 3251–3272, 3586–3608, 3831–3850`
  - `TcpInputTransport.kt:140–167`
  - `TcpVideoTransport.kt:162–170`
  - `VideoChannelManager.kt:95–107, 173, 216`
  - `BleTransport.kt:23–25, 110–131, 139–140`
  - `GamingUdpFraming.kt:1–22`
  - `KvmInputInjector.kt`

**Repository documents:**

- `docs/protocol.md:8–22, 643–757, 786–870`
- `SECURITY.md`
- `docs/md11/09-identity-trust-policy.md` (F5, F6)
- `docs/QR_PAIRING_V1.md` §5.6, §13, §14
- `docs/SECURITY_STATUS.md`
- `KVM_MOUSE_V1_STATUS.md`

**Knowledge base (`security-knowledge/`, read in this analysis unless marked):**

- RFC 9846:
  - §5.2 Record Payload Protection, `standards/rfc9846.txt:3540–3650` (read)
  - §5.3 Per-Record Nonce, `:3651–3683` (read)
  - §5.5 Limits on Key Usage, `:3737–3755` (read)
  - §7.3 Traffic Key Calculation, `:4211–4250` (read earlier in P1 work; heading checked)
  - §7.2 Updating Traffic Secrets, `:4190–4210` (not read in detail)
  - App. F.2 Record Layer, `:6725–6786` (read)
- RFC 5116 §3, `standards/rfc5116.txt:404–416` (read)
- NIST SP 800-38D:
  - §8.2.1, `_cache/nist/nistspecialpublication800-38d.txt:1196–1226` (read)
  - App. D, `:1615–1635` (read)
- Noise rev 34:
  - §5.1, `protocols/noise.md:348–380` (read)
  - §11.3, `:1663–1679` (read)
  - §11.4, `:1680–1696` (read)
- Security v2 document (private Claude Docs): F3–F6, F10, F17 and section 7 proposals (read 2026-11-01).

**Not verified (UNKNOWN):** per-kind replay effects on Android handlers; whether type relabelling on the
input channel yields a valid event; practical TCP injection on real networks; behaviour of the Mac video
consumer under replayed frames. **Nothing was demonstrated on hardware for this analysis.**
