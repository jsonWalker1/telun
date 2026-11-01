# Bridgey agent ecosystem — individual audit

Evidence labels ([S], [H], [P1], [M]) are defined in `AGENT_INVENTORY.md`. Line numbers refer to
the agent file named in each section. No agent was run for this audit.

Ranking (strongest → weakest, by definition quality and observed output):
**security-reviewer > code-reviewer > qa-engineer > ux-designer ≈ product-manager.**
The last two cannot be ranked on behaviour: no retained run exists.

---

## 1. code-reviewer

### 1.1 Role-specific checks

| Requirement | In the definition? | Observed behaviour [H] (17 completed reports) |
|---|---|---|
| Understand the change's context before reviewing | Partly: "read the real files, check how the changed code is called" (`:13–16`). No requirement to read the intent, the spec, or `ARCHITECTURE.md` | Reports traced callers; context depended on the prompt |
| See what actually changed | **No.** No Bash ⇒ no `git diff`; no input contract | 4/17 reports state they could not run git; one: "I did not verify which lines are new and which were there before" (HandshakeGate hotfix review) |
| Prioritise by severity | Three levels (`:50`), **undefined** | Used consistently, with self-invented hybrids ("minor to significant", "significant, close to blocking") |
| Exact file and line | Requires "file, function/class" (`:51`), **not line** | 16/17 reports gave `file:line` anyway |
| Realistic failure scenario | Only "why it matters" (`:53`) | Strong in practice: e.g. P5 media-grace review gave a t0/t10/t30/t60.5 timeline |
| Confirmed vs suspicion | Yes (`:57–59`, `:63–64`) | Followed |
| No style-as-defect | Yes (`:43–44`) | Followed |
| No invented problems / APIs | Yes (`:41–42`) | One report noticed the file changing under it and flagged stale line numbers — good |
| Missing/insufficient tests | **No** | Keyword heuristic: **1/17** reports discuss test coverage |
| Already handled elsewhere / already known | **No** | Not systematically checked; no known-findings register is referenced |
| Concurrency, async lifecycle | Generic one-liners (`:21–23`) | Found real Kotlin cross-thread races (non-volatile `localConfirmed`), self-referencing coroutine job, timeout only evaluated on `SocketTimeoutException` |
| Memory/resource management | Generic (`:27–28`) | Rarely the focus |
| Security | Listed (`:29`) with no boundary to security-reviewer | Overlaps; no routing rule |
| API/protocol contract violations | "protocol correctness" (`:24–25`) | `docs/protocol.md` not referenced |
| Architectural consistency | **No** | `ARCHITECTURE.md` layering rules ("UI never talks to sessions", "where new code belongs") never checked |
| Platform specifics (Android/macOS) | One line (`:33–34`) | Release vs `#if DEBUG` build break was found by **qa-engineer**, not code-reviewer (B1 BLE) |

### 1.2 Strengths
- Short, unambiguous rules; the "trace the actual logic" instruction (`:45–46`) produces real
  traced defects [H].
- Confirmed/potential split and "things that look correct" section (`:65–67`) give a usable signal.
- Historically the most-used and most productive reviewer outside security (18 runs) [H].

### 1.3 Weaknesses
1. **No change visibility.** Without a diff it reviews the current state of files, not the change.
   Regression detection and "is this new?" judgement depend on whatever the prompt happens to say.
2. **No test-gap duty.** The single biggest omission against the brief; confirmed by the 1/17 rate.
3. **Undefined severity**, different from every other agent's scale.
4. **No Bridgey-specific checklist.** The recurring defect classes found in its own history
   (cross-thread flags, timer/timeout evaluation points, coroutine job identity, per-platform
   asymmetry of the same rule, `#if DEBUG` reachability) are not written down, so each run must
   rediscover them.
5. **No architecture conformance**, although `ARCHITECTURE.md` is an explicit checkable contract.
6. **No known-findings reference** (`docs/SECURITY_STATUS.md`), so it can re-report known issues
   or miss that a change reopens a fixed one.
7. **"Things that look correct" has no conditions.** security-reviewer must say when a "correct"
   would become wrong (`security-reviewer.md:88–89`); code-reviewer does not.

