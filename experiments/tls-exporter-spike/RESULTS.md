# TLS exporter spike — results (2026-12-09)

Setup: Mac (macOS 27.0.1, Network.framework, mutual TLS 1.3 only, identity imported in memory) ↔ Samsung S23 Ultra (API 37, Conscrypt SSLContext "TLSv1.3"), plus OpenSSL 3.6.4 client. Label `EXPORTER-bridgey-auth-v1`, 32 bytes. OBSERVED, one run per direction.

| Direction | TLS | Suite | Exporter equal on both ends |
|---|---|---|---|
| OpenSSL → Mac server | 1.3 | AES-256-GCM | yes |
| Android dialer → Mac server | 1.3 | AES-128-GCM | yes (80c9f567…5ef4) |
| Mac dialer → Android acceptor | 1.3 | AES-256-GCM | yes (8bf2a4b0…0ec5) |

Notes:
- Both peers presented exactly one certificate (mutual TLS works on both stacks).
- Android: null context and empty context give the same value (RFC 8446). macOS: `sec_protocol_metadata_create_secret` works with no context; the empty-context variant returns nil. Use no context.
- S4: on macOS the leaf identity is imported with `kSecImportToMemoryOnly`; nothing is written to a keychain.
- Not tested: Xiaomi (API 29, exporter API needs 31), identity-key signing over the exporter (S1/S2/S5), retry/battery behaviour.

## S4b — throw-away leaf generated at runtime, in memory only (2026-12-09, later run)

Both ends generate a fresh P-256 key and a self-signed X.509 (hand-built DER, ecdsa-with-SHA256) at start; no PKCS#12, no files.
- macOS: CryptoKit key → `SecKeyCreateWithData` → `SecCertificateCreateWithData` → `SecIdentityCreate` → `sec_identity_create`. Keychain dump afterwards: 0 matching entries. OpenSSL client also completed mutual TLS 1.3 against it.
- Android: `KeyPairGenerator("EC")` (software, `OpenSSLECPrivateKey`) + `CertificateFactory` DER → in-memory PKCS12 `KeyStore` → `KeyManagerFactory`.

| Direction | Exporter equal on both ends |
|---|---|
| Android dialer → Mac server | yes (12ec5abb…d9a6) |
| Mac dialer → Android acceptor | yes (a5520115…1221) |

Risk: `SecIdentityCreate` is an undocumented Security.framework SPI (declared via `@_silgen_name`). It works on macOS 27.0.1 today; it can break with any macOS release and is not acceptable for the Mac App Store. Alternatives to evaluate if needed: a private temporary keychain file (deleted after use), or a `SecIdentity` from a PKCS#12 built in memory (S4 path, which needs a PKCS#12 encoder).
Not covered yet: `tls.auth` signature by the real identity keys (Secure Enclave / Keystore) over the exporter, Android API 31/32, Xiaomi.

## S-A — `tls.auth` over the TLS exporter with the real hardware identity keys (2026-12-09)

Dialer = Samsung S23 Ultra, identity key in Android Keystore (`isInsideSecureHardware=true`, securityLevel=1 = TEE, DIGEST_SHA256, EC P-256).
Acceptor = Mac, identity key in the Secure Enclave (CryptoKit `SecureEnclave.P256.Signing`, spike binary without special entitlements worked).
TLS: throw-away in-memory leaves on both sides (S4b), TLS 1.3 mutual, trust-all TLS verify; authentication only by `tls.auth`.
Signed context: `"telun-tls-auth-v1"`, role, both deviceIds, SHA-256 of both leaf public keys (x9.63), exporter (32 B), all length-prefixed.
Flow: dialer signs first and sends `AUTH <pub> <sig>`; acceptor verifies (pin) and only then signs its own context; dialer verifies against its pin.
First connection pins the peer key (stand-in for QR pairing); later connections must match the pin.

| Case | Result |
|---|---|
| pair (first connection, both keys pinned) | OK both directions |
| normal (second connection) | OK |
| normal after pairing, repeated later | OK |
| forged: pinned public key claimed, signature by another key | acceptor REJECT (signature invalid for this session) |
| replay: genuine signature from the previous connection | acceptor REJECT (signature invalid for this session) |
| tamper: signature over a different exporter (what a relaying MITM would produce) | acceptor REJECT |
| acceptor with a different identity key than the pinned one | dialer REJECT (not the pinned one) |

