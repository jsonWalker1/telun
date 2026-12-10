# QR Pairing v2: open questions, contradictions and decisions

Labels as in [README.md](README.md). Nothing here is decided.

## 1. Open questions

| # | Question | Why it matters | How to answer | Needs |
|---|---|---|---|---|
| OQ-1 | Is the composition of a `ps`-keyed binder and MACs, certificate-based TLS authentication and identity signatures sound? (v1 OQ-1 carried over; RFC 9846 appendix F.1 says not to combine external PSKs with certificates unless another specification allows it, DOCUMENTED in v1 section 2) | the core of the protocol | cryptographer's review of `PROTOCOL.md` | human cryptographer |
| OQ-2 | R1 (v1 handshake inside TLS) or R2 (smaller, `ps`-MAC bound to both SPKI hashes)? | code size against reuse of a reviewed construction | decide after the first review; R2 is variant A only | owner and cryptographer |
| OQ-3 | What are the semantics of the one-time key change when the Mac gets a new TLS key? In v1 terms the phone sees a different Mac key, which is a *replacement* in `repair` mode and resets per-device settings (v1 decision D6) | a migration should probably keep settings | a special "key migration" mode, or accept the reset before the beta | owner |
| OQ-4 | Can the existing CryptoKit Secure Enclave identity (opaque blob, `IdentityKey.swift:60`) be used as a TLS `SecIdentity`? Likely not | decides whether the Mac needs a new key and whether every phone must re-pair | SP-02 | spike |
| OQ-5 | Fingerprint encoding: SHA-256 of the SPKI DER (proposed) or keep the X9.63 point hash of v1? | one definition for QR and TLS; a new QR version either way | owner decision after SP-04 | owner |
| OQ-6 | How does the phone find the pairing endpoint: second service `_bridgey-pair._tcp`, port in the QR, or a fixed port? (v1 rule: no endpoint in the QR) | discovery reliability against exposure | SP-14 for QR size; Android NSD with two service types is UNKNOWN | owner, spike |
| OQ-7 | Separate pairing listener plus own ALPN (proposed), or ALPN only? Is the negotiated ALPN readable inside the verify callback on both platforms? | the strength of the bypass protection | SP-05, SP-07 | spike, owner |
| OQ-8 | Variant A (identity key is the TLS key) or variant B (separate TLS key signed by the identity)? | re-pairing against a bigger protocol; the earlier T0 study recommended B | the spike and the owner | owner |
| OQ-9 | Half states: the phone pins before the Mac writes. Should the phone roll back a `created` pin when the first mTLS connection fails? Today (v1) it stays and the user pairs again | clarity for users against the risk of deleting a pin that was not created in this session | decide the rule | owner |
| OQ-10 | Do `sec_protocol_options_set_tls_tickets_enabled(false)` and `..._set_tls_resumption_enabled(false)` take effect for TLS 1.3 on Apple's stack? What is the Android equivalent? | no resumption is a requirement | SP-09 | spike |
| OQ-11 | `minSdk` is 26. TLS 1.3 in the platform Conscrypt is from API 29 (DOCUMENTED in the T0 study). Variant B also needs the exporter from API 31 | which Android versions the TLS path supports | decide the support floor; the S23 on Android 16 is not affected | owner |
| OQ-12 | Line limit for `qrpair.*` lines: v1 65,536 bytes, proposed 4,096 | smaller attack surface | decide with the cryptographer | owner |
| OQ-13 | URI scheme: keep `bridgey://pair` or rename to the Telun name? The project notes say the code is not renamed until the owner asks | QR compatibility and brand | owner | owner |
| OQ-14 | When the offer is LOCKED, should a second connection be refused at the TLS layer or accepted and answered `busy`? Answering at the application layer costs a TLS handshake per attempt | DoS cost against clearer errors | decide after SP-05 | owner |
| OQ-15 | Android Forget removes the pin with `apply()` (CURRENT_STATE_V1 F-1). Should it use `commit()` like the QR write? Separate fix, not part of v2 | revocation durability | a small separate change; test S-12 and H-10 | owner |
| OQ-16 | After the TLS cutover, what happens to plain-TCP reconnect for trusted peers (remove, or gate by a persistent "peer speaks TLS" flag)? | downgrade (T-19) | part of the TLS cutover plan | owner |
| OQ-17 | The v1 open questions about hardware behaviour remain: `com.apple.screenIsLocked` delivery (OQ-13 of v1) and `ContinuousClock` across sleep (OQ-14 of v1) | the offer must die on lock and sleep | H-03, H-04 | owner on hardware |
| OQ-18 | In R1, keep the application-layer signatures `SIG_M`, `SIG_P` although TLS CertificateVerify already proves key possession? | redundancy and review cost | cryptographer | cryptographer |
| OQ-19 | A typed short code (no camera) is excluded by v1 decision D5. If that changes, a PAKE (SPAKE2+ or CPace) would be needed and `ps` could no longer be 256 bits | accessibility against complexity | owner; no work now | owner |
| OQ-20 | Certificate validity and rotation: self-signed certificates have dates, which this design ignores. A key rotation is a key change, hence a re-pairing or a signed migration (v1 roadmap item 5) | long-term operation | later design | owner |
| OQ-21 | Can the certificate for the Mac's Secure Enclave key be built with a supported API? Apple has no public certificate builder; options are a hand-built minimal DER or a library (audit needed) | implementation cost and risk | SP-02 | spike, owner |
| OQ-22 | Does `docs/protocol.md` get corrected (it still mentions "TLS WebSocket")? | contributors may rely on it | the v1 spec already lists it (section 14, item 2) | owner |