### 1.4 Overlap
- Security: shares input validation and trust boundaries with security-reviewer.
- Regression risks: shares with qa-engineer (`qa-engineer.md:41–42`).

---

## 2. security-reviewer

### 2.1 Role-specific checks

| Capability | In the definition? | Evidence |
|---|---|---|
| Threat modelling | Yes: 5 attacker models; each finding names one (`:20–33`, `:112`) | [S] |
| Crypto protocol analysis | Yes: deviation register, composition analysis (`:71–83`) | [S]; P1 detected 7/8 seeded defects in both arms [P1] |
| Standards/RFC interpretation | Yes: cite section + local line range + read/not-read (`:58–69`) | KB arm: 106/106 "read" citations backed by real Reads, 0 invented sections [P1] |
| Cryptographic composition | Yes (`:78–83`): key separation, MAC/signature coverage, UKS/reflection/KCI, transcript completeness | [S] |
| Key lifecycle, trust | Partly: storage and forget (`:42–43`); revoked device attacker (`:33`) | No rotation/revocation checklist |
| AuthN/AuthZ | Yes (`:37–46`) | [S] |
| Replay, reflection, downgrade | Yes (`:37–41`, `:81–82`), and KB cards exist for each | **KB arm never opened a card** [P1] |
| Severity calibration | **No rubric**; four labels undefined (`:111`) | Same defect, different severity across arms and runs: mutant 05 High (BASE) vs Medium (KB); mutant 07 Critical vs High; mutant 01 High+REJECT in pilot 1 vs Medium in P1 [P1] |
| Verdict | **Not defined.** "APPROVE WITH CONDITIONS / REJECT" comes from prompts, not the agent | [H], [P1] |
| Evidence and citation quality | Strong rules (`:62–69`) | BASE arm (no KB) used RFC 8446 numbers under an RFC 9846 label once, self-flagged [P1] |
| False negatives | Not addressed | Mutant 04 (pairing id removed from transcript CTX) **noticed but judged harmless in both arms** [P1] |
| False positives | Self-check (`:85–89`) | No unmutated control was run in P1, so the FP rate is **unknown** [P1] |
| Known findings | **No reference** to `docs/SECURITY_STATUS.md` (F1–F17, N1–N12) | Risk of re-reporting or of missing a regression of F12 |

