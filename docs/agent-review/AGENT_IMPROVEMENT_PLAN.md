# Bridgey agent ecosystem — improvement plan

Proposals only; **nothing here has been applied**. Each item needs user approval before any agent
file, `CLAUDE.md`, memory or knowledge-base file is changed. Effort: S < 1 h, M 1–4 h, L > 4 h
(including validation runs).

Priority scale: P0 critical correctness/security/permission · P1 major capability/reliability ·
P2 meaningful quality · P3 optional.

## P0 — none found

No agent has a dangerous permission, and none is instructed to do something unsafe. All five are
read-only, and the security-reviewer forbids exploit writing. The nearest candidate, the
uncommitted state of the validated security-reviewer and KB, is a reliability issue (X-4, P1). It
does not meet P0.

---

## P1 — major capability or reliability

### X-1 · All reviewing agents · Unified finding format and severity/confidence scale
- **Weakness**: four incompatible scales (`AGENT_ECOSYSTEM.md` §4.2); undefined levels; observed
  hybrid labels [H] and severity drift [P1].
- **Change**: insert one identical block in code-reviewer, security-reviewer and qa-engineer:
  ```
  Severity — impact if the finding is real:
    Critical: remote/nearby attacker or normal use causes loss of trust guarantees, key/session
              compromise, or silent data loss/corruption; no user action can prevent it.
    High:     breaks a documented guarantee or a core flow (pair, reconnect, notify, clipboard,
              transfer) for realistic users or attackers; or crash in a common path.
    Medium:   breaks a secondary flow, needs unusual but realistic conditions, or degrades a
              guarantee without breaking it.
    Low:      hardening, defence in depth, latent issue with no current trigger.
  Confidence — how sure: Confirmed (path traced in code, cited) · Potential (plausible, path named,
    one link unverified) · Unverified hypothesis (needs a test/source not available).
  Each finding: ID · Severity · Confidence · Location file:line (function) · Trigger/scenario ·
    Impact · Already known? (ID or "new") · Test that would catch it · Direction.
  ```
  Mapping for old reports: blocking→High/Critical, significant→Medium/High, minor→Low.
- **Benefit**: comparable findings across reviewers; merge without translation; calibration can
  be measured.
- **Effort**: S. **Dependencies**: none. **Validation**: V-FMT format check; V-SEC severity variance.

### CR-1 · code-reviewer + main session · Diff visibility through the handoff contract
- **Weakness**: no Bash → no diff; 4/17 reports could not tell new lines from old [H].
- **Change**: (a) `CLAUDE.md`: before calling a reviewer, the main session writes
  `git diff <base>` (and `git diff --stat`) to a scratchpad file and passes the path, plus the
  six-point request contract (`AGENT_ECOSYSTEM.md` §7). (b) code-reviewer: "If a diff file path is
  given, read it first and review the change; findings in unchanged code are labelled
  `pre-existing`. If no diff is given, say so in the first line of the report."
- **Benefit**: regression detection; "new vs pre-existing" becomes explicit; no permission change.
- **Effort**: S. **Dependencies**: X-1 (format). **Validation**: V-CR, metric "pre-existing labelled
  correctly".

### CR-2 · code-reviewer · Mandatory test-gap section
- **Weakness**: test coverage discussed in 1/17 reports [H]; not in the definition.
- **Change**: add to "End every review with": "**Test gaps** — for each changed behaviour: the test
  file that covers it (`path::test name`, verified by Grep) or `none`; for each Confirmed finding:
  the smallest test that would fail today. Do not claim a test exists without naming it."
- **Benefit**: closes the largest gap against the brief; feeds qa-engineer directly.
- **Effort**: S. **Dependencies**: none. **Validation**: V-CR metric "named test exists" (grep
  check, automatic).

