# TLS 1.3 over TCP and Noise over BLE — target architecture proposal

**Status (2026-12-25): the control connection and QR pairing run over TLS 1.3 only. The V1 transport is removed, there is no migration and no fallback.**
The normative documents are [wire.md](wire.md) (`tls.auth`), [pairing-tls.md](pairing-tls.md) (QR pairing over TLS, ALPN `telun-pair/1`),
[identity-model.md](identity-model.md), [decisions.md](decisions.md) and [HISTORY.md](HISTORY.md). The rest of this directory is the
design that led there and is marked where it no longer applies. The TLS transport was cut over cleanly on `feature/tls-clean`
(2026-12-13, "clean cut"): the application-layer AES-GCM record layer, the V1 handshake, the per-device ratchet
(`V1_ONLY → TLS_ANNOUNCED → TLS_REQUIRED`) and port 42459 do not exist in the code; TLS listens on 42458 and the macOS floor is 15.
BLE keeps its own link encryption and is outside this cut (see [architecture.md](architecture.md) §7). The control channel was never
independently reviewed as a whole and the new pairing composition still needs the human cryptographic review (decisions.md, M12);
this is noted, not a blocker for implementation work.

The analysis of the removed application-layer record layer is only in the git history (see [docs/removed-material.md](../../../removed-material.md)).

## Documents

| Document | Contents |
|---|---|
| [architecture.md](architecture.md) | Layers, transport adapters, TLS configuration, secondary connections, heartbeat/reconnect/roaming, BLE adapter, performance validation plan |
| [identity-model.md](identity-model.md) | How the existing P-256 identity authenticates TLS and Noise; authentication strength; I-A/I-B/I-C; lifecycle and revocation (revision 2) |
| [pairing.md](pairing.md) | Existing pairs, the unauthenticated bootstrap state and QR flow, Mac-to-Mac (TLN-0015) (revision 2) |
| [migration.md](migration.md) | **Superseded by the clean cut** (no migration happened). Kept as design history: forget and recovery semantics, BLE state |
| [threat-model.md](threat-model.md) | Assets, attackers, mitigations, residual risks, transport security versus application authorization |
| [decisions.md](decisions.md) | Every decision with its status and the evidence it rests on (revision 2) |
| [remediation.md](remediation.md) | Answer to the independent security review R1–R6: matrix, what changed, what still blocks |
| [wire.md](wire.md) | **Normative draft 1** of `tls.auth`: handshake order, signed context, acceptor protection, signing budget, key lifecycle, failure classes (2026-12-10) |
| [phase-c-plan.md](phase-c-plan.md) | **Superseded by the clean cut.** Phase C plan for a migrating control connection; kept as history. Sections 15 to 17 record the C1 and C2 hardening evidence |
| [AUDIT_2026-12-10.md](AUDIT_2026-12-10.md) | Internal audit of the whole design with the spike evidence: 14 findings, none blocking (not an independent audit) |
| [protocol/test-vectors/tls13/](../../../../protocol/test-vectors/tls13/README.md) | Shared `tls.auth` test vectors (JSON), generator and independent checkers |
| [interfaces.md](interfaces.md) | Design of the production types and contracts for `tls.auth`: sans-I/O core, ports, state machines, budget and admission, `SecureChannel`, adapters, test plan, phasing (draft 2) |
| [P9_MEASUREMENTS.md](P9_MEASUREMENTS.md) | Round 1 measurements: signing and leaf cost, listener flood, reserved-slice test, idle connections, proposed limits |
| [HISTORY.md](HISTORY.md) | How the design got here: timeline, decisions with reasons, wrong turns and corrections |
| `experiments/tls-exporter-spike/` | The throwaway spikes and their `RESULTS.md` observations are no longer in the tree: see [docs/removed-material.md](../../../removed-material.md) |

File names in these documents that are not in the tree (`experiments/`, `docs/qr-pairing-v2/`, `KEY_USE_LIMITATION_DESIGN.md`, the knowledge base, planning notes) belong to material that is kept in the git history only; see [docs/removed-material.md](../../../removed-material.md). The documents that record the design process are history: where one says it is superseded, believe that.

## Conventions

Decision status: **APPROVED** (owner decided), **PROPOSED** (this document recommends, owner has not
decided), **OPEN** (no recommendation yet or several equal options), **BLOCKED** (cannot be decided until
a named spike or review delivers evidence).

Evidence labels: **[V]** verified in the repository or SDK files during the investigation · **[D]**
documented platform behaviour that was not exercised here · **[U]** unknown, needs a spike. A [D] or [U]
statement is never a decision.

Symbols are cited as `File.ext` `symbol`; line numbers are avoided because the working tree changes.
Source baseline: the T0 discovery report (`tls13-t0-discovery.md`, kept outside the repository with the
owner's personal planning notes). Where this specification differs from T0, the difference is stated in
the relevant document (notably: revision 2 prefers the exporter-bound per-session signature over an identity-issued certificate,
see [identity-model.md](identity-model.md) §3 and §7, and BLE carries more message kinds than T0 stated,
see [architecture.md](architecture.md) §7.4).

## Not decided here

Direct use of the Secure Enclave key as TLS identity, the cipher for Noise, the Mac-to-Mac pairing
method, the QR-over-TLS protocol, certificate lifetime, port versus ALPN, whether BLE keeps its current
message kinds, and every performance target. They are listed with their status in
[decisions.md](decisions.md). Human cryptographic review remains required before any wider use; the
project rule is that it is noted, not a blocker for implementation work.

## Out of scope

Implementation and tests; the Gaming UDP proof of concept (not in this repository; outside the
production scope, D31); QUIC; Rust FFI (not chosen, D08); cloud or relay transports (the project is
local-first and has no server component).
