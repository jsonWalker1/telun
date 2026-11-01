# Agent definition changes

All five files in `.claude/agents/` were rewritten on 2026-11-01. Tools are unchanged
(`Read, Grep, Glob` — read-only). No `model:` field added. Previous versions are preserved in git
(code-reviewer, qa-engineer, ux-designer, product-manager: `b2a3466`; security-reviewer: `6b8ba27` +
the uncommitted 2026-10-31 additions, which are kept).

Common to all five: a **Required inputs** section (state what was received), **Required knowledge**
naming exact files and when to read them, a **Workflow** specific to the role, a fixed **Output** with a
first-line conclusion, **Evidence and uncertainty** rules tied to `agent-knowledge/shared/QUALITY_STANDARD.md`,
**Escalation** to the other agents, and Bridgey **Constraints**.

## code-reviewer (67 → ~85 lines)
| Change | Audit ID |
|---|---|
| Description now names multi-device routing and tests; "reviews the diff" | CR-1 |
| Required inputs; "No diff received" rule; findings labelled pre-existing when no diff | CR-1 |
| Reads QUALITY_STANDARD, workflow, defect checklist C1–C12, test-gap method, platform file, architecture rules, SECURITY_STATUS | CR-3, CR-4, CR-5 |
| Severity Critical/High/Medium/Low + Confidence; finding format with Status, Scenario, Test | X-1 |
| Conclusion line MERGE / MERGE AFTER FIXES / DO NOT MERGE | X-1 |
| **Mandatory Test gaps section**; never name a test not found with Grep; test weakening T1–T5 | CR-2 |
| "Looks correct" must state its assumption | CR-6 |
| Security routing rule (route, don't rate exploitability) | CR-7 |
| Bridgey invariants listed as constraints | — |

## security-reviewer (129 → ~175 lines)
Everything from the previous version is kept (verified line by line; one sentence restored verbatim).
| Change | Audit ID |
|---|---|
| Required inputs; required knowledge (method, severity, threat model, P1 lessons, SECURITY_STATUS) | SR-4 |
| Attacker model 6: observer with visual or screen access | SR-5 |
| **Identifier binding** section with mandatory identifier table | SR-3 |
| **Mandatory reading path**: card → primary sections → RFC 9846 App. F.1/F.1.1 for key-schedule/PSK/composition rows; "not evidenced" rows | SR-2 |
| Composition analysis extended: plaintext control messages, forced fallback | — |
| Severity scale with Info; rated on impact, preconditions in Attacker field; verdict rules APPROVE / APPROVE WITH CONDITIONS / REJECT | SR-1 |
| Finding fields: ID, Confidence, Status, Evidence, Test | X-1 |
| Closing sections add Identifier table, cards opened, Routed | — |

## qa-engineer (63 → ~80 lines)
| Change | Audit ID |
|---|---|
| Explicit **design vs execution** labels (designed / executed / not run) | QA-1 |
| Required knowledge: methodology, test estate, regression library, failure injection, HW testing | QA-2 |
| Level selection (unit → shared vector → component with virtual time → local interop → HW) with proves / does not prove | QA-1 |
| Scenario table with existing coverage (Grep-verified), priority, status | QA-1 |
| Evidence grades E0–E3 for results given to it | QA-1 |
| Also used to turn reviewer findings into regression tests | ecosystem §6.1 |

## ux-designer (60 → ~85 lines)
| Change | Audit ID |
|---|---|
| Native standard for both platforms; design system required reading | UX-3 |
| **State table** required for stateful flows, including what VoiceOver/TalkBack announces | UX-2 |
| Accessibility section required; ACCESSIBILITY.md A1–A10 | UX-1 |
| Proposed flow per platform at component level, exact copy, glossary | UX-1 |
| "Do not attribute a rule to the HIG or Material from memory" (the baseline made exactly this error) | new |
| Feasibility on macOS 13 / API 26; flag permission/protocol/Core needs | — |

## product-manager (57 → ~80 lines)
| Change | Audit ID |
|---|---|
| Part-time maintainer and no-analytics context in the role | PM-1 |
| Four risks, appetite, adapted prioritisation score, cheapest validation | PM-1 |
| Acceptance criteria in a testable format with multi-device, failure, privacy, HW categories | PM-1 |
| Conclusion BUILD / BUILD SMALLER / VALIDATE FIRST / DO NOT BUILD | X-1 |
| "Don't turn a small cleanup into a new subsystem without saying so" (seen in the baseline) | new |
| Recorded decisions not re-litigated without new evidence | — |

## Not changed
- Tool permissions (no Bash, no Edit) — granting git access would break the read-only guarantee.
- `CLAUDE.md` (proposal in `OPEN_DECISIONS.md`).
- `model:` pinning (no evidence yet that a cheaper model is equivalent).

## Approved follow-up changes (2026-11-01, after round-2 validation)
| Decision | File | Change |
|---|---|---|
| D12 | `.claude/agents/code-reviewer.md`, `agent-knowledge/code-reviewer/INDEX.md` | Proportional knowledge-base reading for small, self-contained diffs: QUALITY_STANDARD and INDEX always; all directly relevant sources still read; files read and the reason for the reduced scope stated under "Inputs received / missing" |
| D13 | `.claude/agents/security-reviewer.md`, `agent-knowledge/security-reviewer/REVIEW_METHOD.md` §3 | Per deviation-register row: open the topic card **or** read the primary sections it lists directly; App. F.1/F.1.1 rule unchanged; cards opened and sections read must be listed under Sources used |
| D19 (c) | `.claude/agents/code-reviewer.md`, `agent-knowledge/code-reviewer/INDEX.md` | `TEST_GAPS.md` added to the always-read set; proportional reading not allowed for diffs touching pairing, handshake, session, trust/forget, BLE or a message-kind gate |

D12 and D13 were re-validated in round 3 (`VALIDATION_PLAN.md` §8; D12 PASS on the small diff, PARTIAL on the
security-relevant diff, which led to D19). D19 was **verified** on 2026-11-01 (`VALIDATION_PLAN.md` §9: PASS).