### CR-3 · code-reviewer · Bridgey recurring-defect checklist
- **Weakness**: generic priority list; each run rediscovers the same defect classes.
- **Change**: add a short checklist derived from Bridgey's own history (each item has caught a real
  defect [H]/[M]):
  1. *Thread confinement*: state read/written from more than one thread or dispatcher (Kotlin
     `Dispatchers.IO` vs read loop; Swift main queue vs callbacks) — is it synchronised, `@Volatile`,
     atomic or confined?
  2. *Timer evaluation points*: is a deadline checked only on a path (e.g. `SocketTimeoutException`)
     that traffic can avoid?
  3. *Self-referencing jobs/timers*: a coroutine/`DispatchWorkItem` that checks its own `isActive`
     or reschedules itself.
  4. *Platform asymmetry*: the same rule implemented on Mac and Android — do both enforce it at the
     same point with the same constants?
  5. *Build-configuration reachability*: symbols declared under `#if DEBUG`/debug flavour but used
     outside it; debug flags reachable in release.
  6. *Lifecycle reset sites*: every place a session/link/device is torn down — does the new field get
     reset there too (forget, disconnect, session end, BLE link loss, sleep)?
  7. *Sequence/nonce consumption*: is a counter consumed before the operation that can still fail?
  8. *Multi-device routing*: does the change address a `deviceId`, never "the routed session" (MD-4
     rule in `ui/README.md`)?
- **Benefit**: earlier, more consistent detection of the defect classes that recur in this codebase.
- **Effort**: S (inline) or M (separate `docs/agents/code-review-checklist.md` + reference).
- **Dependencies**: none. **Validation**: V-CR seeded corpus built from these exact classes.

### SR-1 · security-reviewer · Severity rubric and verdict definitions
- **Weakness**: undefined severity; the same seeded defect rated High vs Medium, Critical vs High,
  High+REJECT vs Medium across runs [P1]; verdict words come from prompts.
- **Change**: X-1 scale plus security anchors: "Critical = an attacker in model 1/2 gains a session
  key, a pin, or impersonation without user error. High = the same with a precondition the attacker
  can create (timing window, user accepts a prompt), or loss of a stated property (identity hiding,
  forward secrecy) for all users. Medium = deviation from a standard's normative MUST/SHOULD with no
  attack found but a proof no longer transfers. Low = hardening." Verdict: `REJECT` if any Confirmed
  Critical/High in a design that is not yet implemented, or any Confirmed Critical in code;
  `APPROVE WITH CONDITIONS` lists each condition by finding ID; `APPROVE` otherwise. State the
  verdict in line 1.
- **Benefit**: stable calibration; reproducible go/no-go.
- **Effort**: S. **Dependencies**: X-1. **Validation**: V-SEC metric "severity spread across n=3 runs
  ≤ 1 level" on the P1 corpus.

### SR-2 · security-reviewer · Mandatory reading path per deviation-register row
- **Weakness**: KB arm never opened a card and skipped RFC 9846 App. F.1/F.1.1 → shallower
  findings than pilot 1 [P1].
- **Change**: "For each deviation-register row: (1) open the card for that topic in `index.md`;
  (2) read every primary section the card lists as *read these*; (3) for any key-schedule, PSK or
  authentication row, also read RFC 9846 App. F.1 and F.1.1. A row without a `read` citation is
  labelled *not evidenced*."
- **Benefit**: depth made reproducible instead of run-dependent.
- **Effort**: S. **Dependencies**: none (KB already has the cards). **Validation**: V-SEC metrics
  "cards opened per run", "App. F read when a key-schedule row exists", detection severity vs answer key.
- **Cost note**: more Reads per run; 3 historical KB runs hit the session limit [H].

### SR-3 · security-reviewer · Identifier-binding rule (false-negative fix)
- **Weakness**: mutant 04 (pairing id removed from authenticated transcript) judged harmless in
  both arms [P1].