Observed side effect (confirms review finding F2): in the last case the dialer had already sent its signature to the unpinned acceptor before rejecting it. The signature is bound to that session and unusable elsewhere, but the dialer discloses its public key and a valid signature to an unauthenticated acceptor.
Limits: pins are held in memory / SharedPreferences, deviceIds are constants, one dial direction with tls.auth (Android dialer → Mac acceptor), no retry/backoff, no forget interplay, only API 37 and one Mac.

### S-A, reverse direction: Mac dialer → Android acceptor (2026-12-10)

Same keys and context format (roles swapped: dialerId `mac`, acceptorId `phone`). Mac identity key persisted as a Secure Enclave blob between runs, phone key in Keystore (TEE).

| Case | Result |
|---|---|
| pair, then normal (twice) | OK both ways |
| forged (pinned key claimed, signature by another key) | phone REJECT |
| replay (signature of the previous connection) | phone REJECT |
| tamper (signature over a different exporter) | phone REJECT |
| phone with a new identity key (app data cleared) | Mac REJECT (not the pinned one) |

Observations: in the last case the phone (no pin after the data clear) had already paired the Mac and signed before the Mac rejected the phone's key — the same early disclosure as F2, now from the acceptor side because the spike pairs on first contact. One run logged `BindException: EADDRINUSE` from a second listener started by a double launch; the connection itself went through the first listener.
Both directions are therefore verified on real hardware keys (Secure Enclave and Android TEE) with the same context format.

## S4c — Mac alternatives to the SecIdentityCreate SPI (2026-12-10)

- `sec_identity_create_with_certificates` (public, SecProtocolTypes.h) takes a `SecIdentityRef`, so it does not remove the need for one. No help.
- A modern PKCS#12 (PBES2/PBKDF2, AES-256-CBC, HMAC-SHA256 MAC, OpenSSL 3 default) imports with `SecPKCS12Import` + `kSecImportToMemoryOnly` and completes mutual TLS 1.3 (OpenSSL client, subject CN=spike-mac). Public API, no legacy 3DES needed. OBSERVED once on macOS 27.0.1. The app would have to build the PKCS#12 bytes itself (ASN.1 + PBKDF2 + AES); not written yet.
- Not tried: temporary private keychain file (`SecKeychainCreate` is deprecated), PKCS#12 without encryption.

## S4d — the app builds its own PKCS#12 in memory (2026-12-10)

Swift (`p12Identity` in `mac/tlsspike.swift`): ephemeral P-256 key + hand-built self-signed X.509, packed into a PKCS#12 by hand (ASN.1), imported with `SecPKCS12Import` + `kSecImportToMemoryOnly`, used for mutual TLS 1.3 (OpenSSL client OK, keychain dump: 0 entries).
Findings (OBSERVED, macOS 27.0.1):
- The MAC is required: a PKCS#12 without MAC fails with -26275 (errSecDecode).
- The private key must be in a **shrouded** (encrypted) key bag. With a plain key bag the import returns status 0 and the certificate but **no identity** — the same happens with a PKCS#12 made by OpenSSL (`-keypbe NONE`), so it is Apple's behaviour, not a bug in the hand-built file.
- Working recipe: certificate in a plain cert bag; key in a PKCS#8 shrouded key bag with PBES2 (PBKDF2-HMAC-SHA256, 2048 iterations, AES-256-CBC); MAC HMAC-SHA256 with the RFC 7292 appendix B KDF (2048 iterations); both bags carry the same localKeyID; password constant ("spike") — it protects nothing, the key only exists in this process.
- Uses CommonCrypto for PBKDF2 and AES-CBC (CryptoKit has no CBC). No private API.

## F1 data — file bytes and heartbeat on ONE tls.auth-authenticated TLS 1.3 connection (2026-12-10)

Android dialer (Keystore/TEE identity) → Mac acceptor (Secure Enclave identity), throw-away leaves from the hand-built PKCS#12 on the Mac. After `tls.auth` succeeded, the same connection carried 24 KiB chunk frames plus a heartbeat ping every 500 ms (answered by the peer in its read loop, no priority queue). 64 MiB random data each way, SHA-256 checked at the receiver. One run.

