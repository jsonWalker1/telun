# Pairing and trust on TLS (revision 2)

Status: PROPOSAL, revised for review finding R3 (see [remediation.md](remediation.md)). Decision IDs refer to
[decisions.md](decisions.md). Tags: **[V]** verified · **[P]** proposed · **[U]** unknown · **[S#]** needs spike
([migration.md](migration.md) §7). Pairing and trust changes require the security-reviewer agent and human
cryptographic review before wider use.

## 1. Fixed points

- Existing pairs do not re-pair; pins are P-256 and unchanged (D04, APPROVED).
- New pairing exists only over QR (`docs/QR_PAIRING_V1.md`, §8.2); legacy offers from unpinned devices are
  refused in `Pairing.swift` `receive` (`case "pairing.offer"`, guard `registry.identityKey(for:) != nil`) [V].
- A pin changes only through a QR pairing session with a local Accept (`replacePin` → `PinWriteResult.replaced`) [V].
  The earlier wording "never changes over the network" is replaced by this statement everywhere (review R8).

## 2. Existing pairs

Nothing to enrol: both sides already hold the other's pin. The first TLS connection is authenticated by the
pin through the chosen identity mechanism ([identity-model.md](identity-model.md) §5 or §6). Under I-B this is
**as strong as the v1 reconnect** (each session needs a fresh signature by the identity key). Under I-C it is
weaker by the `Vmax` mint-and-leave window ([identity-model.md](identity-model.md) §3); the earlier sentence
that the first TLS connection is "as strongly authenticated as the last v1 reconnect" is withdrawn for I-C. [P]

## 3. The unauthenticated bootstrap state (R3) [P]

First trust cannot rest on an authenticated TLS connection, because none exists yet. It is made an explicit,
narrow state instead of a flag that widens the normal listener.

### 3.1 State definition

| Property | Rule |
|---|---|
| Existence | a **pairing listener** exists only while the Mac has an active QR offer (one active offer per Mac, local expiry, in memory; QR §6.1 [V]). No offer → no listener. |
| Where | a separate port or ALPN (`telun-pair/1`), never the normal listener (D22 OPEN). The normal listener **never** admits an unpinned peer, whatever the user is doing. |
| What it accepts | only the pairing messages below. Anything else closes the connection. |
| Channel type | a distinct `PairingChannel` with **no** `peerIdentity`. The `SecureChannel` of [architecture.md](architecture.md) §3 is created only from the normal listener, only after authentication, and always has a pinned peer. A pairing channel cannot be passed to the router. |
| Limits | one locked attempt per offer; connection cap and timers of QR §7.3 (`QR_STEP_MILLIS` 15 s, `QR_AWAIT_DONE_MILLIS` 130 s on Android [V]); pre-authentication message size caps; failed attempts are not retried silently (QR §6.3). |
| Exit | the offer expires, is consumed, or is cancelled → the listener closes; state returns to normal. |
| Trust effect | none until the Accept step and the verified messages below. "A link alone never creates state." |

### 3.2 How QR establishes trust (I-B, with the exporter) [P, S3]

QR payload (unchanged, QR §3.2 [V]): `pid` (lookup), `ps` (one-time secret), `mid` (Mac deviceId), `mfp = SHA-256(Mac
identity public key)`. The phone therefore knows *which* Mac identity to expect before any network byte: this is the
server authentication that TLS alone cannot give, and the reason there is no TOFU on the phone side.

```
TLS (anonymous both ways: throw-away certificates; exporter exp, SPKI hashes spkiS (scanner), spkiO (offerer))
1 scanner → offerer : qrpair.bind  { pid, nonce, binder = HMAC(HKDF(ps,"telun-qr2 binder"), pid ‖ nonce ‖ spkiS ‖ spkiO ‖ exp) }
      offerer checks pid against its single active offer, then the binder. Failure → close, nothing sent (cheap: one HMAC).
2 offerer → scanner : qrpair.offerer_auth { IK_O, deviceId, name, transports, SIG_O over ctx("telun-qr2 offerer", pid, spkiS, spkiO, exp, …) }
      scanner checks SHA-256(IK_O) == mfp, deviceId == mid, SIG_O. Failure → "This is not the Mac you scanned".
3 scanner → offerer : qrpair.scanner_auth { IK_S, deviceId, name, platform, transports, SIG_S over ctx("telun-qr2 scanner", …) }
      offerer checks SIG_S, deviceId not its own, platform statement, then the trust rules of QR §6.4.
4 offerer shows Accept (with the check code, derived from ps and exp so a relayed or raced attempt differs); the user accepts.
5 offerer → scanner : done (MAC under a key derived from ps and exp); scanner → offerer: done
6 offerer writes the pin: replacePin compare-and-set (R3-2) [V]; scanner writes the pin after step 2/5.
7 verification connection: both dial the NORMAL listener; the normal mutual authentication succeeds. Only then is the pair marked paired.
```

Why this is not an unauthenticated trust grant: the scanner authenticates the offerer by `mfp` (a MITM cannot
produce the Mac identity signature over the live `exp`); the offerer authenticates the scanner by `ps`, then by
`SIG_S`, then by a human Accept. A MITM relaying between them has different `exp` and SPKIs per leg, so the
binder and both signatures fail. The binder is checked before any identity is disclosed, so an anonymous
client learns nothing about the Mac. The residual attacks of QR v1 remain unchanged: a photographed or shared
QR can race the real phone (QR §9.5, §9.15b), mitigated by single-offer lock, expiry and the Accept step.
Differences from QR v1 to review: the key schedule and `session_key` hand-over disappear (the pair uses TLS
afterward); the check-code derivation changes; point validation of received keys (QR §5.2) still applies to the
identity keys. If S3 fails, the same flow runs under I-C with the binder over the SPKI hashes only; the
offerer is then authenticated by the identity certificate chain against `mfp` ([identity-model.md](identity-model.md) §6),
and the phone side is still authenticated by `ps` and `SIG_S` (relay is excluded because the scanner already
authenticated the offerer). [P, to review]

### 3.3 Capability and "born TLS"

`transports` in both auth messages is signed. When both sides list `tls13-v1`, the new pair is created in state
`TLS_REQUIRED` ([migration.md](migration.md) §4), so a freshly paired device is never in `V1_ONLY`, and the pairing
protocol needs no v1 session. When one side does not list it, QR v1 on the v1 port is the only path (coexistence).
Which QR version the Mac shows during coexistence (`v=1` or `v=2`) is OPEN (D24a): a single code is displayed; an
older phone scanning `v=2` gets the existing "Update Telun" message (QR §3.2 [V]).

## 4. Mac-to-Mac (TLN-0015) [P direction, OPEN decision]

The bootstrap above is platform-neutral: the scanner role is a role, not a platform. A second Mac can play the
scanner role, which needs `platform: "macos"` to be an accepted authenticated statement (QR v1 accepts only
`"android"`, QR §4.3, and forbids Mac↔Mac in §8.2 items 3 and 5 [V]). That is a deliberate change to QR §8.2 and needs the
security-reviewer first.

| Option | How the scanner obtains `pid`/`ps`/`mid`/`mfp` | Assessment |
|---|---|---|
| M1 camera | the second Mac scans the first Mac's QR | no QR scanner code on macOS was found in this investigation [U]; needs camera permission |
| M2 pasted pairing URI | the same `bridgey://pair?…` string carried out-of-band (AirDrop, Messages, paste) | same secret and checks as the QR; the carrier sees the secret, which a photographed QR also exposes to whoever sees it; mitigated by single use, short expiry, Accept [P] |
| M3 short code compared or typed | a 6-digit code | **not proposed**: there is no pre-authentication source (no `mfp`), so a human-compared short code over an unauthenticated exchange is the shape that produced F1; only a commitment-based SAS protocol with review could change this |

M1 and M2 reuse the bootstrap of §3 with no new trust primitive; M2 can ship without any camera work. Which is
chosen, and whether the interim recovery paths removed in QR §8.2 item 6 stay removed, is OPEN (D25). No unpinned
dial path returns in any option: the offerer waits, the scanner dials only the pairing listener.

## 5. Per-device state

Transport state (ratchet, BLE admission key, BLE state) is kept **outside the pin record**, keyed by deviceId (UUID
value) and `SHA-256(identity public key)`; rules in [migration.md](migration.md) §5. Under I-B there is no
`leafGeneration`. The earlier fields `minTransport`, `leafGeneration`, `bleMinVersion` in the pin record are replaced
by that design.

## 6. Authorization stays separate

A completed pairing or authentication establishes "this is device X". What X may do is decided later by
application policy that this migration does not change: per-feature opt-ins (`features.update`,
`FeatureApplicability`), the KVM opt-in `KVM_INPUT` and the Accessibility service, active-session routing
(`receive`, `deviceAddressedMessageKinds`), BLE allow-lists (`PeerDelivery`), per-device consent for files and
notifications ([threat-model.md](threat-model.md) §5).

> **Note 2026-12-11 (Phase C).** Where this document says a freshly paired device is never in `V1_ONLY` (born TLS), that needs the QR decisions D24 and D24a, which are not opened. In Phase C new pairs start in `V1_ONLY` and reach `TLS_REQUIRED` only after a successful `tls.auth` ([migration.md](migration.md) §9).