- **Change**: add to Composition analysis: "List every identifier the protocol uses to *select
  state* or *make a decision* (pairing id, deviceId, sessionId, channel id, role). Each must be
  covered by a MAC/signature/AEAD AAD before the decision that depends on it. An unbound identifier is
  at least a Medium deviation unless you show that no second instance can exist."
- **Benefit**: closes a measured blind spot for misbinding/UKS-class issues (relevant to QR pairing
  and to the known "deviceId claimed before signature" N6 item [M]).
- **Effort**: S. **Dependencies**: none. **Validation**: V-SEC mutant 04 + two new binding mutants.

### SR-4 / CR-4 · security-reviewer, code-reviewer · Known-finding register
- **Weakness**: neither reads `docs/SECURITY_STATUS.md`; risk of re-reporting F1–F17 as new, or of
  missing that a change reopens a fixed finding (e.g. F12 gate).
- **Change**: "Before writing findings, read `docs/SECURITY_STATUS.md` (§ findings). Mark each
  finding `new`, `known <ID>` or `regression of <ID>`."
- **Benefit**: less noise; regressions of fixed security issues become visible.
- **Effort**: S. **Dependencies**: X-4 (the file is uncommitted). **Validation**: V-SEC/V-CR
  regression mutant (revert the `HandshakeGate` check of `189462f` in a scratch copy).

### QA-1 · qa-engineer · Test-evidence model
- **Weakness**: no test levels, no mapping to existing tests, no statement of what a test proves.
- **Change**: replace "Recommended tests" with a table:
  `ID | Scenario (steps) | Expected result | Level (unit / cross-platform vector / interop / HW) |
  Existing coverage (path::test or none, verified by Grep) | Proves | Does not prove | Priority (P0–P3)`.
  Add the rule: "A unit test proves logic on one platform only; cross-platform behaviour needs a shared
  vector or an interop/HW test; a HW pass proves only the scenarios run, under the recorded
  conditions."
- **Benefit**: test plans become actionable and honest about evidence (the one good report [H] did
  this voluntarily; make it the norm).
- **Effort**: S. **Dependencies**: X-1. **Validation**: V-QA.

### QA-2 · qa-engineer · Ground it in the test estate and HW confounders
- **Weakness**: not pointed at any test documentation; HW confounders exist only in user memory.
- **Change**: add a "Read first" list: `docs/security-testing.md`, `docs/testing-0.6.md`,
  `.github/workflows/ci.yml`, `docs/status/`, `docs/md11/POC_LOG.md`, and the test directories. Add
  a confounder list: phone night mode ~01:00–07:20 cuts TCP and BLE; lock screen and accessibility
  service state; Mac sleep/App Nap; OEM battery optimisation; BLE address rotation. (The memory
  facts would be copied into the repo text with user approval, since memory is not shared with
  other checkouts.)
- **Benefit**: realistic plans; fewer invalid HW conclusions.
- **Effort**: S–M. **Dependencies**: user approval to move memory facts into the repo.
  **Validation**: V-QA metric "existing tests named correctly".

### X-2 · CLAUDE.md · Resolve contradictions and document the review request contract
- **Weakness**: local-AI "proactive" workflow contradicts the user's 2026-10-25 decision; built-in
  `/code-review` and `/security-review` overlap is undocumented; handoff is free-form.
- **Change** (needs user decision on wording): (a) mark `delegate_to_coworker` as *opt-in, only when
  the user asks*, or delete that section; (b) add: "Use the project agents for Bridgey reviews; the
  built-in `/code-review` skill may be used as an extra diff-level pass, not as a replacement";
  (c) add the six-point request contract (`AGENT_ECOSYSTEM.md` §7).
- **Benefit**: removes conflicting instructions from every session; better handoffs.
- **Effort**: S. **Dependencies**: user decision. **Validation**: static review of `CLAUDE.md`.

### X-4 · security-reviewer + KB · Decide what to commit
- **Weakness**: the validated security-reviewer (44 lines) and the entire `security-knowledge/` exist
  only in this working tree; other checkouts run the older agent without a KB. `docs/SECURITY_STATUS.md`
  is also uncommitted, but SR-4 depends on it.