| | Result |
|---|---|
| A: phone → Mac, 64 MiB | received in 28.2 s (≈ 2.3 MiB/s), SHA-256 OK |
| B: Mac → phone, 64 MiB | received in 22.2 s (≈ 2.9 MiB/s), SHA-256 OK |
| Heartbeat RTT idle (3 s before the transfer) | n=6, p50 18 ms, p95 38 ms, max 71 ms |
| Heartbeat RTT during A (phone sending) | n=33, p50 1613 ms, p95 2503 ms, max 2850 ms |
| Heartbeat RTT during B (Mac sending) | n=46, p50 93 ms, p95 199 ms, max 606 ms |

Context: the phone's Wi-Fi link was 78 Mbit/s 802.11ac at RSSI −72 dBm (weak), so the throughput is limited by the radio, not necessarily by TLS; no non-TLS baseline was measured here, so no claim about TLS overhead.
Conclusion (OBSERVED): file data flows through the authenticated connection and verifies. Head-of-line blocking is real when the **phone is the sender**: ping waits behind the data already queued in the socket send buffer (≈ RTT × rate, a few MiB), so a heartbeat can be late by ~3 s. This is a property of sending bulk data and heartbeat on one TCP stream, not of TLS. With the current 30 s `heartbeatExpired` it survives; design consequences: treat any received bytes as liveness, consider a smaller `SO_SNDBUF` or a writer that interleaves heartbeats between chunks, and do not shorten the liveness timeout below ~10 s while a transfer can run.
Not measured: CPU/battery during the transfer, non-TLS baseline, many small files, Mac sender with a slow receiver.

## S-A v2 — `wire.md` draft 1 handshake (2026-12-10)

Order: `hello` → acceptor checks → `auth_acceptor` → dialer verifies against its pin → `auth_dialer` → acceptor verifies → `ok`.
Neither message carries a public key; both verify against pins provisioned **out of band** (each side's identity public key was read from its log and
installed on the other side, standing in for the QR pairing). Context includes `H(IK_dialer)` and `H(IK_acceptor)` taken from the local pin store.
Keys: Mac Secure Enclave (blob persisted between processes), phone Keystore TEE. Spike constants (placeholders, **not** P9 numbers): silent-close delay
500 ms, 3 signatures / 10 s per source, 6 / 10 s global, pre-auth frame cap 1 KiB. One run per case.

### Android dialer → Mac acceptor

| Case | Outcome | Mac signed? |
|---|---|---|
| normal, normal again | OK both ways | yes |
| `hello` names another acceptor id | acceptor closes, nothing sent, 536 ms | no |
| claimed dialer id is not a pinned peer | silent close, 588 ms | no |
| not a frame at all (HTTP text) | silent close, 645 ms | no |
| forged dialer signature (other key) | silent close, 555 ms | yes (it had already signed; the dialer is claimed-pinned) |
| replayed dialer signature of an earlier session | silent close, 664 ms | yes |
| signature over a different exporter (relay) | silent close, 662 ms | yes |
| 5 connections in ~8 s | 3 OK; #4 and #5 silent close, **no signature produced** | 3 of 5 |
| pending revocation of the dialer on the Mac | silent close | no |
| rogue acceptor: same deviceId, other identity key | the phone rejects the signature against its pin, **does not sign**, closes; the Mac never receives `auth_dialer` | the rogue signed, the phone did not |

### Mac dialer → Android acceptor (symmetry)

normal ×2 OK · forged, replay, tamper: silent close after 500 ms · pending revocation on the phone: silent close, no signature.

### Reading the results

- The reasons for a refusal are visible only in the local log; to the peer all refusals look alike (closed channel, ~0.5–0.7 s). A peer that claims a **pinned** id and reaches the signing step does get a signature, which is the inherent exposure of acceptor-first (audit A2).
- The signing budget and the revocation check stopped the hardware key from being used (signature counter did not move) [OBS].
- The silent-close timings of the three pre-signing refusals differ by ~110 ms (536/588/645 ms), within the run-to-run noise of one sample; whether the timing leaks which check failed was **not** studied.
- Not covered: the real `isRevocationPending` source (a file/flag stands in), per-source accounting behind NAT, real P9 limits, Android API 31/32, a second Mac, the QR-over-TLS bootstrap.

## Note on the spike handshake versus `wire.md` draft 2 (2026-12-10)

