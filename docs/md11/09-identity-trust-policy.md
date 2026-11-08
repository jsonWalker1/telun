# MD-11 / 09 — Identity & Trust Policy

Read-only audit + policy, 2026-10-13, base `a568282` (+ uncommitted MD-11 work, which does not touch
identity or trust code). Line numbers refer to the current working tree.

Legend: **[K]** current behaviour shown by code · **[R]** security risk or gap · **[D]** recommendation ·
**[N]** unverified assumption. Google identity and hardware-backed keys are covered in
`04-google-identity-research.md`; this document only references them.

---

## 1. Identity layers (what exists today)

| Layer | What it is in Bridgey | Where |
|---|---|---|
| User | **none** — Bridgey has no user or account concept | — |
| Account (Google / Apple) | **none** — not used anywhere | — |
| Device id | random UUID, self-asserted, not derived from the key | Android `BridgeyApplication.kt:51` (SharedPreferences `device_id`); Mac `DeviceCore.swift:37` (UserDefaults `deviceID`) |
| Device identity key | P-256 **signing** key, generated once per install | Android `AndroidIdentity` (`PairingCoordinator.kt:3359`, AndroidKeyStore alias `bridgey.identity.p256.v1`, `PURPOSE_SIGN/VERIFY`, no StrongBox, no attestation); Mac `MacIdentity` (`Pairing.swift:3927`, Keychain generic password `dev.bridgey.identity` / `p256-signing-v1`, `AfterFirstUnlockThisDeviceOnly`, software key, not Secure Enclave) |
| Trust | pinned identity key per device id | Android `AndroidTrustRegistry` (`DeviceCore.kt:100`, SharedPreferences `bridgey.trust`); Mac `MacTrustRegistry` (Keychain `dev.bridgey.mac.trust` / `trusted-devices-v1`) |
| Session key | per-session ECDH (fresh ephemeral P-256 on both sides) → HKDF (salt = SHA-256(sessionId)) → `pairingKey`; AES-GCM for all payloads | Android `Crypto.pairingMaterial` (`PairingCoordinator.kt:3274`); Mac `ProtocolCrypto.swift:8` |
| Network presence | mDNS advert with an **unauthenticated** device-id hint, host, port | Android `DevicePresence.group` (`DeviceCore.kt:65`); Mac `Discovery.swift` |
| Authorization | per-feature switches: global × per-device; all features **on** for a new device except Remote Start and KVM (opt-in) | Android `BridgeySettings.kt:45,63,183`; Mac `BridgeySettings.swift:177–183` |

**[K]** These layers are already well separated: presence never changes identity (`recordConnection`
only updates metadata), trust is keyed by device id + pinned key, authorization is a separate
settings store. IP addresses and hostnames are never part of identity.

## 2. Pairing and authentication (verified flow)

1. Dialer sends `pairing.offer` (device id, name, ephemeral key); answerer replies `pairing.answer`.
   Both derive `pairingKey` and a 6-digit code (Android `PairingCoordinator.kt:2044–2078`, Mac
   `Pairing.swift:2046–2080`).
2. `authenticateOrPrompt` (Android `:2639`, Mac `:2851`): if **this side** already pins a key for the
   remote device id, it confirms immediately; otherwise it shows the code ("Codes match", Android
   `MainActivity.kt:637`) and waits for the user. Only one verification at a time.
3. `pairing.confirm` carries device id, identity key, HMAC proof over (session, device id, identity
   key) with `pairingKey`, and an ECDSA signature over the transcript (`bridgey-auth-v1`, session id,
   both device ids, both ephemeral keys). The receiver rejects it on a pinned-key mismatch, a bad proof
   or a bad signature → `auth_error` (Android `:2079–2099`, Mac `:2081–2103`).
4. Both sides confirmed → `registry.remember` (refuses to rebind a device id to another key, Android
   `DeviceCore.kt:189`, Mac `DeviceCore.swift:121`) → session CONNECTED.