- **Change**: user decision only. Options: commit the agent diff + KB (RFCs and public-domain specs
  are redistributable, NIST `_cache/` stays ignored; MASVS excerpt is CC BY-SA with attribution) on
  `feature/multi-device`, or keep local and accept divergence.
- **Benefit**: reproducible agent behaviour across machines.
- **Effort**: S. **Dependencies**: memory rule "don't commit without explicit consent".
  **Validation**: `python3 security-knowledge/tools/verify.py` → OK (ran during this audit: OK).

---

## P2 — meaningful quality

### CR-5 · code-reviewer · Architecture conformance section (covers the "Architect" gap)
- **Change**: "Read `ARCHITECTURE.md` §Layers, §Core, §Where new code belongs, and the README of each
  touched domain. Report: code placed in the wrong layer, UI talking to sessions/transport, features
  bypassing Authorization, new coupling between features. Label these `architecture`." Trade-off
  judgement stays with the tech lead.
- **Benefit**: the written architecture contract gets enforced; no new agent.
- **Effort**: S. **Validation**: V-CR seeded "UI calls session directly" mutant.

### CR-6 · code-reviewer · Conditional "looks correct"
- **Change**: port `security-reviewer.md:88–89`: "For each item in *Things that look correct*, say
  what assumption it depends on."
- **Effort**: S. **Validation**: V-FMT.

### CR-7 · code-reviewer · Security routing rule
- **Change**: "If a finding needs an attacker model (trust, crypto, pairing, permissions, data
  leaving the device), report the location, label it `route: security-reviewer`, and do not rate its
  exploitability."
- **Benefit**: clear boundary (`AGENT_ECOSYSTEM.md` §2). **Effort**: S.

### SR-5 · security-reviewer · Attacker model 6: observer
- **Change**: "6. **Observer with visual or screen access** — sees or records the screen (shoulder
  surfing, another app with screen-recording permission, screen sharing); cannot touch the device."
- **Benefit**: QR/code-display threats become first-class (relevant to QR pairing and the
  `NSWindow.sharingType` finding [M]). **Effort**: S. **Validation**: V-SEC QR-display mutant.

### SR-6 · security-reviewer KB · Case studies from Bridgey's own findings
- **Change**: write case cards for F1, F12, F14, F16 from the project's own records (no licence
  issue), plus the CVE cases already listed in `case-studies/README.md` once each advisory has been
  read. Each card: vulnerable pattern, where it occurred, the fix, how to spot it.
- **Benefit**: pattern recognition grounded in this codebase's history. **Effort**: M.
  **Dependencies**: user approval to modify the KB; network access for CVE advisories.

### SR-7 · KB tooling · `verify.py` heading check and OBSOLETED banners
- **Change**: extend `verify.py` to assert each map row's start line contains its heading (the P1
  form-feed bug would have been caught); add an "OBSOLETED by RFC 9846/9973" line at the top of
  `rfc8446.sections.md` and `rfc8773.sections.md`.
- **Effort**: S–M. **Dependencies**: user approval (KB change). **Validation**: run on the
  pre-fix map from P1 history → must fail.

### UX-1 · ux-designer · Accessibility, multi-device and privacy dimensions
- **Change**: add focus items: (a) accessibility — VoiceOver/TalkBack labels for every control and
  state change, Dynamic Type/font scale, contrast, keyboard operation of the Mac panel, no state
  conveyed by colour alone; (b) multi-device — follow `ui/README.md` peer-centric rules (selection is
  UI state, actions name the target peer); (c) privacy — every permission prompt has a rationale
  screen; the user can see what leaves the device.
- **Effort**: S. **Validation**: V-UX.

### UX-2 · ux-designer · State inventory output
- **Change**: new output section "State table": `State | How the user gets there | What Android shows |
  What macOS shows | Available actions | Recovery path`. Required for pairing, connectivity, forget
  and permission flows.
