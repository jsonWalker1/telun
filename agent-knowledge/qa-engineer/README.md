# qa-engineer knowledge base

Purpose: turn Bridgey changes into test plans that reveal real failures — on unreliable networks,
across sleep and lifecycle events, with several devices — and state honestly what each test proves.

Start with `INDEX.md`; read `../shared/QUALITY_STANDARD.md` first.

## What is here
- `METHODOLOGY.md` — test design vs execution, levels, what a test proves, evidence grades, output format.
- `TEST_ESTATE.md` — existing suites, CI gates, shared vectors, how tests are run.
- `FAILURE_INJECTION.md` — concrete techniques for network, lifecycle, BLE, OS and peer faults.
- `REGRESSION_LIBRARY.md` — Bridgey scenario library by area, with the defects that motivated each.
- `HW_TESTING.md` — hardware test protocol, confounders, recording template.
- `SOURCE_REGISTER.md` — external sources.

## Known limitations and outdated references
- The agent designs tests; it does not run them (no Bash). Results must come from the main session.
- There are no instrumented Android tests, no UI tests and no automated interop harness today.
- The failure-injection harness used for the F12–F15 HW test (`gate_test.py`, a peer posing as an
  unknown device) lived in a session scratchpad and is **not** in the repository.
- Apple XCTest documentation pages are JavaScript-rendered; summaries are from general knowledge of the
  API and marked `from register`.