The spike handshake (S-A v2) implements `wire.md` **draft 1**. Draft 2, after the security review, additionally puts the protocol `version` inside the
signed context, defines a state machine, re-checks pin/revocation before each signature, uses a /64 key for the per-source budget, and changes the failure
classes. The spike handshake was **not** updated; the shared test vectors (v2) and their checkers (Python+OpenSSL, Swift 22/22, Android device 20/20) follow draft 2.

## P9 round 1 (2026-12-10)

Summary and proposed limits: `docs/architecture/security/tls13/P9_MEASUREMENTS.md`. Raw observations (spike handshake = draft 1 plus a budget and an optional reserved slice via `RESERVED=n`):

- `bench-sign 300` (Mac, Secure Enclave): p50 4.4 ms, p95 4.6 ms, max 4.8 ms, 227 signatures/s; throw-away leaf + PKCS#12 import n=20: p50 2.3 ms, p95 3.0 ms.
- `--es mode bench` (phone, Keystore TEE): sign n=200 p50 3.1 ms, p95 4.1 ms, max 8.1 ms, 305 signatures/s; leaf + KeyStore + SSLContext n=20 p50 0.9 ms; whole phone→Mac connection n=10 p50 79.7 ms, p95 97.8 ms, max 102.8 ms.
- `flood 127.0.0.1 42900 600 8`, unbudgeted: 600 connections in 2.8 s = 215.5 conn/s, signed 600, connect→`auth_acceptor` p50 36.7 ms, p95 37.8 ms.
- Two floods (127.0.0.1 and the LAN address, 4 in flight, 400 each) with the draft budget: server counters accepted 415 / signed 19 / silent 414 / budgetDenied 396 (no reserve) and accepted 407 / signed 15 / silent 402 / budgetDenied 392 (reserve 2). Phone dials during the flood: 0 of 4 without the reserve, 4 of 4 with it (all after a warm-up dial that made the phone a known source).
- `slowloris 127.0.0.1 42900 300 20`: 300 TLS connections ready after 5 s and still ready after 20 s, Mac RSS 11 712 KB → 32 128 KB (≈ 68 KB each); a phone dial alongside succeeded.
- Not measured: CPU, battery, IPv6 /64, NAT, other hardware (see the P9 report, section 5).

## P9 round 2 (2026-12-10)

Report: `docs/architecture/security/tls13/P9_MEASUREMENTS.md` §6–9. Spike additions: `KEYMODE=addr|p64|p64known` and `RESERVED`/`BUDGET_*` on the Mac acceptor, `FLOOD_ACCEPTOR`, phone acceptor loop (`--ez listen true --ez loop true --ez quiet true`, `--ei bsrc`, `--ei bglob`).
- IPv6 (Mac: three global addresses in one /64, phone in the same /64; budget 5 per source, 20 global, reserve 10): real phone dials during a three-address flood: `addr` 4/4 (server accepted 609, signed 33), `p64` 0/4 (596, 16), `p64known` 4/4 (608, 20).
- Mac CPU (top, % of one core): unbudgeted flood 20.1 / 24.3 %, 22–25 MB; defended 3.1 / 3.0 %, ≈ 6.7 MB.
- Phone CPU (`top -b -d 2 -n 3 -p`): unbudgeted 71.4 / 74.0 / 64.5 % of one core, RES 142–156 MB; defended 17.8 / 17.5 / 10.5 %, RES ≈ 135 MB. Counters: defended accepted 198 / signed 6; unbudgeted accepted 831 / signed 829 in ≈ 15 s.
- `dumpsys batterystats` and `dumpsys cpuinfo` showed no change for the spike app during the flood and were discarded; no energy figure exists.

## P9 round 3 (2026-12-10)

