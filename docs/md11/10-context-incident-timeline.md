# MD-11 / 10 — Context & Incident Timeline

Read-only audit + design, 2026-10-13, base `a568282` + uncommitted Diagnostics V1. Builds on 03 (what
existed before V1) and 08 §5–7 (what V1 can / cannot measure, minimal data model). This document
does **not** repeat those. It answers one question: what must the existing `BridgeyDiagnostics` +
`LinkDiagnostics` add so that the Health Engine can rebuild one incident end to end? No new
subsystem and no parallel logging framework.

Legend: **[K]** code · **[R]** risk · **[D]** recommendation · **[N]** unverified.

---

## 1. What we record today (inventory from code)

Ring buffer: `BridgeyDiagnostics`, 200 events in memory, lost on restart, exported manually.

| Layer | Android events | macOS events |
|---|---|---|
| Network | `net/link_changed` (default network lost) | — |
| Discovery / presence | — (presence is only an in-memory snapshot) | — |
| Transport | `transport/listener_started`, `transport/disconnected`, `link/listener_down` | same + `transport/local_network_denied` |
| Session / link | `pairing/connection_started`, `pairing/connected`, `protocol/session_failed`, `link/outage_started`, `link/connect_failed` (1st / changed / every 10th), `link/recovered` (`durationMs`, `attempts`) | same; on the Mac `protocol/message_dropped` (one message dropped, the session stays) and `protocol/message_flood` (too many, session closed) instead of `session_failed` |
| Identity / trust | none (an identity mismatch shows only as reason `auth_error` in an outage) | same |
| Reconnect decisions | `reconnect/scheduled`, `reconnect/attempt` | same |
| Features | `feature/resynced` (notifications / media — **request sent**), notification / media / calls / transfer / routing events | notification / media / calls / clipboard / transfer events; no `feature/resynced` |

Persisted: only `OutageSummary`, the **last** outage per trusted peer (Android SharedPreferences
`bridgey.diagnostics` `outage.<deviceId>`, Mac UserDefaults `diagnostics.outage.*`). Removed on forget.

Export: schema 2, `peers[]` (state, `lastReceivedAgeMs`, attempts, last disconnect / connect, open +
last outage) + `events[]`; ids as 8-character prefixes; no IPs, BSSIDs or content.

## 2. Gaps in the incident timeline

An incident timeline is: *context before → first symptom → detection → decisions → actions → results
→ transport recovered → features recovered → closed*. Per layer:

| Layer | Missing | Why it matters |
|---|---|---|
| Network | Mac: any network event (no `NWPathMonitor`, no wake, see 02). Android: only "default lost", not "available / changed / still on Wi-Fi" | Cannot tell "network changed" from "peer died" |
| Discovery | `lastDiscoveredAt`, advert lost / found, address count & kind (v4 / v6 / link-local, never the value) | Cannot tell "discovered but unreachable" from "not discovered"; stale endpoint (05, 08 F2) |
| Transport / session | `lastReceivedAt` stored **with** the outage (today only live `lastReceivedAgeMs`); which side dialed the recovering session (own dial / inbound) | Real detection time; attribution |
| Identity / trust | `trust/identity_mismatch` (once per peer per key), `trust/forgotten`, `pairing/unsolicited_offer` (09 F1–F3) | Tells "cannot connect" apart from "refuses to connect" |
| Features | `feature/resynced` is the request, not the result; no Mac counterpart; photo sync / telemetry not covered | "Transport up, feature stuck" is invisible |
| Decisions | Only `reconnect/scheduled`; no record of **why** (backoff vs network event vs discovery) or what was skipped | Needed for any Health Engine evaluation |
| Linking | Events are not linked to an outage; across >200 events or a restart the order is lost | Timeline cannot be rebuilt after the fact |

**[K] Two consistency issues found now:**
1. Clocks: outage times use wall-clock time (`System.currentTimeMillis` / `Date`), while liveness uses
   monotonic time (`elapsedRealtime`). A clock change during an outage distorts `durationMs`.
   **[R]** low.
