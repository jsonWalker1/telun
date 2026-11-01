# Agent professionalization program — overview

Date: 2026-11-01. Branch `feature/multi-device` at `189462f` plus the uncommitted working tree.
Starting point: the audit in `docs/agent-review/` (same day). **Nothing was committed.**

## Goal
Make the five existing Bridgey agents (code-reviewer, security-reviewer, qa-engineer, ux-designer,
product-manager) specialists in their discipline **and** in Bridgey. No new agent was created.

## What was done
| Area | Result | Where |
|---|---|---|
| Baseline | 4 agents run on small tasks with the old definitions **before** any change | `VALIDATION_PLAN.md` §2 |
| Shared knowledge | Product facts, architecture facts, trust model, platform constraints, glossary, common quality standard | `agent-knowledge/shared/` |
| Per-agent knowledge bases | README, INDEX, SOURCE_REGISTER, method files, checklists for each agent | `agent-knowledge/<agent>/` |
| Design system | Principles, tokens, macOS and Android guidelines, cross-platform UX, accessibility | `agent-knowledge/ux-designer/bridgey-design-system/` |
| External research | Apple HIG (32 pages read via Apple's documentation JSON), Android Developers (8 pages), licences verified for 7 source families | `SOURCE_REGISTER.md` |
| Agent definitions | All five rewritten: inputs, workflow, required knowledge retrieval, output, evidence, escalation, constraints | `.claude/agents/*.md`, `AGENT_CHANGES.md` |
| Validation | After-change runs on the same tasks (where the session allowed) | `VALIDATION_PLAN.md` |
| Open decisions | CLAUDE.md proposal and other user decisions | `OPEN_DECISIONS.md` |

## How the audit findings were addressed
| Audit finding | Addressed by |
|---|---|
| Four incompatible severity scales; no confidence model | `agent-knowledge/shared/QUALITY_STANDARD.md` §1–§2, used by all five |
| Code-reviewer has no diff | Review request contract (QUALITY_STANDARD §7) + "state inputs received" rule; diff passed as a file path. CLAUDE.md change proposed, not made |
| No test-gap duty | Mandatory Test gaps section, Grep-verified test names, T1–T5 weakening patterns |
| No Bridgey defect checklist | `code-reviewer/BRIDGEY_DEFECT_CHECKLIST.md` (C1–C12 from real review history) |
| No architecture conformance (no architect agent) | `code-reviewer/ARCHITECTURE_CONFORMANCE.md` (A1–A11) |
| Security: severity drift, no verdict rules | `security-reviewer/SEVERITY_AND_VERDICTS.md` + definition |
| Security: identifier blind spot (P1 mutant 04) | Mandatory identifier-binding rule and table |
| Security: KB cards never opened | Mandatory reading path per deviation-register row |
| Security: finding register not used | Required read of `docs/SECURITY_STATUS.md`; status new/known/regression |
| Security: no observer attacker | Attacker model 6 |
| QA: no test-evidence model; design vs execution blurred | `qa-engineer/METHODOLOGY.md`; status labels designed/executed/not run |
| QA: not grounded in test estate; HW confounders only in memory | `TEST_ESTATE.md`, `HW_TESTING.md`, `FAILURE_INJECTION.md`, `REGRESSION_LIBRARY.md` |
| UX: no accessibility, multi-device, privacy, state table | Design system + state table requirement |
| UX: no platform references | Apple HIG and Android sources summarised with dates; "don't cite HIG from memory" rule |
| PM: no acceptance criteria, no Bridgey principles | `product-manager/*` + output contract |
| CLAUDE.md conflicts (local AI, built-in review commands) | Proposal only: `OPEN_DECISIONS.md` D1–D2 |

## Boundaries respected
Not modified: production code, tests, specs, `security-knowledge/`, `docs/SECURITY_STATUS.md`,
`MEMORY.md`, `CLAUDE.md`, the P1 archive, `my-doc/`, `/Applications/Bridgey.app`. Nothing committed,
pushed, installed or deployed. Validation inputs live only in the session scratchpad.