- **Benefit**: makes asymmetric states visible (the known asymmetric-forget prompt and hidden Mac
  Forget button [M] are exactly this class). **Effort**: S. **Validation**: V-UX known-issue recall.

### UX-3 · ux-designer · Grounding sources
- **Change**: "Read first: `ui/README.md`, `MainActivity.kt`, `BridgeyApp.swift`,
  `MenuBarPanelSurface.swift`, `Localization.swift`, `res/values*/strings.xml`, `design/penpot/`
  (when present)." Platform guideline URLs as references (see knowledge gaps).
- **Effort**: S.

### PM-1 · product-manager · Acceptance criteria and Bridgey principles
- **Change**: add output section "Acceptance criteria" (Given/When/Then, each testable by
  qa-engineer). Add principles: battery-conscious (telemetry samples only while the panel is open;
  core sync runs in the background); every new OS permission is a product cost to justify; local-first
  means no feature may *require* the cloud. Read first: `README.md`, `ARCHITECTURE.md` §Mental model,
  `docs/md11/11-architecture-decisions-roadmap.md`, `RELEASE_NOTES.md`, relevant `BRIDGEY_*_STATE.md`.
- **Effort**: S. **Dependencies**: user approval to move the battery rule from memory into repo text.
  **Validation**: V-PM.

### QA-3 · Repository · Failure-injection harness kept in the repo
- **Weakness**: the HW gate test peer (`gate_test.py`, posing as an unknown peer) lived only in a
  session scratchpad [M]; qa-engineer cannot reference it.
- **Change**: propose adding it under `diagnostics/` or `experiments/` with a README (a code change
  → separate approval, outside this audit's scope). qa-engineer then lists it as a tool.
- **Effort**: M. **Dependencies**: user approval; script must be recovered (scratchpad may be gone).

### X-3 · Shared · Identical core-rules block
- **Change**: make the shared rules ("inspect first", "do not invent", "read-only", confidence
  labels, evidence labels) word-for-word identical across the five agents.
- **Effort**: S. **Validation**: `diff` of the blocks.

---

## P3 — optional

| ID | Target | Change | Why |
|---|---|---|---|
| PM-2 | product-manager | After V-PM, decide whether to keep it. If two scoping runs add nothing beyond what the tech lead already wrote, mark it "on request only" in `CLAUDE.md` | 0 retained runs; value unproven for a single-developer project |
| X-5 | all | Output language rule: reply in the prompt's language, keep identifiers/citations verbatim | Prompts are mostly Czech, docs and KB English; currently implicit |
| X-6 | all | Report header: "Inputs received: diff yes/no, tests yes/no, HW evidence yes/no" | Makes the context the reviewer had visible to the reader |
| X-7 | all | Pin `model:` only if validation shows a cheaper model is equivalent for ux/pm | Cost; no evidence yet, so no change now |

---

## Recommended order

1. **X-1, CR-1, CR-2, SR-1, SR-3** together: small text changes with the largest measured gaps.
   Run the baseline (V-0) **before** applying them.
2. **SR-2, SR-4/CR-4, QA-1, QA-2, X-2**, after X-4 is decided (SR-4 needs the register committed or at
   least stable).
3. P2 items, starting with **CR-3/CR-5** (code-reviewer is the most-used agent) and **UX-1/UX-2**.
4. P3 after one validation cycle.

## Requires user approval

- Every agent-file change above (all IDs except QA-3/SR-6/SR-7, which need separate approvals).
- `CLAUDE.md` edits (X-2), especially the local-AI section.
- Moving facts from memory into repo text (QA-2, PM-1).
- Committing the security-reviewer diff, the KB, and `docs/SECURITY_STATUS.md` (X-4).
- KB changes (SR-6, SR-7) and the failure-injection harness (QA-3).
- Running the validation plan: it costs dozens of subagent runs and has hit session limits before.