## 2. Contradictions and doc issues found

| # | Finding | Label |
|---|---|---|
| C-1 | The assumption "the QR contains `ps` and `mfp`" is incomplete. The QR carries `pid`, `ps`, `mid`, `mfp`. `ps` is not sent anywhere; it keys a binder and MACs | VERIFIED |
| C-2 | `mfp` is the hash of the X9.63 point, not of an SPKI. The brief expected an SPKI hash | VERIFIED |
| C-3 | `docs/protocol.md` describes a "TLS WebSocket" and a six-digit code. The code uses plain TCP and QR for new pairing | VERIFIED (code), DOCUMENTED (the spec lists it) |
| C-4 | The QR v1 spec says an endpoint is never in the QR. A separate pairing port (option ii) would change that rule. It is a design rule of v1, not a security property | DOCUMENTED |
| C-5 | The earlier T0 TLS study recommended variant B (a separate TLS key bound with an exporter). This research leans to A. The two documents disagree on purpose; the reasons are in ARCHITECTURE section 4.3. T0 also found defects in its own §6.2 design | DOCUMENTED |
| C-6 | The v1 spec cites "RFC 9973 (which obsoletes RFC 8773)" and RFC 9846 appendix F.1. These citations were not re-checked here | DOCUMENTED, UNVERIFIED |
| C-7 | The v1 spec says the Secure Enclave identity is "implemented for new identities". The code has both `SecureEnclaveIdentityKey` and `SoftwareIdentityKey`, and `isAvailable` decides. So a Mac may run with a software key | VERIFIED |
| C-8 | Android's trust store is not encrypted and not hardware protected, while the identity key is. The pin store's integrity rests on the app sandbox and `allowBackup=false` | VERIFIED |
| C-9 | The `Phase.showing(uri:)` value holds `ps` for the whole offer | VERIFIED |

## 3. Decisions that need human approval

1. Variant A or B (OQ-8) and, with it, whether the Mac gets a new key and every pair is re-paired
   once (OQ-3, OQ-4).
2. R1 or R2 (OQ-2) and the scope of the cryptographer's review (OQ-1, OQ-18).
3. The fingerprint definition (OQ-5) and with it a new QR version and new vectors.
4. A separate pairing listener plus ALPN, or ALPN only (OQ-7), and how the phone finds it (OQ-6).
5. The support floor `minSdk` for the TLS path (OQ-11).
6. The migration of existing pairs and the removal of plain-TCP reconnect (OQ-3, OQ-16).
7. The URI scheme and QR format name (OQ-13).
8. Whether to fix Android Forget durability now (OQ-15).
9. Whether the spike may start, and which third-party libraries it may read and build (SPIKE_PLAN
   section 1).
10. Who performs the independent cryptographic review and when (before any use beyond the developer).

## 4. What this research did not check

- The Android initiator and `PairingCoordinator.kt` end to end (only the pin write and Forget sites).
- The `QrPairingWindow.swift`, `QrPairingScreen.kt` and camera code.
- The contents of `protocol/test-vectors/qr-pairing-v1.json` and the Python reference.
- Any hardware behaviour. Nothing was built, run or tested.
- Apple and Android TLS API behaviour: every statement about them is DOCUMENTED or UNKNOWN until the spike.
- The working tree has other uncommitted changes that were neither read nor touched.