### 2.2 Is the knowledge base used effectively? [P1]
- **Yes for citation honesty**: every `read` citation was real; the KB eliminated stale RFC 8446/8773
  citations and produced findings BASE could not (RFC 9846 App. F.1 "MUST NOT combine external PSKs
  with certificate-based authentication", RFC 9973 §7 "sole basis" — directly relevant to the QR spec).
- **No for depth**: the KB arm went straight to primary-text ranges from the topic map and **never
  opened a card**; it did not read RFC 9846 App. F.1/F.1.1 for key-schedule rows, which pilot 1 had
  used to rate mutant 02 Medium. Result: P1 KB severities were *lower* than pilot 1 for 01, 02, 05.
- **Reading is not mandated per construct.** The definition says to cite what you read, but not
  *what must be read* for a given deviation-register row.
- **Gaps in the base itself**: `case-studies/` is empty; Apple/Android platform docs and all papers
  (SIGMA, Selfie, Joux, DFGS, KCI) are metadata only (`status: unverified`); `verify.py` checks SHA
  only (the P1 map bug — form-feed line offsets — was found by reviewers, not by the tool); no
  OBSOLETED banner in the `rfc8446`/`rfc8773` maps [P1], [S].

### 2.3 Strengths
- The most rigorous definition in the set: explicit attacker models, citation provenance,
  deviation register, adversarial self-check, three-level confidence.
- Validated: instruction loading probed; integrity checked; seeded-defect pilot with answer key.
- Real impact: found F12 session hijack and F13–F15 (fixed in `189462f`) [M], [H].

### 2.4 Weaknesses
1. No severity rubric and no verdict definitions → unstable calibration (above).
2. Identifier-binding blind spot (mutant 04) — composition analysis lists "transcript completeness"
   but not the operational rule "every value used to look up state or make a decision must be
   authenticated".
3. No mandated KB reading path per construct; cards unused.
4. No link to the project's finding register.
5. Attacker model lacks an **observer with screen/visual access** (QR display, screen capture,
   shoulder surfing) — directly relevant to QR pairing, where `NSWindow.sharingType` was found not to
   protect against capture [M].
6. The validated version of the definition and the whole KB are **uncommitted**; any other checkout
   (e.g. the work Mac) runs the older 85-line definition with no KB.

---

## 3. qa-engineer (also covers the brief's "Test Engineer")

### 3.1 Role-specific checks

| Capability | In the definition? | Evidence |
|---|---|---|
| Test strategy | Partly: 6-step method (`:33–42`) | [S] |
| Unit / integration / hardware levels | **No distinction** | The one report [H] distinguished them well ("what the unit tests can and cannot prove") — not required by the definition |
| Negative testing, malformed input | Yes (`:24`) | [S] |
| Boundary conditions | Implicit in "edge cases" | [S] |
| Failure injection | **No** | HW tests used an ad-hoc `gate_test.py` posing as an unknown peer, which lived only in a session scratchpad [M] |
| Concurrency and lifecycle | Yes (`:21–25`) | [S] |
| Reproducibility, isolation | **No** | Known confounders (phone night mode 01:00–07:20 cuts TCP+BLE; lock-screen/active-use gotchas) exist only in memory [M] |
| Regression coverage | Yes (`:41–42`) | No mapping to the 141 existing test files |
| Evidence quality / what a test proves | Only "do not assume tests pass" (`:47–48`) | [S] |
| Expected result per scenario | Encouraged by example (`:39–40`), not required | [S] |

### 3.2 Strengths
- Correct adversarial stance ("find ways Bridgey can fail").
- Insists on concrete scenarios with an example (`:38–40`).
- Its single retained report is high quality: it predicted a release-build break behind
  `#if DEBUG`, sequence-number burn on refused sends, a 10-minute BLE self-lockout — none of which
  the code-reviewer runs reported [H].

### 3.3 Weaknesses
1. **No test-evidence model**: does not have to say which level (unit/interop/HW) a scenario
   needs, whether an existing test already covers it, or what a passing test would and would not
   prove.
2. **Not grounded in the test estate**: does not know the shared crypto vectors, CI gates (CodeQL
   SARIF gate, lint, Swift/Kotlin tests), the HW test record, or POC_LOG.
3. **No failure-injection catalogue** for Bridgey's real fault classes (peer disappears mid-handshake,
   socket trickle that defeats `soTimeout`, BLE address rotation, Mac sleep/wake, Wi-Fi roam, OEM
   battery kill).
4. **No priority** on recommended tests; output can be long and flat.
5. **Underused**: 1 retained run vs 18 code-reviewer runs, although `CLAUDE.md` says to consult it
   "before considering significant work complete" [H].

---

## 4. ux-designer

### 4.1 Role-specific checks

| Capability | In the definition? |
|---|---|
| Platform conventions | "native-feeling, platform-idiomatic" (`:27–28`); no reference to Apple HIG or Material/Android guidance |
| User flows | Yes (output §3, `:52–53`) |
| Interaction consistency | Android/macOS consistency (`:23`) |
| Accessibility | **Absent** (no VoiceOver/TalkBack, Dynamic Type/font scale, contrast, keyboard navigation). The repo has no accessibility guidance either (grep of docs) [S] |
| Error and recovery states | Yes (`:22`, `:24–26`, `:30–32`) |
| Multi-device experience | **Absent**, although MD-4b made the UI peer-centric (`ui/README.md`) |
| Privacy communication | **Absent** (permission rationale, what leaves the device, notification/clipboard content) |
| Android ↔ macOS consistency | Yes (`:23`) |
| Implementation constraints | Forbidden from technical decisions (`:38–39`); no instruction to check what the platform makes possible (e.g. menu-bar panel limits, Android notification channels) |
| Copy / localisation | "messaging/copy" in description only; no copy rules; `Localization.swift` and `res/values*/strings.xml` not referenced |

### 4.2 Strengths
- Forces "current UX first, cite the files" (`:14–17`, `:48–49`) — the right anti-generic rule.
- Explicit list of Bridgey's most user-visible edge cases (`:24–26`).
- Honest framing as advice with trade-offs (`:58–60`).