**[K]** Reconnects of an already-paired pair repeat the whole handshake with fresh ephemeral keys and
need no user action: each side proves possession of its pinned identity key, and the transcript
signature binds it to this session's ECDH keys. That gives mutual authentication and per-session
forward secrecy.

**[K]** Payloads (clipboard, notifications, files, media, features, commands) only travel as AES-GCM
`ciphertext` with `pairingKey`; `Message` has no plaintext payload field (`PairingCoordinator.kt:3206`).
Feature messages are deduplicated per session by `messageId` (last 256, `:3067–3089`).

## 3. Findings

### F1 — One-sided trust and the SAS ceremony
- **[K]** When only one side still has the pin (the other side used "Forget device", was reinstalled or
  lost its data), the side with the pin confirms **automatically**. Only the other side shows a code,
  so there is nothing to compare it with.
- **[R]** The user learns to tap "Codes match" without comparing. An active attacker on the LAN who
  answers in place of the real Mac (see F4) can then be pinned by the phone. The attacker cannot
  impersonate the phone to a Mac that still pins the phone's key.
- **[R]** The same prompt can appear unsolicited. Any device on the LAN can start a pairing to the
  phone or Mac at any time; there is no pairing window. The rule "one verification at a time" limits
  spam but does not prevent it.
- **[D]** A side that auto-confirms because of its pin should never put the other side into a
  code-only prompt:
  - Smallest fix: the remote side does not show a SAS unless the user started pairing locally
    (an explicit "Add device" window). An unsolicited offer from an unknown device becomes a
    notification "Mac X wants to pair — open Bridgey to pair", and pairing starts from there with
    codes on **both** screens.
  - This also needs the pinned side to show its code when the other side is in a verifying state.
  - Whether that needs a protocol message must be checked before any change. **[N]** It might be
    doable with today's `pairing.cancel` plus a UI rule.

### F2 — Forget is local only; no revocation reaches the peer
- **[K]** `forget` removes trust, settings, the outage record, the reconnect schedule and the session
  — locally only (Android `PairingCoordinator.kt:529`, Mac `Pairing.swift:703`). No message tells the
  peer.
- **[K]** The peer keeps its pin and keeps dialing:
  - Android dials only trusted peers with a lower id (`DeviceCore.kt:673`); the Mac's
    `scheduleReconnect` always retries.
  - After a forget, the forgotten device may therefore keep dialing. Each dial lands as an
    unknown-device pairing request → F1 prompt.
- **[R]** "Forget" therefore does not mean "this device can no longer reach me". It only means
  "I will ask again".
- **[R]** A lost or stolen phone keeps the Mac's trust until the user forgets it **on the Mac**. That
  is acceptable for a local-only product, but it is not documented to the user.
- **[D]** Keep local forget authoritative. A security decision must never depend on the peer obeying.
- **[D]** Add a "forgotten devices" deny-list (device id + key fingerprint, no content, local):
  - Offers from those devices are dropped silently, without a prompt, until the user explicitly
    pairs again.
  - This stops the reconnect prompt loop.
  - It needs no protocol change. **[N]** Verify that it does not block a legitimate re-pair flow.
- **[D]** Optional later: a signed `trust.revoked` notice so the peer stops dialing. It is a
  protocol addition, so it needs approval, and it is only a courtesy, not a security control.

### F3 — Pinned-key mismatch loops
- **[K]** A mismatch is detected and rejected on both sides (`auth_error`).
- **[K]** Typical causes:
  - the Mac Keychain identity item was deleted while the UserDefaults `deviceID` survived. `MacIdentity`
    then creates a new key under the old id; the R1 guard prevents this only for read errors, not
    for "item not found";
  - a real impersonation attempt.
- **[R]** The rejecting side keeps scheduling reconnects, so the failure repeats every backoff
  period. Diagnostics V1 shows only `auth_error` attempts.
- **[R]** The user sees "Pinned identity changed" (Android failure text) with no guidance. The only
  fix is "Forget" plus re-pairing.
- **[D]** Treat `IDENTITY_MISMATCH` as BLOCKED for that peer (this matches POC-1 BLOCKED):
  - stop automatic dialing to it;
  - record one diagnostics event `trust/identity_mismatch`;
  - tell the user what to check and offer "Pair again".
  - Never auto-accept the new key.

