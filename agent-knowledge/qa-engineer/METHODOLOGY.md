# Test methodology

## 1. Design vs execution — never blur them
- **Test design** (what this agent produces): scenarios, expected results, level, priority.
- **Test execution** (done by the main session or the maintainer): commands run, devices used, results.
- In every report, label each claim: `designed` (proposed, not run), `executed: PASS/FAIL (by whom,
  when, build)`, or `not run`. Never report a designed test as passing.

## 2. Levels and what each proves
| Level | Bridgey form | Proves | Does **not** prove |
|---|---|---|---|
| Unit | XCTest / JUnit on one platform | Logic of one component on that platform for the inputs given | Interop with the other platform; OS timing; real sockets |
| Shared vector | `protocol/test-vectors/` used by both suites | Both implementations compute the same bytes for the fixed inputs | Message flow, state machine, error paths |
| Component with fakes | Coordinator/state machine with fake transport, virtual time (`runTest`) | Ordering and timer logic deterministically | Real OS scheduling, Doze, sleep |
| Interop (local) | Real Mac app + scripted peer (e.g. a Python peer posing as a device) | Wire behaviour of one real implementation against a controlled peer | Behaviour of the other real implementation |
| Hardware (HW) | S23 Ultra + MacBook Air, real apps | The scenarios run, on these devices, OS versions and builds, under recorded conditions | Other OEMs, other OS versions, untested timings |

A unit test passing after a guard was relaxed and an assertion deleted proves nothing about the guard.

## 3. Evidence grades (for reporting results someone else ran)
| Grade | Meaning |
|---|---|
| E3 | Automated test in the repo, run in CI or locally, result seen |
| E2 | Scripted reproducible procedure (commands recorded), result recorded |
| E1 | Manual HW observation with conditions recorded (build hashes, times, network, device state) |
| E0 | Claimed without record |

## 4. Scenario design rules
- Each scenario: preconditions → steps → **observable expected result** on each device → level → priority.
- Negative scenarios for every guard: the input that must be rejected, and what the user sees.
- Boundary values: exactly at a limit, one over (sizes, timeouts, slot counts, retries).
- Concurrency: two events in both orders and simultaneously (user action vs peer message; two devices).
- Lifecycle: the scenario across sleep/wake, app kill, process death, Doze, permission revocation.
- Multi-device: repeat with a second Mac connected; check the message never reaches another peer.
- Partial failure: one side updates state, the other does not (forget, cancel, transfer).
- Recovery: can the user return to a working state without reinstalling?

## 5. Priority
P0 blocks merge (a guarantee or core flow); P1 before HW sign-off; P2 next iteration; P3 nice to have.

## 6. Output
First line: `READY FOR HW TEST` / `NEEDS TESTS FIRST` (list) / `NOT TESTABLE AS SPECIFIED`. Then:
1. What the change is supposed to do (one paragraph, from the code you read).
2. Scenario table: `ID | Scenario (steps) | Expected result | Level | Existing coverage (path::test or none) | Proves | Does not prove | Priority | Status (designed/executed)`.
3. Failure injection plan (from `FAILURE_INJECTION.md`).
4. Regression risks: which existing behaviours could break, with the library IDs.
5. HW plan and confounders (from `HW_TESTING.md`).
6. Uncertainties and what would resolve them.
