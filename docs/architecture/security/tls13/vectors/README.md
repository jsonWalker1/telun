# tls.auth test vectors

Shared vectors for the signed context of `tls.auth` ([wire.md](../wire.md) draft 1, section 5). They are the contract between the Kotlin and
the Swift implementations: both must rebuild the same bytes and accept or reject the same signatures. **Test keys only**, published in the JSON.

| File | Purpose |
|---|---|
| `tls-auth-v1.json` | the vectors: inputs (ids, exporter, leaf and identity public keys), the frames (`hello`, `auth_*`, `ok`), 2 positive and 16 negative cases |
| `generate.py` | creates the JSON (Python + the `openssl` CLI). Contexts are deterministic; ECDSA signatures are random, so the committed JSON is the reference and the script is only needed to make a new version |
| `check.swift` | independent check with Swift/CryptoKit: `swiftc -O check.swift -o /tmp/vc && /tmp/vc` |
| (Android) | `experiments/tls-exporter-spike/android`, `--es mode vectors`: runs the same cases on the device with the platform provider (Conscrypt) |

## What each case proves

A case holds `ctx_hex` (the exact context bytes), `signature_hex` and `expected_valid`. An implementation must (1) build the context from the
inputs plus the case's `overrides` and the role to check, compare it with `ctx_hex` byte for byte, then (2) verify the signature (DER ECDSA
P-256 over SHA-256, public key of the signer role) and compare with `expected_valid`.

Negative cases change **one** thing and expect rejection: the role (an acceptor signature checked as a dialer one and the reverse), one bit of
the exporter, either deviceId, either TLS leaf key, either identity key. Each is run for both signers where it applies, so every field of the
context is shown to be covered by the signature.

## Status (2026-12-10)

Three independent implementations agree on all cases: Python with OpenSSL (the generator verifies every case it writes), Swift/CryptoKit
(20/20 checks including that the private keys match the public keys), Android on a Samsung S23 Ultra, API 37, provider `AndroidOpenSSL` (18/18).
These are spike-level checks: **no production code exists yet**. When the production Kotlin and Swift implementations exist, their unit tests
must load this file (copy at build time, do not fork the data) and must fail if it changes without both sides being updated.

## Not covered

Signatures over the real hardware keys (random `k`, nothing to compare), the TLS exporter itself (covered by the spikes), wire framing errors
(oversize, truncated, out-of-order frames: still to be written as negative frame vectors), `H(IK)` for keys that are not valid P-256 points.
