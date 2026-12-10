# QR Pairing v2: technical spike plan

Status: **a plan only. Nothing was run, built or installed for this document.** Labels as in
[README.md](README.md).

Purpose: answer the UNKNOWN items of the design with the smallest possible experiment, without
touching production code, the Trust Registry or the identity keys of the real apps.

## 1. Rules for the spike

- Separate code: a throw-away Swift command-line or app target and a throw-away Android module in a
  scratch directory outside the production source tree. They are not part of `./build.sh` output.
- Separate keys: new keys with a spike-only Keychain service, a spike-only Keystore alias and a spike
  application id. The production keys, aliases, services, `applicationId` and bundle ID are not used
  or modified.
- No Trust Registry access, no pairing files, no existing pins.
- Own devices only (S23 Ultra on Android 16, MacBook M4), isolated network.
- Third-party code (for example a certificate library) is read before it is built; build scripts of
  untrusted dependencies are not run without the owner's approval.
- Each experiment has a PASS and a FAIL criterion. A spike result is a decision input, not a
  decision.

## 2. Experiments

| ID | Question | Method | PASS | FAIL | APIs |
|---|---|---|---|---|---|
| SP-01 | Can both platforms generate a P-256 key in hardware-backed storage and sign with it? | generate, sign a fixed message, verify with the public key | signature verifies on the other platform | key cannot be created, or the signature does not verify | Android: `KeyPairGenerator` with `AndroidKeyStore`, `Signature SHA256withECDSA`. Apple: `SecKeyCreateRandomKey` with `kSecAttrTokenIDSecureEnclave`; for comparison CryptoKit `SecureEnclave.P256.Signing.PrivateKey` |
| SP-02 | Can the Mac get a TLS identity (`SecIdentity`) whose private key is in the Secure Enclave? And can the existing CryptoKit blob be used? | (a) create the key as a permanent `SecKey` in the Secure Enclave, build a self-signed X.509 certificate, store both in the Keychain, query the identity; (b) try to expose the CryptoKit blob as a `SecKey` | (a) an identity is returned and a TLS server can use it; (b) either result is recorded | no identity can be formed, or it needs entitlements the app does not have | `SecKeyCreateRandomKey`, `SecCertificateCreateWithData`, `SecItemAdd`, `SecIdentityCreate…` / query by label, `sec_identity_create`; certificate DER built by hand or with an audited library (options: hand-built minimal DER signed by `SecKeyCreateSignature` with `ecdsaSignatureMessageX962SHA256`; Apple's `swift-certificates`, UNKNOWN whether it signs with a `SecKey` or a Secure Enclave key) |
| SP-03 | Does Android TLS 1.3 sign the client and server CertificateVerify with an AndroidKeyStore key through a custom key manager? | `SSLContext` "TLSv1.3", a custom `X509ExtendedKeyManager` returning the Keystore key and its self-signed certificate, `SSLServerSocket` and `SSLSocket` | mutual handshake completes, negotiated protocol is TLSv1.3, the signature algorithm is `ecdsa_secp256r1_sha256` | handshake fails, falls back to 1.2, or the key cannot be used | `SSLContext.getInstance("TLSv1.3")`, `KeyManager`, `X509ExtendedTrustManager`, `SSLSocket.getSession().protocol` |
| SP-04 | Is SHA-256 of the SPKI identical across platforms? | the same key on both: compute `SHA-256(SPKI)` from the Android certificate and from the Apple certificate, plus the 26-byte prefix plus point construction, and compare with an `openssl` computation done by the owner outside the apps | all three agree for 20 random keys | any difference | Android `Certificate.getPublicKey().getEncoded()`; Apple `SecKeyCopyExternalRepresentation` plus the prefix, or `SecCertificateCopyKey`; CryptoKit `derRepresentation` |
| SP-05 | Does a Mac TLS server accept an unknown self-signed client certificate on the pairing listener and refuse it on the main listener? | two `NWListener` instances with different `sec_protocol_options` | pairing listener hands the client SPKI to the app and completes; the main listener refuses an unknown key | an unknown key is accepted on the main listener, or the SPKI is not reachable | `NWParameters(tls:)`, `sec_protocol_options_set_local_identity`, `sec_protocol_options_set_peer_authentication_required`, `sec_protocol_options_set_verify_block`, `sec_protocol_metadata_copy_peer_public_key` or the certificate chain accessors |
| SP-06 | Does the Android client reject a Mac certificate whose SPKI hash differs from `fp` before sending any byte? | custom `X509ExtendedTrustManager` doing the hash check; a server with a wrong key | the handshake fails; a packet capture shows no application data | any application byte is sent | `X509ExtendedTrustManager.checkServerTrusted` |
| SP-07 | Does the same check work on the Mac side client (for later Mac to Mac or tests) and is the ALPN visible in the callback? | `sec_protocol_options_add_tls_application_protocol`, read the negotiated protocol inside the verify block | ALPN readable at verify time on both platforms (decides whether option (a) in ARCHITECTURE 5.2 is even possible) | not readable | `sec_protocol_metadata_get_negotiated_tls_protocol_version`, `sec_protocol_metadata_get_negotiated_protocol`; Android `SSLSocket.getHandshakeApplicationProtocol()` |
| SP-08 | Pairing authentication mechanism: does R1 run inside TLS between the two platforms with matching bytes? | port only the transcript, binder and one message pair (M1, M2) into the spike; compare against vectors from an independent reference | identical bytes on both platforms | any difference | the v1 core is the model (`QrPairingV1.swift`, `QrPairingV1.kt`) read-only; copy, do not edit |
| SP-09 | Are session resumption and 0-RTT really off? | run a client twice; capture both with Wireshark; try sending early data and offering a ticket | no `NewSessionTicket` message, no PSK extension in the second ClientHello, early data refused | a ticket is issued or accepted | Apple `sec_protocol_options_set_tls_tickets_enabled(false)`, `sec_protocol_options_set_tls_resumption_enabled(false)` (effect on TLS 1.3 UNKNOWN); Android: no public switch known (UNKNOWN); fallback: close tickets by not offering them and rejecting any PSK on the server |
| SP-10 | Replay protection: can a recorded exchange be replayed? | record SP-08 flows; replay the first message on a new connection | rejected | accepted | spike harness |
| SP-11 | Behaviour when a connection is interrupted at each step | kill the client or server between messages, toggle Wi-Fi | both sides fail within the timer; no leftover listener; no state | a hang or a leaked listener | spike harness |
| SP-12 | Does the Android identity key sign inside the TLS handshake while the screen is locked and the app is in the background? | run SP-03 from a foreground service with the screen off | works as in the foreground, or a clear failure | silent failure | `KeyGenParameterSpec` flags: `setUserAuthenticationRequired(false)` is the current default (VERIFIED, no flag set) |
| SP-13 | Do both platforms enforce the 91-byte SPKI rule? | feed certificates with explicit EC parameters, compressed points, P-384 | the spike's own validator rejects them; the platform may or may not | the validator accepts one | spike code |
| SP-14 | Sizes: does the QR fit and scan? | generate the v2 string; render at the Mac window size; scan on the S23 | scan success rate at least 19 of 20 | below | ZXing core 3.5.3 (VERIFIED dependency), `CIQRCodeGenerator` |

## 3. Order

1. SP-01, SP-02, SP-03, SP-04: the key and certificate foundations. If SP-02 fails the design needs
   variant B or a new approach, and the owner must hear it first.
2. SP-05, SP-06, SP-07, SP-09, SP-13: the TLS behaviour.
3. SP-08, SP-10, SP-11, SP-14: the pairing construction and robustness.
4. SP-12: background behaviour.

## 4. Deliverable

A short report with, for each experiment, PASS or FAIL, the exact API calls used, the platform
versions, the captures (Wireshark files kept outside the repo), and the list of surprises. No code
from the spike moves into production without the owner's decision and a normal implementation plan.
