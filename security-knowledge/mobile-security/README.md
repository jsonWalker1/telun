# Mobile security sources

Stored locally:
- [`owasp-masvs-v2.1.0-crypto.md`](owasp-masvs-v2.1.0-crypto.md) — MASVS v2.1.0 category text and
  controls MASVS-CRYPTO-1/-2 (CC BY-SA 4.0, verbatim with attribution header). High-level
  controls only; use as a checklist frame, not for protocol analysis.

Metadata only (no local copy — any claim about their content is "no local source"):

| id in sources.yaml | What to look up there | Bridgey code it concerns |
|---|---|---|
| `apple-cryptokit`, `apple-cryptokit-p256-x963-init` | P256 key agreement/signing, x9.63 decoding behaviour, AES.GCM, HKDF | `macos/Sources/BridgeyMac/ProtocolCrypto.swift`, `Pairing.swift` |
| `apple-keychain-services`, `apple-secure-enclave`, `apple-platform-security` | key storage classes, access control, Secure Enclave limits | Mac identity key storage |
| `android-keystore` | key attestation, StrongBox, key-use authorizations | Android identity key storage |
| `android-keyagreement`, `android-cryptography` | JCA ECDH behaviour, recommended/deprecated APIs | `PairingCoordinator.kt` |
| `owasp-mastg` (v2.0.0, 2026-06-30) | Android/iOS crypto testing chapters | test planning |

P1 decision: whether to store Android pages (CC BY 4.0 if confirmed) and MASTG crypto chapters
(CC BY-SA 4.0) locally, so the offline reviewer can cite them.
