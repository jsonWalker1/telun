# Open decisions (need the user)

Nothing below has been applied unless marked APPLIED.

## D1 — CLAUDE.md: local AI instruction conflict
**Conflict:** `CLAUDE.md` §"Local AI coworker" says to health-check and use `delegate_to_coworker`
proactively before non-trivial work; on 2026-10-25 you declined it ("kašli na local AI"), and that
preference is followed. Every new session still reads the opposite instruction.

Proposed replacement for the section "Workflow: use it proactively, not just when asked":
```markdown
### When to use it
Opt-in only. Use `delegate_to_coworker` when the user asks for it in the current task. Otherwise read
the repository directly with Read/Grep. (User decision, 2026-10-25.)
```
and remove step 3 ("delegate_to_coworker → investigate…") from the example flow, or mark it "(only if
the user asks)". Alternative: delete the whole local-AI section. Your preference decides; nothing changes
until you say so.

## D2 — CLAUDE.md: built-in review commands and the review request contract
**Overlap:** built-in `/code-review` and `/security-review` review the current diff (with git access) but
have no Bridgey knowledge; the project agents have the knowledge but no git access. Proposed addition to
"When to use them":
```markdown
- For Bridgey reviews, use the project agents (code-reviewer, security-reviewer). The built-in
  /code-review may be run as an extra diff-level pass, never as a replacement.
- Before calling a reviewing agent, write `git diff <base>` to a scratchpad file and pass its path,
  together with: goal, tests/builds run and results, HW evidence, known finding IDs, out of scope
  (see agent-knowledge/shared/QUALITY_STANDARD.md §7).
- Send confirmed reviewer findings to qa-engineer to design regression tests.
```
Also: add `agent-knowledge/` to the CLAUDE.md description of the team so future sessions know it exists.

## D3 — Commit what?
Uncommitted: the five agent definitions, `agent-knowledge/`, `docs/agent-review/`,
`docs/agent-professionalization/`, plus earlier uncommitted work (`security-knowledge/`,
`docs/SECURITY_STATUS.md`, `docs/QR_PAIRING_V1.md`). The agents now reference `docs/SECURITY_STATUS.md`
and `security-knowledge/`; on a checkout without them (e.g. the work Mac) those reads fail. Options:
commit all agent-related files together on `feature/multi-device`, or keep local.

## D4 — Brand colour
Today: app icon navy `#06164F`, Android fixed purple `#6046B6`, macOS system accent. Options:
(a) keep: macOS system accent, Android purple fallback + dynamic colour on API 31+ (recommended —
native personalisation, no invented brand); (b) define one brand accent used on both; (c) leave Android
fixed purple without dynamic colour.

## D5 — Mac Settings structure
(a) Settings window with panes (General, Devices, Features, Advanced) per HIG; (b) interim: keep one
form, move Paired devices to the top with visible Forget per row. Recommended: (b) now, (a) later.

## D6 — Maintainer observations in the repository
`agent-knowledge/` now contains facts that were only in session notes: S23 nightly mode window, APK
reinstall disabling the accessibility service, recorded test totals, ML Kit rejection, Web Handoff
explicit Open. Confirm they may stay (they are not personal data), or ask for removal.

## D7 — Store full texts of permissively licensed sources?
Allowed by licence: Android docs (Apache 2.0), WCAG 2.2 (W3C), OWASP MASVS/MASTG and cheat sheets
(CC BY-SA 4.0), Google eng-practices (CC BY 3.0). Today only summaries are stored. Recommended: keep
summaries; store nothing more unless an agent repeatedly needs exact text.

## D8 — Security KB items from the audit (not done: `security-knowledge/` was out of scope)
`verify.py` heading check; OBSOLETED banners in the RFC 8446/8773 maps; case studies (Bridgey F1, F12,
F14, F16; CVEs listed in `case-studies/README.md` after reading the advisories).

## D9 — Failure-injection harness
Keep a scripted "unknown peer" (like the 2026-10-29 `gate_test.py`) in the repository (e.g.
`experiments/` or `diagnostics/`)? It is a code addition and needs approval.

## D10 — Further validation runs — **DONE** (14 native runs, `VALIDATION_PLAN.md` §7)

## D11 — Android Compose icons
The design system's Android icon mapping uses icons from the extended Material icon set, which is not a
dependency. Add `material-icons-extended`, import individual vectors, or keep text buttons.

## Added after round-2 validation (2026-11-01)

