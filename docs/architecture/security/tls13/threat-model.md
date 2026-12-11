# Threat model

Status: PROPOSAL, for the TLS 1.3 / Noise target architecture. It is an input to the security-reviewer
and to human cryptographic review, not an audit. Finding ids (F1…F17, SV2-F7/F8) are those of
`docs/SECURITY_STATUS.md` and `docs/record-layer-v2-analysis.md`. Evidence labels: [V] verified,
[D] documented, [U] unknown.

## 1. Assets

| Asset | Where |
|---|---|
| Control messages: clipboard, files, notifications (incl. content and call info), SMS and phone data, telemetry, find-device, calls | control channel, BLE link |
| Screen frames and camera frames | video channel |
| Pointer, key and text events injected on the phone (KVM) | input channel → `KvmInputInjector` → Accessibility service |
| Identity private keys | Secure Enclave / Keychain (Mac), AndroidKeyStore (phone) |
| Pins (the trust registry) | `MacTrustRegistry`, Android trust store |
| Local availability of the link | listener, BLE slots |

## 2. Attackers

| Id | Attacker | Capability |
|---|---|---|
| A1 | Active LAN attacker | read, inject, drop, delay, replay, reset TCP; spoof mDNS; run a rogue peer; connect to listeners |
| A2 | Passive observer | observe traffic and metadata on the LAN and BLE advertisements |
| A3 | Nearby BLE attacker | connect to the GATT service, exhaust slots, rotate addresses, sniff |
| A4 | Photographer or leaker of a QR code | holds `ps`, `mfp`, `mid` for a short window (QR §9.5, §9.15b) |
| A5 | Downgrader | a form of A1 that tries to force v1 or the old BLE handshake |
| A6 | Holder of a stolen or lost paired device | has the device unlocked or locked |
| A7 | Malicious or compromised **paired** peer | authenticates correctly, then misbehaves |
| A8 | Malicious local app on either device | out of scope except for Keychain/Keystore access control |

## 3. Security requirements and how the architecture meets them

| Requirement | Mechanism (PROPOSED unless noted) | Closes |
|---|---|---|
| Confidentiality and integrity of all TCP traffic against A1/A2 | TLS 1.3 records (APPROVED) | F3, F4, F5, F6 for TCP once v1 is retired |
| Mutual device authentication | exporter-bound per-session identity signature (I-B, primary) or an identity-issued per-launch certificate (I-C, fallback, weaker by the `Vmax` window), checked against pins (identity-model.md §3–§7) | spoofing by A1 |
| No trust on first use | verify block rejects unknown deviceIds; pairing only via QR session | rogue-peer pairing (F1 class) |
| Replay protection | in-connection: TLS record sequence numbers; across connections: fresh keys per connection; across handshakes: signatures cover per-connection material (I-B exporter, Noise `h`); certificates are replay-harmless because TLS `CertificateVerify` proves key possession | F3, F6; BLE replay |
| 0-RTT prohibition | tickets, resumption and early data off and verified by E1–E7 (architecture.md §4.1a, tests T2, S9); no application byte before authentication | early-data replay of commands |
| Downgrade protection | per-device state model with explicit override and no fallback after TLS failure (migration.md §3); the pairing listener is exempt | A5 after the first TLS session |
| Session binding | secondary channels bound by a single-use token issued on the authenticated control channel; Noise signature covers `h`; optional exporter | cross-channel and cross-session confusion |
| Forward secrecy | TLS 1.3 (EC)DHE; Noise XX ephemerals | compromise of an identity key does not expose past traffic |
| Fail-closed errors | connection closed, no detail to the peer, no fallback (architecture.md §9) | oracle and downgrade-by-error |
| Revocation | local `forget` deletes the pin; no CRL (local-first) | A6 partially (see residuals) |
| Hardware-held identity | unchanged; identity key never leaves Secure Enclave / Keystore | key theft by A8 within platform guarantees |

## 4. What TLS and Noise do not give

- **Authorization.** An authenticated connection means "this is paired device X". It says nothing about what
  X may do (§5).
- **Metadata hiding.** Connection existence, endpoints, timing and approximate message sizes remain visible
  to A1/A2. Mac and phone IPs and the discovery adverts are not protected.
- **Idempotence of application commands.** TLS prevents replay of records; it does not stop a peer from
  sending the same logical command twice. `messageId`, `transferId` and per-feature ids remain necessary.