Report: `P9_MEASUREMENTS.md` §10–11. Spike additions: Mac `PRE_RATE`, `PRE_PENDING` (admission before TLS), `FLOOD_TIMEOUT`; phone `--ei prerate`, `--ei prepending`, `--es mode burst --ei n --el gap`.
- Mac, flood over loopback (8 in flight, 0.3 s client timeout): budget only → server CPU 4.9 / 5.5 %, stats accepted 221, preDenied 0; budget + admission (20 per 10 s per source, 64 pending) → CPU 0.9 / 0.8 %, accepted 20, preDenied 201.
- Phone acceptor, flood over Wi-Fi (48 in flight, `FLOOD_TIMEOUT=1.5`): unbudgeted accepted 146 / signed 109; budget only accepted 99 / signed 3; budget + admission accepted 20 / signed 3 / preDenied 48; `top` showed 0.0–3.7 % CPU at the sampling moments (not a valid load measurement).
- Phone acceptor over IPv6 from the Mac: all 10 test connections timed out at 2 s although ping6 worked (inbound IPv6 TCP to the phone did not complete in this network); not investigated further.
- Burst of 8 dials/8 s: stalled after 3–4 dials, the server never received the fifth connection; screen locked (keyguard showing) while the app was in the background. No result.
- NAT burst repeated with an unlocked phone (keyguard hidden, app in the foreground), 8 dials, gap 1 s, Mac global limit 100: per-source limit 5 → 5 of 8 authenticated; 8 → 8 of 8; 10 → 8 of 8. The earlier locked-screen attempt is not counted.

## Phase B production code versus the spike (2026-12-10)

The PKCS#12 recipe of S4d (MAC HMAC-SHA256 plus a shrouded key bag, PBES2 PBKDF2-HMAC-SHA256 and AES-256-CBC) was reimplemented as `platform/macos/tls-transport` (`TlsLeafIdentityFactory`) and imports with `SecPKCS12Import` and `kSecImportToMemoryOnly`
on macOS 27.0.1; the production code also passes an independent parse (`/usr/bin/openssl x509`). New observation: the import flag exists only from macOS 15 (compile-time availability), so older systems must refuse, not fall back. The macOS loopback TLS 1.3 handshake, equal exporters and
leaf-key cross-matching were reproduced with the production adapter pieces (26 tests). The Android side first ran on a host JVM only; the phone run of the same day passed (see the closure note).

Closure note (2026-12-10): the Android exporter, Conscrypt and Keystore observations of Phase B passed on a real Samsung SM-S918B (Android 17), 8/8. Ticket/resumption/early-data behaviour is configured, not observed. macOS 13/14 behaviour is unobserved; the TLS path requires macOS 15 (interfaces.md D-B1).

## ALPN selection on the server side (2026-12-13; not the BLE "S6" of decisions.md)

Question (decisions.md "Pairing port"): can ONE listener per platform choose the protocol by ALPN, so that pairing and the control connection share a port?
Setup: Mac (macOS 27.0.1, Network.framework, `sec_protocol_options_add_tls_application_protocol`, env `ALPN=a,b`) ↔ Samsung S23 Ultra (API 37, Conscrypt `SSLParameters.setApplicationProtocols`, intent `--es alpn a,b`). TLS 1.3 only, throw-away in-memory leaf, mutual TLS. Server accepts `telun/1,telun-pair/1`. OBSERVED, one run per row.

| Server | Client offers | Result |
|---|---|---|
| Mac (loopback) | `telun-pair/1` | negotiated `telun-pair/1` on both ends |
| Mac (loopback) | `telun/1` | negotiated `telun/1` on both ends |
| Mac (loopback) | none | handshake OK, negotiated (none) |
| Mac (loopback), server accepts only `telun/1` | `telun-pair/1` | **handshake fails** (-9838 client, -9810 server) |
| Mac (loopback), server without ALPN | `telun/1` | handshake OK, (none) |
| Mac server ← phone dialer | `telun-pair/1` / `telun/1` | negotiated, phone reports the same |
| Mac server ← phone dialer | `bogus/9` | **handshake fails** (`SSLHandshakeException`, server -9810) |
| Mac server ← phone dialer | none | handshake OK, (none) |
| Phone acceptor ← Mac dialer | `telun-pair/1` / `telun/1` | negotiated, both ends report the same |
| Phone acceptor ← Mac dialer | `bogus/9` | **handshake OK, negotiated (none)** (no alert) |
| Phone acceptor ← Mac dialer | none | handshake OK, (none) |

Conclusions: (1) one listener on each platform selects by ALPN and each side can read the negotiated protocol after the handshake, so a shared port is technically possible. (2) **The two stacks differ on a non-matching or missing ALPN:** macOS server fails the handshake, Conscrypt server completes it with no protocol. The application must therefore **require the expected negotiated protocol after the handshake and close otherwise**; ALPN alone is not enforcement on Android. (3) Not tested: ALPN as the only gate against a pairing probe (a client offering no ALPN reaches the acceptor on both platforms), Android below API 31, ALPN with `tls.auth` on the same connection.