2. The export-button text on both platforms still says the log contains no "device identifiers"
   (Android `MainActivity.kt:1043`, Mac `BridgeyApp.swift:819`). Schema 2 adds 8-character prefixes.
   **[D]** Change the text before committing V1 (for example "…addresses, or full device
   identifiers"), or treat the prefix as a pseudonymous label.

## 3. Design: incident = an outage with an id (extend, don't add)

**[D]** Reuse `LinkOutageTracker` as the incident owner. It already opens, persists and closes per peer.

- **Incident id**: a short random token created in `openOutage`, stored in `OutageSummary`, and added
  as an optional `incident` field to every `DiagnosticEvent` for that peer while the outage is open
  (the same optional-field pattern as `peer`, `durationMs`, `attempts`). This links network /
  discovery / decision / feature events without a new event system.
- **Phases** stored in `OutageSummary` (timestamps only):
  - `lastReceivedAt`;
  - `detectedAt` (= today's `startedAt`);
  - `firstDiscoveredAt` after detection;
  - `firstReachableAt` (TCP connected);
  - `authenticatedAt` (= today's `endedAt`);
  - `firstTrafficAt` (first message after auth);
  - `featuresRestoredAt` (all requested resyncs confirmed, or timeout).
- **Decision record**: one event per decision change, not per tick. Fields: `decision/<action>`,
  outcome = rule token (`backoff`, `network_available`, `discovery_changed`, `blocked_identity`), plus
  `attempts`.
- **Result record**: `link/recovered` gains `by` = `own_dial` | `inbound` | `unknown`. With
  `firstTrafficAt` this gives the attribution in §4.
- **History**: keep the last **N = 20** closed `OutageSummary` records per peer (a ring) instead of 1,
  as one JSON array per peer under the existing key. Size: about 20 × 300 B × peers, which is
  negligible.

## 4. Real effect vs coincidence (attribution rule)

An action is credited with the recovery only if **all** of these hold:
1. this side performed the action (`decision/*` with the same incident id);
2. the recovering session was **dialed by this side** after the action (`by = own_dial`);
3. it authenticated within the action's window (e.g. ≤ 30 s, as in POC-2 `attributeOutcome`);
4. traffic followed (`firstTrafficAt` within e.g. 15 s of authentication) — a silent authenticated
   session does not count (POC-1 rule).

Otherwise the result is `coincidental` (the peer dialed in, or the network returned on its own) or
`unknown`. Only credited results may ever feed POC-2 learning. **[N]** The windows (30 s / 15 s) are
assumptions to check against the hardware exports.

## 5. Retention

| Data | Where | How long |
|---|---|---|
| Event ring (incl. incident ids) | memory | 200 events, process lifetime (as today) |
| Open incident (`OutageSummary` + phase timestamps) | persisted | until closed; marked `app_restarted` on the next start (as today) |
| Closed incidents | persisted | last 20 per peer **and** at most 30 days; deleted on forget (as today) |
| Live per-peer state (`peers[]`) | memory | process lifetime |
| Learning experiences (POC-2, if ever wired) | persisted | ≤ 200, 14-day half-life (POC-2 design) |

No new store: the same SharedPreferences / UserDefaults keys, with a JSON array instead of one object.

## 6. Privacy and safety rules (unchanged principles, made explicit)

- **Never**: IP addresses, hostnames, SSID / BSSID, MAC addresses, notification / clipboard / file
  content or names, phone numbers, contact names, account ids, key material or fingerprints.
- **Allowed**: tokens from fixed vocabularies (`LinkReason`, decision rules, address *kind* and
  *count*), durations, counts, timestamps, 8-character device-id prefix (pseudonymous), feature names.
- Every new field must come from an enum or be a number. The `token()` sanitiser (`[a-z0-9_.-]`, ≤ 64)
  stays the last line of defence, not the primary one.
- Export stays manual and user-initiated. Persisted history is per trusted peer and is deleted
  with the peer.
- Tests must assert that the new fields contain no address or content (extend `LinkDiagnosticsTest`).

## 7. Order (each step usable on its own)

1. **Commit V1 after the hardware test** (FINAL_REPORT §6.1). Fix the export-button text first (§2).
2. `lastReceivedAt`, `by` (own_dial / inbound), `firstTrafficAt` in `OutageSummary` → real detection
   time and attribution (08 "smallest step").
3. Incident id on events + history of 20 + 30-day cap.
4. Discovery fields (`lastDiscoveredAt`, address kind / count) + `trust/identity_mismatch`.
5. Confirmed feature resync (Android notifications / media first; Mac counterpart).
6. Decision records once the shadow Health Engine (07 §8) exists. Its decisions are the first
   producer.

Steps 2–4 are diagnostics only (no behaviour change, no wire change). Step 5 may need a small
"resync done" acknowledgement. **Check whether existing messages already imply it before proposing
any wire change.**

## 8. Open questions
- Is 200 in-memory events enough for one incident with a long outage? (The tenth-repeat throttling
  should keep it small. **[N]**, check on hardware.)
- Should the Mac get `net/*` events before or together with the `NWPathMonitor` fix (02)? Logging
  only first is cheaper and fits "diagnostics first".
- Can "first traffic after auth" be taken from `lastReceivedAtMillis` without a new hook? **[N]**
  Likely yes (it is updated on every read).
