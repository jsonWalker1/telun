# TLS 1.3 over TCP and Noise over BLE — target architecture proposal

**Status: PROPOSAL, revision 2 (after the independent security review). Nothing in this directory is implemented. Revision 2 has not been re-reviewed.** Since 2026-12-10 the central mechanism (I-B, `tls.auth`) has been exercised by spikes on real hardware keys, see [HISTORY.md](HISTORY.md), and has a normative draft in [wire.md](wire.md); the spikes are evidence, not a review. Written 2026-12-03 on
`feature/multi-mac-attention`; the implementation branch is `feature/tls13-transport` (created from
`develop`, empty). This is a reviewable specification, not an implementation plan. It does not change
what `SECURITY.md`, `docs/SECURITY_STATUS.md` or `docs/protocol.md` say about the shipped code.

The shipped transport today is TCP with newline-delimited JSON and application-layer AES-GCM
(`docs/record-layer-v2-analysis.md` §2–§3), not TLS. `RecordLayerV2` exists on both platforms but is not
wired to any transport (`protocol/record-layer-v2.md`).

## Documents

| Document | Contents |
|---|---|
| [architecture.md](architecture.md) | Layers, transport adapters, TLS configuration, secondary connections, heartbeat/reconnect/roaming, BLE adapter, performance validation plan |
| [identity-model.md](identity-model.md) | How the existing P-256 identity authenticates TLS and Noise; authentication strength; I-A/I-B/I-C; lifecycle and revocation (revision 2) |
| [pairing.md](pairing.md) | Existing pairs, the unauthenticated bootstrap state and QR flow, Mac-to-Mac (TLN-0015) (revision 2) |
| [migration.md](migration.md) | State model and transition table, failure scenarios, forget/recovery state, milestones, spikes, tests (revision 2) |
| [threat-model.md](threat-model.md) | Assets, attackers, mitigations, residual risks, transport security versus application authorization |
| [decisions.md](decisions.md) | Every decision with its status and the evidence it rests on (revision 2) |
| [remediation.md](remediation.md) | Answer to the independent security review R1–R6: matrix, what changed, what still blocks |
| [wire.md](wire.md) | **Normative draft 1** of `tls.auth`: handshake order, signed context, acceptor protection, signing budget, key lifecycle, failure classes (2026-12-10) |
| [phase-c-plan.md](phase-c-plan.md) | Phase C plan, revision 2 (control connection over TLS): decisions with status labels, port, discovery, state machine (R1-R4) and open questions, announcement field, rotation, scheduler map, verification strategy, milestones C1-C11 (2026-12-11, plan only) |
| [AUDIT_2026-12-10.md](AUDIT_2026-12-10.md) | Internal audit of the whole design with the spike evidence: 14 findings, none blocking (not an independent audit) |
| [vectors/](vectors/README.md) | Shared `tls.auth` test vectors (JSON), generator and independent checkers |
| [interfaces.md](interfaces.md) | Design of the production types and contracts for `tls.auth`: sans-I/O core, ports, state machines, budget and admission, `SecureChannel`, adapters, test plan, phasing (draft 2) |
| [P9_MEASUREMENTS.md](P9_MEASUREMENTS.md) | Round 1 measurements: signing and leaf cost, listener flood, reserved-slice test, idle connections, proposed limits |
| [HISTORY.md](HISTORY.md) | How the design got here: timeline, decisions with reasons, wrong turns and corrections |
| `experiments/tls-exporter-spike/` (repository root) | The throwaway spikes (Mac Swift, Android Kotlin), `RESULTS.md` with every observation, `README.md` how to reproduce |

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

Implementation and tests; the Gaming UDP proof of concept (`GamingUdpFraming.swift/.kt`; outside the
production scope, D31); QUIC; Rust FFI (not chosen, D08); cloud or relay transports (the project is
local-first and has no server component).