- **Admission and availability.** TLS handshakes are heavier than a v1 `pairing.offer`; unauthenticated
  connection limits (`admitIncoming`, QR §7.3) must be re-measured (performance test P9). BLE slot
  exhaustion (SV2-F8) is not addressed by Noise.
- **Compromised endpoints.** Malware with the user's rights on either device defeats everything here.
- **TLS stack bugs.** Using the platform stack means accepting its vulnerabilities and its update cadence:
  macOS updates for Network.framework; for Android, API 31+ platform Conscrypt, whose patching depends on
  the vendor's updates and, where available, system module updates [D] (not verified here). Telun does not
  carry its own TLS code, so it neither patches nor audits it.

## 5. Transport security versus application authorization

| Question | Answered by | Where |
|---|---|---|
| Is this really device X? | transport authentication against the pin | TLS verify / Noise payload |
| May X talk to me at all? | trust state: pinned, not blocked, transport state (migration.md §3) | trust layer (`MacTrustRegistry`, `ConfirmGate`) |
| May X use feature F on me? | per-feature opt-in, both sides (`features.update`, `FeatureApplicability`) | application layer |
| May X's message kind arrive over this transport? | allow-lists: `PeerDelivery.bleKindsPhoneToMac`/`bleKindsMacToPhone`, `coreMessageKinds`, `deviceAddressedMessageKinds` | adapter + router |
| May X inject input on my phone? | `KVM_INPUT` opt-in and the Accessibility service permission (`KvmInputInjector`) | application + OS |
| Which of several connected devices does a message belong to? | routing: only the active session consumes feature messages; device-addressed kinds per peer | router |

None of these checks may be dropped because "the channel is now TLS". A7 (a paired but misbehaving peer)
is stopped only by the application-level checks, never by the transport.

## 6. Residual risks (explicit)

1. **Pre-ratchet window** (A5): until a pair reaches `TLS_REQUIRED` (in `V1_ONLY`, or in `TLS_ANNOUNCED` before its deadline) it can be held on v1 by an attacker who
   blocks TLS. Level equals today's v1. Mitigation is a short coexistence (migration.md §3, §5).
   *Update 2026-12-11:* there is no deadline any more (migration.md §9, rule R2): a pair leaves this window only through a successful `tls.auth`, so the window has no end by itself and is bounded by the owner's decision on D35 (OPEN) and by the user's actions; the level stays that of v1.
2. **Photographed or shared QR** (A4): unchanged by this migration; QR §9.5 residual "Limited".
3. **No remote revocation** (A6): a lost phone stays trusted by the Mac until the user forgets it on the
   Mac, and vice versa. There is no server to push a revocation. Under I-B nothing portable is ever minted; under I-C a minted credential lives until `Vmax`. A time-limited certificate does not
   help, because the identity key on the lost phone can issue new leaves; only `forget` does.
4. **Pre-authentication parsing** (I-C only; I-B parses only a throw-away certificate and a bounded `tls.auth` message): the verify path parses a certificate from an unauthenticated peer
   with platform code; hostile input is a risk to test (T4).
5. **BLE** remains a separate, custom-keyed protocol (Noise): its authentication signature, role binding
   and cipher choice need human cryptographic review; admission/slot exhaustion (SV2-F7/F8) stays open.
6. **BLE scope**: the allow-lists carry clipboard, call and SMS-related kinds as well as media
   (`PeerDelivery`); the confidentiality of those depends on the Noise design being right.
7. **Stored ratchet state** can be cleared by the user (app data), reopening the window for that pair.
8. **No human cryptographic review has occurred**, and the specification is not an audit. Public statements
   must not claim otherwise (`plan/risks.md`: never say "audited").
9. **Telemetry of downgrade attempts** is local only; there is no central visibility, by design.

## 7. Items the reviewer is asked to examine first

- identity-model.md §3 (authentication strength, mint-and-leave), §5 I-B signature context and message order, §6 I-C verification;
- identity-model.md §8 and architecture.md §7 Noise payload signature, role and unknown-key-share analysis, cipher limits;
- migration.md §3 state machine and transition table, §5 state store, and the unratcheted window;
- architecture.md §7 `Noise_XXpsk0` admission and message order; pairing.md §3 bootstrap flow;
- architecture.md §4.3 secondary-channel token (single use, scope, expiry);
- pairing.md §3–§4 before any QR-over-TLS or Mac↔Mac option is chosen.
