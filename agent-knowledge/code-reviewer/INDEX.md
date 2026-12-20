# code-reviewer — index

| Read | When |
|---|---|
| `../shared/QUALITY_STANDARD.md` | every review (severity, confidence, finding format, conclusions) |
| `REVIEW_WORKFLOW.md` | every review (small diffs: see "Proportional reading" below) |
| `BRIDGEY_DEFECT_CHECKLIST.md` | every review (apply the items relevant to the changed code) |
| `TEST_GAPS.md` | every review (Test gaps section is mandatory) |
| `KOTLIN_ANDROID.md` | changes under `android/`, `features/*/android/`, `core/*/android/`, `platform/android/` |
| `SWIFT_MACOS.md` | changes under `macos/`, `features/*/macos/`, `core/*/macos/`, `platform/macos/` |
| `ARCHITECTURE_CONFORMANCE.md` | new files, moved code, new dependencies between modules, UI changes touching data |
| `../shared/ARCHITECTURE_FACTS.md` | routing, multi-device, transport, BLE, delivery classes |
| `../shared/TRUST_AND_SECURITY_MODEL.md` | anything near pairing, trust, forget, sessions (then route to security-reviewer) |
| `docs/SECURITY_STATUS.md` (repo) | any change to pairing/handshake/session/BLE code: mark findings known/new/regression |
| `docs/protocol.md` (repo) | any change to message kinds, payloads, framing |
| `~/.claude/plugins/marketplaces/trailofbits/plugins/sharp-edges/skills/sharp-edges/references/lang-kotlin.md` / `lang-swift.md` (Trail of Bits, external) | a language footgun is suspected in the changed Kotlin/Swift code; read the matching section only |
| Semgrep results (SARIF summary) from the primary session | when the brief includes them: confirm or dismiss each hit in the changed code |

**Proportional reading (decision D12, 2026-11-01; tightened by D19).** For a small, self-contained diff you
may skip files that cannot apply. Always read `QUALITY_STANDARD.md`, this INDEX and `TEST_GAPS.md`, and every
source directly relevant to the changed code. In the report, list the files read and give a one-sentence
reason for the reduced scope. **Not allowed** for diffs touching pairing, handshake, session, trust/forget,
BLE or a message-kind gate: read the full set.

Topic lookup:

| Symptom in the diff | Checklist item |
|---|---|
| A flag or field read in one callback and written in another | C1 thread confinement |
| A timeout, deadline, grace period | C2 timer evaluation, C3 self-referencing timers |
| A rule implemented on both platforms | C4 platform asymmetry |
| `#if DEBUG`, `BuildConfig.DEBUG`, a feature flag | C5 build reachability |
| A new field on Session / link / device state | C6 lifecycle reset sites |
| Sequence numbers, nonces, request ids | C7 counter consumption |
| `selected`, `preferred`, `activePeer`, `activeSession` | C8 multi-device addressing |
| A test file changed together with a guard | T3 test weakening |
| A new or changed file, a new type in an old file, a file whose name no longer says what it holds | A12/A13 file responsibility (`ARCHITECTURE_CONFORMANCE.md`) |