### F4 — Discovery hints are unauthenticated
- **[K]** The mDNS device-id hint decides **whom to dial**. It never decides **whom to trust**:
  authentication always uses the pinned key.
- **[R]** A spoofed advert with a trusted peer's id can steer dials to a wrong host:
  - Each such dial ends in `auth_error`, which can delay recovery (availability, not
    confidentiality).
  - Android uses the first address only (see 08), which makes this easier.
- **[D]** Keep it as is (it is correct by design). Address it through the connectivity work already
  planned: try all addresses, discovered vs reachable, and count `auth_error` per endpoint so a
  single bad endpoint cannot block a good one.

### F5 — Plaintext control envelopes
- **[K]** Some control messages carry no ciphertext and are not authenticated:
  - `heartbeat.*`, `pairing.cancel`, `files.accept` / `files.rejected` / `files.cancel` /
    `files.cancel.ack`, `clipboard.ack` / `clipboard.rejected`, `ping.ack`, `calls.rejected`.
  - `kind`, `sessionId` and `messageId` are not bound to the ciphertext (no AAD), as the comment at
    `PairingCoordinator.kt:898–905` says.
- **[R]** Low. Exploiting it needs on-path TCP injection on the LAN:
  - effects are limited to cancelling or acknowledging transfers, ending a pairing, or keeping a
    heartbeat alive;
  - no content leaks and no feature can be triggered.
- **[D]** No change now. Note it as a protocol-v2 item: authenticate all control messages and bind
  the envelope as AES-GCM associated data. **This is a wire-protocol change and needs approval.**

### F6 — Key hygiene in the derivation
- **[K]** The 6-digit SAS is derived from the first 4 bytes of the same HKDF output that is used as
  `pairingKey`. That key is used both for AES-GCM and for the HMAC proof.
- **[R]** Very low, but not clean:
  - the code shown on screen reveals ~20 bits of the session key;
  - one key serves two primitives.
- **[D]** Protocol v2: derive separate labelled outputs (SAS, encryption key, proof key) from the
  PRK. Wire change, so only together with F5.

### F7 — Key storage
- **[K]** Storage today:
  - Mac identity: a software key in the Keychain, this device only, not synced. **[N]** Is it
    included in a Time Machine restore to another Mac? (`ThisDeviceOnly` should prevent migration.)
  - Android identity: AndroidKeyStore without StrongBox; `allowBackup="false"` (`AndroidManifest.xml:73`),
    so trust and identity are not restored from a cloud backup.
  - Android trust: plain SharedPreferences. This stores **public** pins only, so integrity matters
    more than secrecy, and on a non-rooted device it is protected by the app sandbox.
- **[D]** As in 04, experiment E2: Secure Enclave / StrongBox. That is the cheapest real hardening,
  with no protocol change while the key format stays P-256.

### F8 — Authorization defaults for a new device
- **[K]** After the codes are confirmed, the new device immediately gets every globally enabled
  feature (notifications, clipboard, files, calls, …). Remote Start and KVM are the only opt-in
  features. Per-device switches exist (Android `MainActivity.kt:1016–1035`).
- **[R]** The product principle "explicit trust and separate authorization" is met technically
  (separate stores), but by default trust implies broad authorization.
- **[D]** Do not change the defaults now; that is a UX and product decision. Record it as an open
  question:
  - should a newly paired device get only a safe baseline (battery, ping, links)?
  - should sensitive features (notifications, clipboard, files, calls) need a one-time grant per
    device?

### F9 — Stale trust records
- **[K]** Trust has no expiry.
  - `lastSeen` is stored (`recordConnection`) but never used for policy.
  - A reinstalled Android device appears as a **new** device (new UUID + new key); its old record
    stays on the Mac until it is forgotten manually.
- **[D]** No automatic removal; trust should never silently disappear. Show "last seen" and
  "probably replaced" (same name, older record) in the device list later. That is UX, out of scope now.

## 4. Lifecycle scenarios

