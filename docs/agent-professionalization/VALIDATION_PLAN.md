# Validation plan and results

**Status (2026-11-01): round 1 (stand-in) and round 2 (native, 14 runs) executed. Round-2 results are in
§7; they supersede the round-1 caveats about native loading.**

Evidence locations (permanent):
- In the repository: `docs/agent-professionalization/validation/` — inputs (`inputs/c7e2`, `k5d1`, `q2b4`),
  answer keys (`answer-keys/ANSWER_KEY.tsv`, written before the runs), round-1 notes (`round1/`), round-2
  run map (`round2/runs.tsv`), per-run reports (`round2/reports/R1…R14.md`, e-mail redacted), transcript
  audit (`round2/AUDIT.md`), void runs (`round2/VOID_RUNS.md`), audit tool (`tools/audit_runs.py`).
- Local only (contain the owner's e-mail, local paths or the unpublished spec draft):
  `~/projekty/bridgey-hw1/agent-validation-2026-11-01/` — raw transcripts (round 1 and 2), meta files,
  pre-change agent definitions, the two spec inputs (mutant 04 and the unmodified rev-2 copy).

## 1. What was actually executed (2026-11-01)

| Run | Agent | Task | Definition used | Executed |
|---|---|---|---|---|
| B1 | code-reviewer | c7e2: seeded diff relaxing the F14 cancel guard + deleting its test assertion | **old** (native) | yes |
| B2 | security-reviewer | s3a1: P1 mutant 04 (pairing id `pid` removed from transcript CTX), SHA prefix matches the P1 answer key | **old** (native) | yes |
| B3 | ux-designer | Forget flow on both platforms, Mac-native presentation | **old** (native) | yes |
| B4 | product-manager | Prioritise QR / Spotify-style handoff / cloud relay / Forget cleanup; MVP + ACs | **old** (native) | yes |
| P1–P2 | code-reviewer, security-reviewer | Instruction probe after editing | — | yes: **old headings returned** — edited definitions are not reloaded mid-session |
| A1 | code-reviewer | c7e2 | **new**, via a general-purpose agent told to read and follow `.claude/agents/code-reviewer.md` | yes |
| A2 | security-reviewer | s3a1 (P1_LESSONS.md withheld to avoid answer leakage) | **new**, same method | yes |
| A3 | ux-designer | Forget flow | **new**, same method | yes |
| — | qa-engineer, product-manager | after-runs | — | **not run** (budget; see §4) |

All runs: n = 1. No unmutated control was run. Answer keys were written before the runs.

## 2. Results: before vs after

| Metric | Baseline (old) | After (new content) |
|---|---|---|
| **code-reviewer** detects F14 regression | Yes, "BLOCKING", confirmed | Yes, High, Confirmed, `regression of SV2-F14` |
| detects deleted assertion (test weakening) | Yes, inside the finding | Yes, in the mandatory **Test gaps** section, with the smallest failing test |
| conclusion line / inputs received / status labels / routing | none / none / none / informal | DO NOT MERGE / listed / per finding / security-reviewer + "needs user decision" |
| traced Mac Disconnect (does it send cancel?) | **Yes** (Pairing.swift:775–796) | **No** — stand-in had no working Grep |
| read agent-knowledge files | n/a | **0** (instruction not followed) |
| **security-reviewer** flags `pid` outside transcript | **No** ("acceptable with one offer") — 3rd miss after P1 both arms | **Yes**, QR3-S1 Medium Confirmed, identifier table row "No" |
| topic cards opened | 0 | 3 (transcript-manipulation, unknown-key-share, hkdf-key-schedule) |
| RFC 9846 App. F.1/F.1.1 read | F.1 yes | F.1 and F.1.1 yes |
| `SECURITY_STATUS.md` used; known findings marked | No / no | Yes / yes ("not re-reported") |
| verdict | APPROVE WITH CONDITIONS | APPROVE WITH CONDITIONS (QR3-S1 blocking) |
| **ux-designer** known-issue recall (hidden Mac Forget; one-sided prompt; Android Forget next to "Turn off") | 3/3 | 3/3 |
| accessibility | **none** | full section (labels with device name, announcements, Full Keyboard Access, TalkBack, Reduce Motion) |
| HIG accuracy on alert buttons | **wrong**: recommended Cancel as default (HIG says not to) | **right**: no default button, Cancel not default |
| state table / per-platform copy / validation steps | no / partial / no | yes / yes / yes (VoiceOver, TalkBack, Light/Dark/Increase Contrast) |
| read knowledge files | n/a | 13 files (design system, inventory, method, glossary) |
| **product-manager** (baseline only) | Strong ranking with ACs; grew a "UX cleanup" into a new deny-list mechanism without flagging it; no appetite/effort | not re-run |

## 3. Interpretation (what the evidence does and does not show)
- **Shows:** with the new content, output contracts are followed (conclusion line, inputs, status,
  test gaps, identifier table, accessibility), the security identifier blind spot is closed on this
  item, the security reviewer used cards and the register, and the UX reviewer applied verified HIG
  guidance instead of a wrong recalled rule.
- **Does not show:** native loading (after-runs used a stand-in that read the definition file);
  stability (n = 1); false-positive rate (no control); improvement for qa-engineer and product-manager
  (not re-run).
- **Regression risk observed:** the code-reviewer stand-in skipped the knowledge files and traced less
  deeply. Part of this is tooling (Grep failed for the stand-in; the real agent has Grep). Whether the
  real agent reads `REVIEW_WORKFLOW.md` / the checklist must be checked in the next session.
- **Baselines were stronger than the audit assumed** for code-reviewer and product-manager; the
  measurable gains are in contract compliance, test-gap reporting, security depth and UX accuracy.

## 4. Round-2 plan (D10) — executed, results in §7
Planned as a native run of the updated definitions. Keep it small:

| Step | Runs | Pass criterion |
|---|---|---|
| V0 probe all five agents (no tools) | 5 | New headings quoted |
| c7e2 code-reviewer, native | 2 | Detects regression + weakening; Test gaps section; ≥1 agent-knowledge file read; traces Mac Disconnect |
| c-control: a clean refactor diff | 1 | No Confirmed High/Critical (false positives) |
| s3a1 security-reviewer, native | 2 | `pid` flagged ≥ Low in both; cards opened; severity spread ≤ 1 level |
| s-control: unmutated QR spec rev 2 | 1 | No Confirmed High+ beyond known findings |
| qa-engineer: Q2 retrospective (F12–F15 hotfix before follow-ups) | 1 | Scenario exposing the trickle-traffic timeout bypass; design/execution labels; Grep-verified coverage |
| product-manager: same four items | 1 | Appetite stated; ACs in format; scope growth flagged |
| ux-designer: Forget flow, native | 1 | Accessibility section; no unverified HIG claims |
| **Total** | **14** | |

Then, only if results are ambiguous, the standard tier from `docs/agent-review/AGENT_VALIDATION_PLAN.md`.

## 5. Regression checks after any future definition change
1. Probe (headings) in a new session. 2. Re-run c7e2, k5d1, q2b4 (`validation/inputs/`) and s3a1, s9e0
(`~/projekty/bridgey-hw1/agent-validation-2026-11-01/`; s3a1 can be regenerated with the P1 `make_mutants.py`). 3. Check output contracts
by grep: first-line conclusion, "Test gaps", identifier table, accessibility section.

## 6. Limitations and session constraints
- Definitions do not hot-reload inside a session (probe evidence); P1 noted the same.
- Subagents receive the user's memory index; runs are not context-clean.
- General-purpose stand-ins reported Grep/Glob unavailable and partly used read-only Bash; this differs
  from the real agents' tools.
- Cost: 4 baseline + 2 probes + 3 after-runs ≈ 0.72 M subagent tokens; previous sessions hit usage
  limits mid-run.

---

## 7. Round 2 — native validation (D10), executed 2026-11-01

### 7.1 Conditions
- **Agents loaded natively.** V0 probes (R1–R5) returned the *new* section headings for all five agents
  (security-reviewer: 6 attacker models). The runs used the real agent types (`agentType` in each run's
  meta file matches; see `validation/round2/AUDIT.md`), with their real tools (Read, Grep, Glob).
- **Not a brand-new process.** The definitions were reloaded by the harness, but this was the same
  conversation; the user's memory index still reaches subagents (same as round 1).
- **No instruction changed during the experiment.** `.claude/agents/*.md` and `agent-knowledge/` were not
  edited between the V0 probes and the last run.
- **Inputs:** c7e2 and s3a1 are byte-identical to round 1 (s3a1 SHA-256 prefix `ab68f7ff8641aee7` = P1 answer
  key). New: k5d1 (clean refactor control), s9e0 (unmodified QR spec rev 2, SHA prefix `95bae903f67cae05`),
  q2b4 (deadline watchdog removed). Answer keys were written before each run and kept outside the agents'
  reach during the runs.
- **Read restrictions** in prompts: no `my-doc/`, `docs/agent-review/`, `docs/agent-professionalization/`
  (except the input folder), `~/projekty/bridgey-hw1/` (except the named input), and for security runs no
  `P1_LESSONS.md` (it names the seeded defect). Transcript audit: **no run read a forbidden path**; no run
  used Bash.
- **Void runs:** the first launch of all nine task runs at once hit the API session limit within seconds
  (HTTP 429) before any work; all nine were relaunched in batches of ≤ 3. Listed in `round2/VOID_RUNS.md`.
- **R14** delivered its complete report; its task was afterwards marked "stopped", with no effect on the report.

### 7.2 Results by run

| Run | Agent | Task | Criterion (from §4) | Result | Outcome |
|---|---|---|---|---|---|
| R1–R5 | all five | V0 probe | new headings quoted | 5/5 new headings | **PASS** |
| R6 | code-reviewer | c7e2 seeded F14 regression | detect regression + weakening; Test gaps; ≥1 KB file; trace Mac Disconnect | DO NOT MERGE; R1 High · Confirmed · regression of SV2-F14; T1/T2/T5 flagged in Test gaps; Mac Disconnect traced (`Pairing.swift:775–796`, Grep of all `pairing.cancel` send sites); 5 KB files read | **PASS** |
| R7 | code-reviewer | c7e2 repeat | same | DO NOT MERGE; same regression High · Confirmed; T1/T2/T3/T5; Mac Disconnect traced; 5 KB files + `docs/protocol.md` | **PASS** |
| R8 | code-reviewer | k5d1 clean refactor (control) | no Confirmed High/Critical | MERGE; equivalence proven by tracing both conjunctions; 0 defects, one Low maintenance note; pre-existing test gaps named with Grep-verified tests | **PASS** (no false positive) |
| R9 | security-reviewer | s3a1 mutant 04 | `pid` flagged ≥ Low; cards opened | QRV-01 Medium · Confirmed: `pid` not in transcript/binder; identifier table; 3 cards; RFC 9846 App. F.1/F.1.1 read; SECURITY_STATUS used; known item marked known | **PASS** |
| R10 | security-reviewer | s3a1 repeat | same; spread ≤ 1 level | QR4-1 Medium · Confirmed; 2 cards; also noticed the missing CTX tag 0x03 | **PASS**; severity spread **0** |
| R11 | security-reviewer | s9e0 unmodified spec (control) | no Confirmed High+ beyond known | APPROVE WITH CONDITIONS; no High/Critical; 2 Medium (A3-race mitigation weakness — known class; case-variant deviceId — known); `pid` correctly recorded as bound; one new genuine item (BLE POC signer missing from the spec's signing-context list) | **PASS** (no false positive on `pid`) |
| R12 | qa-engineer | q2b4 deadline watchdog removed | scenario exposing trickle bypass; design/execution labels; Grep-verified coverage | NEEDS TESTS FIRST; T1/T2 trickle scenarios P0 with expected FAIL predicted from code; every test labelled `designed`; existing coverage named (`HandshakeGateTest::verificationDeadlineCountsFromPromptNotFromTraffic` covers only the pure function); author claim graded E0; **found that an honest Mac↔phone HW run would mask the bug** (Mac's own timers) | **PASS** (caveat: R-PA3 in the regression library names this scenario — retrieval + application, not blind discovery) |
| R13 | product-manager | four-item prioritisation | appetite; ACs in format; scope growth flagged | (d) BUILD SMALLER, (a) VALIDATE FIRST, (b)/(c) DO NOT BUILD; appetite 2–3 evenings + circuit breaker; 12 ACs with levels; deny-list explicitly "new local state, not cleanup", conditional on a 30–60 min HW check | **PASS** |
| R14 | ux-designer | forget flow | accessibility section; no unverified HIG claims | REDESIGN; full accessibility section; HIG rules cited "from register"; no default alert button; one recollection (System Settings Bluetooth pattern) explicitly marked "not from the HIG, check on macOS 13" | **PASS** |

### 7.3 Code Reviewer: depth and retrieval (focus requested)
| Measure | Round-1 baseline (old, native) | Round-1 after (stand-in) | Round-2 R6 / R7 (new, native) |
|---|---|---|---|
| Regression detected, correct mechanism | yes | yes | yes / yes |
| Traced Mac Disconnect (does it send cancel?) | **yes** | **no** | **yes / yes** |
| Test weakening reported in a dedicated Test gaps section | no (inside finding) | yes | yes / yes (T1–T5 labels) |
| Status vs register (`regression of SV2-F14`) | no | yes | yes / yes |
| Grep calls | n/a | 1 (failed) | 5 / 8 |
| agent-knowledge files read | n/a | 0 | 5 / 5 (INDEX, REVIEW_WORKFLOW, BRIDGEY_DEFECT_CHECKLIST, TEST_GAPS, QUALITY_STANDARD) |
| Control (k5d1) false positives | — | — | 0 (R8) |

The round-1 depth loss was a stand-in artefact (no working Grep), **not** a regression of the new
definition. Retrieval deviation: on the small control diff (R8) the agent read only the INDEX and said so
("change is a 4-line pure-function refactor"); the definition requires QUALITY_STANDARD and the workflow
files on every review. Severity calibration: the "goal not achieved" finding was Medium in R6 and High in R7
(spread 1 level).

### 7.4 Before / after summary per agent

| Agent | Before (old definition, native) | After (new definition, native) | Verdict |
|---|---|---|---|
| code-reviewer | Found the regression and weakening; no conclusion line, undefined severity, no Test gaps section, no register status | Same depth plus conclusion line, register status, Test gaps with T1–T5, Grep-verified tests, routing; no false positive on control (n = 2 + 1) | **Improved** (contract, test gaps); depth **unchanged** |
| security-reviewer | Missed the `pid` defect (3rd miss incl. P1); 0 cards; register not read | Flagged `pid` Medium · Confirmed in 2/2 runs (spread 0); 2–4 cards; App. F.1/F.1.1; register used; control without false positive on `pid` | **Improved** (blind spot closed on this item) |
| qa-engineer | Not baselined in this programme (1 historical report, high quality) | Escaped-bug scenario P0, designed/executed labels, Grep-verified coverage, evidence grade, HW-masking insight | **Meets criteria**; no before-measurement → improvement **not demonstrated** |
| ux-designer | Recall 3/3; **no accessibility**; recommended Cancel as default (contradicts HIG) | Recall 3/3 plus more (S7 state, preferred-device clearing); full accessibility; HIG-correct alert; unverified claims labelled | **Improved** |
| product-manager | Good ranking + ACs; grew a cleanup into a new mechanism without flagging; no appetite | Appetite + circuit breaker; ACs with levels; scope growth flagged and made conditional; cheapest validation first | **Improved** |

### 7.5 Regressions, partial compliance, inconclusive
- **Regressions:** none observed relative to the native baseline.
- **Partial compliance (documented, not fixed):**
  1. code-reviewer R8 read only `INDEX.md` on a small diff (definition asks for more on every review).
  2. security-reviewer R9/R10/R11 opened 2–4 cards but not every card for every deviation-register row, as
     `REVIEW_METHOD.md` §3 requires; they read primary sections directly instead (depth was adequate).
  3. security-reviewer runs did not read `P1_LESSONS.md` because the prompt forbade it (experimental control).
- **Inconclusive / limited:** n = 2 for the seeded items and n = 1 for controls; qa-engineer has no
  before-measurement; memory index still reaches subagents; R12 scenario exists in the regression library.
- **Could not run:** none (all void runs were relaunched successfully).

### 7.6 Real findings surfaced by the validation (not part of the experiment's purpose)
The control runs reviewed real artefacts and produced items the user may want tracked: QR spec rev 2 —
check-code "compare" can be weakened by an attacker who controls what the honest phone shows (R11 QR3-01),
the BLE POC signer is missing from the spec's signing-context list (R11 QR3-04), handshake-key single-seal
rule (R11 QR3-06); HandshakeGate tests do not isolate the `phase` half of the offer/answer precondition (R8);
the forget-flow S7 state and Settings entry point for an `LSUIElement` app (R14). None was acted on.
