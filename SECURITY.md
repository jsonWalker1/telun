# Security policy and model

## Supported versions

Telun is pre-release software. Security fixes are applied to the latest `main`
branch only. Do not use it yet for sensitive production workflows.

## Reporting a vulnerability

Please report it **privately**, not in a public issue. Use GitHub's private
vulnerability reporting: the **Security** tab of this repository, then
**Report a vulnerability**.

Include the affected commit or version, reproduction steps, impact and any
suggested mitigation. Do not include real clipboard or notification content or
real device logs; redact addresses and identifiers. This is a one-person project:
expect an acknowledgement within a few working days, not a service-level agreement.

## Threat model

The LAN is hostile. Attackers may advertise arbitrary mDNS records, observe and
modify traffic, replay frames, race connections, and exhaust resources. A
previously paired device may later be compromised. The operating system and its
secure key store are trusted; denial of radio/network service and a fully
compromised local OS are outside the model.

Security goals are mutual peer authentication, confidentiality and integrity in
transit, visible first-pairing consent, replay-resistant side effects, least
plugin privilege, and complete revocation of local trust.

## Current transport

The control connection and QR pairing run over **TLS 1.3 only**; the earlier
application-layer record layer, its handshake and the migration path were removed, and
there is no fallback to them (status 2026-12-25, see
[docs/architecture/security/tls13/README.md](docs/architecture/security/tls13/README.md)).
Each side authenticates with its long-term P-256 identity and the peer's pinned
identity, not with mDNS names or the public Web PKI; the specification is
[wire.md](docs/architecture/security/tls13/wire.md) and
[pairing-tls.md](docs/architecture/security/tls13/pairing-tls.md), the attacker model is
[threat-model.md](docs/architecture/security/tls13/threat-model.md). The Bluetooth LE link keeps its
own link encryption and is outside the TLS design: it is a separate custom
channel that has not had the review the TLS part has had, and it is off until the
user turns it on.

**This has not been independently audited.** The control channel as a whole and the QR
pairing composition still need an independent cryptographic review; the internal audits
are in the same directory. Do not read this document as a claim of complete defense
against an active network attacker.

## Design goals

- Generate a long-term P-256 signing/authentication key per installation using
  Android Keystore or macOS Keychain/Secure Enclave where available. Private
  keys are non-exportable when the platform supports it.
- Pair by scanning a one-time QR code shown on the Mac with the phone, then compare the
  6-digit check code both devices show and Accept on the Mac
  ([QR_PAIRING_V1.md](docs/QR_PAIRING_V1.md),
  [pairing-tls.md](docs/architecture/security/tls13/pairing-tls.md)). Use platform
  cryptographic APIs and constant-time comparisons; never implement primitives locally.
- Pin the peer's long-term public key, rather than trusting mDNS names or the public
  Web PKI. Authenticate the full pairing transcript before persisting trust.
- Generate unpredictable message IDs, deduplicated per session (replay across
  connections is prevented by fresh TLS session keys), and make state-changing
  handlers idempotent. Reject expired pairing messages and
  impossible protocol transitions.
- Apply frame, string, queue, transfer-size, rate, and connection limits before
  expensive decoding or allocation. Stream file bytes and verify their declared
  SHA-256 before completion.
- Treat clipboard, filenames, and notification data as sensitive. Production
  logs use short ID prefixes and state transitions and no IP addresses; no payload bodies,
  derived keys, pairing secrets, tokens, or full fingerprints.

First pairing protects against an active attacker on the network only when the
user scans the QR code of the intended Mac and compares the check codes on both
screens. The UI must not offer an automatic confirmation path.

## Revocation and rotation

"Forget device" deletes its pinned key, permissions and pending transfers, then
closes the connection. Re-pairing is
required afterward. A compromised paired peer can access only capabilities the
user granted until it is revoked.

There is no key-rotation protocol: to change a key, forget the device and pair
again. Local identity reset invalidates all pairings.

## Privacy defaults

There is no telemetry, advertising identifier, account, cloud relay, or remote
analytics. LAN features communicate directly between paired devices. Sensitive
OS access requires explicit permission. Global and per-device switches gate
feature execution; permission-light features default on. Mac media control
defaults off and requires a locally selected player and Automation consent. Telun
does not weaken platform background/privacy controls to obtain clipboard or
notification data.

Remote call requests are accepted only from an authenticated paired session,
travel inside the authenticated TLS session, and are subject to per-peer feature policy,
strict phone-number validation, and rate limiting. Android requires local
confirmation by default. The higher-risk direct-call path is a separate local
opt-in and never handles a platform-recognized emergency number directly.