| Scenario | Today [K] | Gap / recommendation |
|---|---|---|
| Android reinstall / "Clear data" | new `device_id`; Keystore key **[N]** deleted with app data (expected on uninstall; on "Clear data" not verified); Mac sees a new device; old record stays | F9; pair as new device |
| Mac app reinstall (delete app only) | UserDefaults + Keychain usually survive → same identity **[N]** (not verified on hardware) | document |
| Mac Keychain item lost, `deviceID` kept | new key under the old id → phones reject (`auth_error`) forever, reconnect loop | F3 |
| New Google / Apple account on the device | no effect: Bridgey uses no account | — |
| Device compromised (malware with app privileges, root) | software keys can be used or copied; pins can be changed on Android (root) | F7 (hardware keys limit copying, not use); user must forget the device on the peers |
| Device lost / stolen | the peer trusts it until forgotten on the peer; LAN-only reduces reach | F2: document "forget on your other devices" |
| User forgets the device on one side only | the other side keeps dialing → unsolicited code prompt | F1 + F2 |
| Old device tries to reconnect after being forgotten | treated as an unknown device → pairing prompt (not silently accepted) | F2 deny-list |
| Impersonation with a trusted id | rejected (`IDENTITY_MISMATCH` / bad signature) | F3: stop the loop, explain |

## 5. Target security model (policy)

1. **Device identity** = device id + identity key, with the key as the root. The id is only a
   label; trust is never granted on id, name, IP, hostname or account.
2. **Trust** is created only by a mutual, user-confirmed SAS with codes visible on both screens and
   pairing started locally. It is never rebound to another key over the network and is removed
   only by the user. A device that lost its own key is not re-keyed silently: its user resets it
   locally (new key, all pairings removed) and each peer forgets it and pairs again; a locally
   started QR recovery will replace that step (`docs/QR_PAIRING_V1.md` §6.4, rev 3).
3. **Authorization** is separate from trust: per device, per feature; sensitive features need an
   explicit grant (decision pending, F8).
4. **Revocation** is local and immediate. A forgotten device is never prompted for automatically
   (deny-list). Peer notification is a courtesy only.
5. **Identity failure** (mismatch, missing key) gives BLOCKED and an explanation, never an automatic
   accept, never endless retries.
6. **Presence** (mDNS, IP, hostname) is a hint only. Bad hints cost availability, never trust.
7. **Google / any account** may later add an *optional* signal (e.g. "same owner" hint at pairing,
   rendezvous for a cloud fallback). It never replaces or bypasses the pinned key, and it is never
   required (see 04 §D–E, 06 §4).

**Gap summary:** points 1, 6 and 7 are met today. Points 2, 4 and 5 are partly met (F1, F2, F3).
Point 3 is met technically, but the defaults are open (F8).

## 6. Recommended order (identity & trust only, no large refactor)

1. **F3**: BLOCKED on identity mismatch, stop dialing, one diagnostics event, user text. Small, local,
   no protocol change.
2. **F2**: forgotten-device deny-list. Small, local, no protocol change.
3. **F1**: an unsolicited offer gives a notification instead of a code prompt, and the code appears
   on both sides. UX and protocol check first; consult ux-designer.
4. **F7 / E2**: Secure Enclave / StrongBox spike (from 04).
5. **F5 + F6**: protocol v2 (authenticated envelope, separate derived keys), only when another wire
   change is planned anyway.
6. **F8**: product decision on authorization defaults.

## 7. Unverified assumptions [N]
- Android "Clear data" removes the AndroidKeyStore entry for our alias (uninstall does).
- The Mac identity survives deleting and reinstalling the app bundle; `ThisDeviceOnly` blocks
  Migration Assistant / Time Machine transfer to another Mac.
- F1 can be fixed without a new protocol message.
- The S23 has StrongBox; the Mac can use Secure Enclave without extra entitlements (04, E2).
- No current UI shows the code on the auto-confirming side (checked Android `MainActivity.kt:637`; the
  Mac shows `.verification` only for its own verifying state, `BridgeyApp.swift:142`).