### 4.3 Weaknesses
1. No behavioural evidence at all (0 runs retained).
2. Missing accessibility, multi-device and privacy dimensions.
3. No state-inventory requirement: connectivity/pairing UX is a state machine (connected, TCP lost
   but BLE up, verifying, rejected, forgotten on one side only …); the agent is not asked to enumerate
   states × platforms, which is where known UX defects sit (asymmetric forget shows an unfinishable
   prompt; Mac Forget hidden in a disclosure) [M].
4. Not pointed at `ui/README.md` (the shell contract) or `design/penpot/`.

---

## 5. product-manager

### 5.1 Role-specific checks

| Capability | In the definition? |
|---|---|
| User problem, primary use case, MVP | Yes (`:16–21`) |
| Challenge engineering-driven scope | Yes, explicitly (`:27–30`) |
| Product principles | Partly: "no accounts, no telemetry, no mandatory cloud" (`:9–10`). Missing: the **battery-conscious** rule (telemetry samples only while the panel is open; core sync keeps running) [M]; "each new OS permission is a product cost" |
| Roadmap/decision grounding | Generic "README, docs/" (`:32–34`); not `docs/md11/11-architecture-decisions-roadmap.md`, `RELEASE_NOTES.md`, `BRIDGEY_*_STATE.md` |
| Acceptance criteria | **Absent** — MVP scope is not expressed as verifiable criteria that qa-engineer could test |
| Privacy/permission/security cost | Absent as a scoping dimension |

### 5.2 Strengths
- Clear, concise brief; strong anti-scope-creep instruction.
- Output is a useful scoping skeleton.

### 5.3 Weaknesses
1. No behavioural evidence (0 runs retained); its value for a single-developer project is unproven.
2. No acceptance-criteria output, so its result does not hand off to qa-engineer.
3. Missing Bridgey-specific principles above.

---

## 6. "System Architect" — does not exist

### 6.1 Where the responsibility sits today
- `CLAUDE.md`: the main session is the technical lead and takes final decisions.
- product-manager (`:39–40`) and ux-designer (`:38–39`) are explicitly *excluded* from architecture.
- code-reviewer has no architecture item.
- `ARCHITECTURE.md` is a strong, explicit contract (layers, ownership table, "where new code belongs",
  migration status); `docs/md11/11-architecture-decisions-roadmap.md` holds decision records.

### 6.2 Assessment against the brief
| Brief item | Covered today by |
|---|---|
| Understands existing architecture | Nobody is pointed at `ARCHITECTURE.md` |
| Dependencies and coupling, layering conformance | Nobody |
| Trade-offs, backward compatibility (protocol versions, legacy pairing path) | Tech lead ad hoc; security-reviewer for downgrade only |
| Multi-device, network failure, device lifecycle | qa-engineer (failure), code-reviewer (lifecycle) |
| Decision records | `docs/md11/` exists; no rule requiring an entry per decision |

**Gap is real but narrow**: *conformance* to a written contract is checkable by a reviewer and
fits code-reviewer; *judgement* (trade-offs, new decisions) is the tech lead's job by design. A new
agent is not justified (see `AGENT_ECOSYSTEM.md` §5).

---

## 7. "Test Engineer" — maps to qa-engineer

See §3. The brief's test-engineering capabilities (strategy by level, failure injection,
reproducibility, isolation, evidence quality) are the qa-engineer gaps listed there. No separate
agent is justified: the role statement and output already target test design.

---

## 8. Summary of evidence per agent

| Agent | Definition quality [S] | Behaviour evidence | Main gap |
|---|---|---|---|
| security-reviewer | High | Strong: [P1] controlled pilot + 4 real reviews [H] | Severity calibration; reading depth; identifier binding |
| code-reviewer | Medium | Good: 17 real reports [H] | No diff; no test-gap duty; no checklist/architecture |
| qa-engineer | Medium | Thin: 1 report [H], high quality | No test-evidence model; no grounding in test estate |
| ux-designer | Medium-low | None | Accessibility, multi-device, privacy, state inventory |
| product-manager | Medium-low | None | Acceptance criteria; Bridgey principles |
