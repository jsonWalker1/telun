# Bridgey agent ecosystem — cross-agent review

Evidence labels: see `AGENT_INVENTORY.md`. Static inspection unless marked.

## 1. How the ecosystem actually works today

```
User ──► Main Claude session (technical lead; only actor with Edit/Write/Bash/git)
              │  writes an ad-hoc prompt per delegation (no contract)
              ├──► code-reviewer        (18 runs)  ┐
              ├──► security-reviewer    (41 runs)  │ read-only: Read/Grep/Glob
              ├──► qa-engineer          (1 run)    │ return one text report
              ├──► ux-designer          (0 runs)   │ to the main session
              └──► product-manager      (0 runs)   ┘
              (delegate_to_coworker: declined by user 2026-10-25 [M])
```

- Agents never talk to each other. All handoff goes through the main session, which decides what to
  forward. This is correct for a small team (`CLAUDE.md`: "no autonomous multi-agent orchestration")
  and should stay.
- In practice the ecosystem is **two reviewers** (security, code). The design and testing roles are
  barely exercised [H].

## 2. Overlaps

| Area | Agents | Problem | Proposed boundary |
|---|---|---|---|
| Security of code changes | code-reviewer (`:29`), security-reviewer | Both may judge input validation and trust boundaries; neither says who owns what | security-reviewer owns anything that needs an attacker model. code-reviewer reports "security-relevant, route to security-reviewer" with the location, and does not rate exploitability |
| Regression risks | code-reviewer (`:35–36`), qa-engineer (`:41–42`) | Same question, different output | code-reviewer: *is there a defect* in the changed code or its callers. qa-engineer: *which scenario/test would reveal it* and at which level |
| Edge cases of user-visible states | ux-designer (`:30–32`), qa-engineer (`:26–29`) | Both list "stale state", "user recovery" | ux-designer: what the user sees and can do in each state. qa-engineer: how to reach the state and verify it |
| User problem | product-manager, ux-designer | Mild; both start from the user | product-manager: *whether/what*; ux-designer: *how it feels*. Acceptable |
| Built-in `/code-review` and `/security-review` skills | vs. code-reviewer / security-reviewer | `CLAUDE.md` does not mention them; the built-ins have git access but no Bridgey grounding or KB | State in `CLAUDE.md` which is used when (§7) |

## 3. Missing responsibilities

| Responsibility | Today | Proposed owner |
|---|---|---|
| Conformance of changes to `ARCHITECTURE.md` (layering, ownership, "where new code belongs") | nobody | code-reviewer (new section) |
| Architecture trade-offs and new decisions | tech lead (implicit) | tech lead, explicitly; decision recorded in `docs/md11/`-style ADR |
| Test-coverage gaps of a change | nobody systematically (code-reviewer 1/17 [H]) | code-reviewer flags the gap; qa-engineer designs the tests |
| Release-build reachability (`#if DEBUG`, build flavours) | security-reviewer (config only, `:55–56`); found once by qa-engineer [H] | code-reviewer checklist |
| Accessibility | nobody | ux-designer |
| Acceptance criteria that QA can test | nobody | product-manager output → qa-engineer input |
| Known-findings tracking (F-series, N-conditions) | main session + `docs/SECURITY_STATUS.md` | security-reviewer and code-reviewer read it; main session keeps it current |

None of these requires a new agent.

## 4. Contradictions and inconsistencies

### 4.1 Contradictory instructions
1. **Local AI**: `CLAUDE.md` §"Workflow: use it proactively" (health-check first, delegate mapping
   first) vs. user feedback memory "skip local AI" (2026-10-25). The memory wins in practice, but
   `CLAUDE.md` still instructs the opposite and its example flow step 3 depends on it.
2. **"Consult qa-engineer before considering significant work complete"** (`CLAUDE.md`) vs. observed
   practice (1 qa run vs 18 code-reviewer runs) [H]. Either the rule or the practice should change.
3. **Security scope**: code-reviewer lists security as a review priority while `CLAUDE.md` makes
   security-reviewer the owner of specific triggers; the boundary is not stated (§2).

### 4.2 Inconsistent terminology and output formats

| Concept | code-reviewer | security-reviewer | qa-engineer | ux-designer | product-manager |
|---|---|---|---|---|---|
| Severity | blocking / significant / minor | critical / high / medium / low | none | none | none ("Risks") |
| Confidence | Confirmed / Potential | Confirmed / Potential risk / Unverified hypothesis | "say so explicitly" | "say so" | Open questions |
| Location | file, function/class | file:line, function | none required | "cite the files" | none |
| Verdict | none | none (prompts add AWC/REJECT) | none | none | none |
| Positive findings | Things that look correct | Things that look correct + conditions | none | Current UX | none |

Effect: the main session must translate between scales when it merges reviews (e.g. the F12–F15
hotfix was reviewed by both reviewers [M]); severity of the same issue cannot be compared.

