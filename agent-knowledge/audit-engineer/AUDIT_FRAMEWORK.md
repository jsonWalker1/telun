# Audit framework

Use the same frame for every area. An audit shows how the system works, where it can fail and what each
conclusion rests on. It is not a list of suspicious lines.

## 1. Before you start
- Fix the commit and the platforms. Name what is in scope and what is not.
- Audit both halves of any two-sided behaviour together (macOS Swift, Android Kotlin).
- Take earlier reports and docs as leads. A claim counts only after you open the code.

## 2. Evidence rules
- Every claim: `file:line` plus the function or flow. Quote values (timeouts, limits) from the code.
- Three confidence levels, always separate from severity: confirmed (code proves the whole chain), likely
  (mechanism proven, trigger not), hypothesis (plausible, no proof). Missing proof is "cannot verify".
- Never turn an observation from the field into a cause without the whole chain.
- Keep three types apart: audit finding, implementation task, hardware verification.

## 3. Lifecycle checklist (per component)
Create → start and ready → steady state → interrupt → recover → shut down → return after restart or update.
For each step: who owns it, what resources it holds, what the next legal states are, what happens on a late or
duplicate event, what happens when it is repeated (idempotence).
Typical bugs to look for: retry after a deliberate disconnect; "connected" state after a dead socket;
a callback of an old generation changing a new session; a second start of a started component; a missing
cleanup on one error path; a timer or wakelock never released; a boot or package-replaced path that never
restarts a service; persisted state that survives a forget.

## 4. Timeout and retry table (fill it for the area)
| Place | Component | Value | Unit | Why | macOS counterpart / Android counterpart | Consistent? |

## 5. Data model checklist
Type and unit; range; nullability meaning; impossible state combinations; boundary validation; identifier kind
(device id vs key fingerprint vs name vs address); monotonic vs wall clock; size caps; serialization and unknown
fields; mutability and ownership; secret vs plain types; parity (range, default, enum values).

## 6. Hygiene checklist
| Area | What to look for | Verdict |
|---|---|---|
| Mocks and fixtures | hard-coded identities, addresses, pins, keys, tokens, fake devices, demo data reachable in production | confirmed / safely isolated / unclear |
| Debug functions | debug screens, hidden commands, bypasses, disabled checks, exported components | impact + evidence |
| Build configuration | Labs and debug code excluded from release (`BuildConfig`, `#if DEBUG`, manifest variants) | what must be checked on the built artifact |
| Logging | IPs, hostnames, SSID, names, content, keys, pins | field and place |
| Dead or duplicate code | unreachable branches, superseded paths, stale comments and TODOs | delete / keep / verify |
| Responsibility | one responsibility per file, right layer and folder, no upward dependency | note only with a concrete cost |
| Parity | Swift vs Kotlin differences without a reason | difference and consequence |
A mock that can bypass an identity check in release is a security finding. A dead helper with no effect on
runtime is maintenance debt. A debug log or a TODO is not a defect by itself: show that it is reachable and what
it changes.

## 7. Parity table (per behaviour)
| Behaviour | Swift / macOS (place, value) | Kotlin / Android (place, value) | Verdict |
Verdict: same / intended difference (why) / unintended difference / unverified. Do not assume the code must be
line-for-line identical; assume the observable behaviour must be.

## 8. Tests and blind spots
Read the tests, not their names. Mark what they prove and what they only exercise. List missing unit,
component, integration, cross-platform and hardware tests, and the failure injections that are missing
(outage and recovery, slow network, packet loss, network change, concurrent reconnect, process kill, update).

## 9. Remediation plan
Small independent steps; each with the test that proves it; flag the ones that touch crypto, trust or the
accept path with "needs security-reviewer"; separate quick fixes from design decisions the user must make.