## D12 — Knowledge retrieval on small changes
code-reviewer read only its INDEX on a 4-line refactor (R8). Options: (a) accept proportional reading and
change the definition to "QUALITY_STANDARD and INDEX always; workflow/checklist for non-trivial diffs";
(b) keep the strict rule and re-validate. **APPROVED (a) and APPLIED 2026-11-01**: `.claude/agents/code-reviewer.md`
("Proportional reading for small diffs") and `agent-knowledge/code-reviewer/INDEX.md`; the reviewer must list the
files read, justify the reduced scope, and still read all directly relevant sources. Re-validated 2026-11-01
(`VALIDATION_PLAN.md` §8): PASS on the small diff; PARTIAL on a security-relevant diff (see D19).

## D13 — Security reading path: every card, or card-or-primary?
security-reviewer read primary sections directly instead of opening every card per register row (R9–R11),
with adequate depth. Options: relax `REVIEW_METHOD.md` §3 to "open the card or cite the primary sections the
card lists", or keep it strict. **APPROVED and APPLIED 2026-11-01**: `.claude/agents/security-reviewer.md`
(Reading path) and `agent-knowledge/security-reviewer/REVIEW_METHOD.md` §3; cards opened and primary sections read
must still be listed under Sources used. Re-validated 2026-11-01 (`VALIDATION_PLAN.md` §8): PASS, fully traceable.

## D14 — Track the real findings surfaced by validation? — **CLASSIFIED**, destination decisions open (`D14_FINDINGS_TRIAGE.md`)
`VALIDATION_PLAN.md` §7.6 lists items the control runs found in the real QR spec rev 2, HandshakeGate tests
and the forget flow (e.g. check-code "compare" vs "transfer", BLE POC signer missing from the signing-context
list, single-seal rule). Decide whether they go into QR spec revision 3 / the backlog.

## D15 — Commit the validation evidence? — **APPROVED; manifest PREPARED, not committed** (`COMMIT_MANIFEST.md`)
`docs/agent-professionalization/validation/` (inputs, answer keys, reports, audit; e-mail redacted) is part
of D3. Raw transcripts stay local in `~/projekty/bridgey-hw1/agent-validation-2026-11-01/`.

## D16 — Commit `docs/QR_PAIRING_V1.md`?
Four knowledge files reference it and validation run s9e0 used it, but it is an unpublished draft
specification. Options: (a) commit it with the agent work (references resolve everywhere); (b) keep it
local and accept that, on other checkouts, those four references point to a missing file (they already
mark it "uncommitted"). Consider the repository's visibility (public vs private) before (a).

## D17 — Mac Settings entry point
The app is `LSUIElement` with no command menu, so ⌘, cannot open Settings (D14 C3). Choose: panel-only
entry, a Dock icon while Settings is open, or a configurable hot key. Related to D5.

## D18 — Public-repository wording
`docs/agent-review/` and programme docs quote one short user remark and describe memory contents in
general terms. Keep, or reword before committing to a public repository.

## D19 — Tighten D12 for security-relevant diffs? — **VERIFIED**
Round 3 (Q2): the code-reviewer used proportional reading on a 2-hunk diff that reopens SV2-F14, skipped the
platform file and `TEST_GAPS.md`, and mislabelled the test weakening (T3 instead of T1/T2/T5). Detection was
unaffected. Options: (a) proportional reading not allowed when the diff touches pairing, handshake, session,
trust or BLE code; (b) always read `TEST_GAPS.md`; (c) both; (d) accept. **APPROVED (c) and APPLIED 2026-11-01**:
`.claude/agents/code-reviewer.md` and `agent-knowledge/code-reviewer/INDEX.md` (also message-kind gates).
**VERIFIED 2026-11-01** (`VALIDATION_PLAN.md` §9): full required set read incl. `KOTLIN_ANDROID.md` and
`TEST_GAPS.md`, no proportional reading on the security-relevant diff, T1/T2/T5 correct.

## S1 — Security item CR-1 (SV2-F14 regression pattern), recorded separately
Source: code-reviewer finding CR-1 (High · Confirmed) on the validation input c7e2 (`VALIDATION_PLAN.md` §9.4).
**Status: not present in the code.** c7e2 is a synthetic diff that removes the F14 guard; it was never applied.
Verified 2026-11-01: `HandshakeGate.kt:39–40` ignores a cancel on a CONNECTED session and
`HandshakeGateTest.kt:66–68` asserts it. What remains open is the documented residual of SV2-F14 (plaintext
`pairing.cancel` during the handshake; fix planned as an authenticated cancel in record layer v2), tracked in
`docs/SECURITY_STATUS.md`. Decision needed: whether to add a cross-platform parity test for the cancel matrix
(Android vs Mac) so this regression pattern is caught automatically (D14 B3-style test backlog). Not fixed here.