### 4.3 Duplicated instructions
Repeated in 3–5 files with slightly different wording: "inspect the actual repository first", "do
not invent APIs", "do not modify files", "distinguish confirmed vs potential". Claude Code agent
files have no include mechanism, so some duplication is unavoidable. Keep the short core rules
inline (they must load with the agent — P1 showed agents do not reliably open referenced files),
and make the wording identical so the agents behave the same.

## 5. Should an Architect or Test Engineer agent be added? No.

- **Architect**: the checkable part (conformance to `ARCHITECTURE.md`) is a review task and fits
  code-reviewer. The judgement part is the tech lead's by design (`CLAUDE.md`), and the built-in
  `Plan` agent is available for plan drafting. A sixth agent would also conflict with
  `CLAUDE.md` "No additional specialist agents beyond the five".
- **Test Engineer**: qa-engineer's brief already is test design; its gaps are methodology and
  grounding, fixed by editing it.

## 6. Proposed responsibility model

| Decision / artefact | Owner | Consulted | Trigger |
|---|---|---|---|
| Scope, MVP, acceptance criteria | product-manager (advice), tech lead (decision) | ux-designer | new feature with unclear value |
| User flow, states, copy, accessibility | ux-designer (advice) | — | user-facing change |
| Architecture decision, trade-off | tech lead | code-reviewer (conformance), security-reviewer (if trust/crypto) | new component, protocol or transport change |
| Defects in a change, architecture conformance, test gaps | code-reviewer | — | after significant implementation |
| Attacker-model findings, crypto, trust, privacy | security-reviewer | — | `CLAUDE.md` security triggers |
| Test plan by level, failure injection, evidence | qa-engineer | receives code-reviewer/security-reviewer findings | before "done" on significant work |
| Final decision, implementation, running tests/builds, keeping registers current | tech lead | — | always |

### 6.1 Cross-verification opportunities (explicit, judgement-driven — no orchestration framework)
1. **Finding → regression test**: confirmed findings of code-reviewer/security-reviewer go to
   qa-engineer, which proposes the test that would have caught each one.
2. **Acceptance criteria → test plan**: product-manager criteria are qa-engineer's input.
3. **UX state inventory → QA scenarios**: ux-designer's state × platform table becomes the
   qa-engineer scenario list for connectivity/pairing changes.
4. **Security fix → code review**: already practised for F12–F15 [M]; keep it for every security fix
   (correctness of the fix is a code-review question, sufficiency is a security question).

## 7. Handoff procedure (currently undefined)

Every delegation today is a free-form prompt [H]; quality depends on what the main session remembers
to include. Six of 17 code-reviewer prompts mentioned a diff [H]. Proposed **review request
contract**, written by the main session before calling any reviewer:

1. Goal and intended behaviour (one paragraph), and the spec/issue it implements.
2. Base commit and changed files; **the diff saved to a scratchpad file** whose path is given
   (agents stay read-only and can still see exactly what changed).
3. Tests and builds run, with results (what passed, what was not run).
4. Hardware evidence, if any, and its conditions.
5. Known related findings (IDs from `docs/SECURITY_STATUS.md`) and decisions already taken.
6. Explicit out-of-scope items.

Return format: the unified finding format (§8).

## 8. Shared vs role-specific knowledge

| Knowledge | Shared or role-specific | Where it should live |
|---|---|---|
| Severity + confidence scale, finding format, evidence labels | Shared | Identical inline block in each reviewing agent (code, security, qa) |
| Review request contract | Shared (main session uses it) | `CLAUDE.md` |
| `ARCHITECTURE.md`, domain READMEs, `docs/protocol.md` | Shared | Referenced by code-reviewer, security-reviewer, product-manager |
| Known finding register | Shared | `docs/SECURITY_STATUS.md` (needs to be committed to be reliable) |
| Bridgey recurring defect checklist | code-reviewer | new `docs/agents/code-review-checklist.md` or inline |
| Crypto KB, attacker models, deviation register | security-reviewer | `security-knowledge/`, agent file |
| Test estate map, failure-injection catalogue, HW confounders | qa-engineer | new `docs/agents/qa-test-estate.md` or inline |
| Platform UX conventions, accessibility checklist, `ui/README.md` | ux-designer | agent file + links |
| Product principles, roadmap pointers | product-manager | agent file |

## 9. Tool permissions

- All five agents are read-only. **No unnecessary permission found.** None needs Edit/Write.
- Read is not path-restricted; agents could read `my-doc/` or files outside the repo. Low risk
  (output goes only to the main session), noted for completeness.
- Missing capability: diff visibility. Solved by the handoff contract (§7) without granting Bash.
  Granting Bash (even git-only) would break the "read-only" guarantee stated in `CLAUDE.md`
  and is **not** recommended.
- Context leakage: P1 found that `MEMORY.md` and the agent definition leak into subagent context
  [P1]. Consequence: memory statements such as "F12 fixed" can bias a reviewer, and BASE arms of
  experiments are not clean. Mitigation is in the validation plan, not in permissions.
