# Bridgey agent ecosystem — inventory

Audit date 2026-11-01, branch `feature/multi-device` at `189462f` plus the uncommitted working tree.
This is an audit-and-proposal document. No agent definition, project instruction, memory file or
knowledge-base file was changed to produce it.

## Evidence labels used in all `docs/agent-review/` documents

| Label | Meaning |
|---|---|
| **[S]** | Static inspection of a file during this audit (definition text, docs, KB files) |
| **[H]** | Historical behaviour: analysis of retained subagent transcripts in the local Claude Code transcript directory for this project (`~/.claude/projects/<project>/<session>/subagents/`) (10 sessions retained). These runs happened in the past; **no agent was run for this audit** |
| **[P1]** | The archived P1 pilot, `~/projekty/bridgey-hw1/security-kb-p1/` (2026-10-31, 16 runs + probe) |
| **[M]** | A user memory note; not re-verified unless stated |

No new behavioural testing was performed. Every claim about how an agent *behaves* is [H] or [P1].

---

## 1. Summary

| | Count |
|---|---|
| Project specialist agents (`.claude/agents/*.md`) | **5** |
| User-level agents (`~/.claude/agents/`) | 0 (directory absent) |
| Project skills / project `settings.json` / hooks | 0 / 0 / 0 |
| Agent-specific knowledge base | 1 (`security-knowledge/`, security-reviewer only) |
| External delegate | 1 MCP tool (`delegate_to_coworker`), declined by the user on 2026-10-25 [M] |

**Agents requested in the task brief that do not exist:** "System Architect" and "Test Engineer".
The closest existing equivalents: architecture judgement belongs to the main Claude session (the
technical lead, per `CLAUDE.md`), and test strategy belongs to **qa-engineer**. Both are audited
as such in `AGENT_AUDIT.md` §6–§7. No agent was invented for them.

## 2. The five project agents

All five: tools `Read, Grep, Glob` only (read-only); no `model:` field (inherit the session model);
no `permissionMode`, no hooks, no skills referenced.

| Agent | File | Size | Last change | Git state | Runs in retained history [H] |
|---|---|---|---|---|---|
| code-reviewer | `.claude/agents/code-reviewer.md` | 67 lines | 2026-09-28 (`b2a3466`) | committed | 18 subagent runs (17 completed reports) |
| security-reviewer | `.claude/agents/security-reviewer.md` | 129 lines | 2026-10-31 | **committed base (`6b8ba27`) + 44 uncommitted lines** | 41 (34 pilot runs, 3 probes, 4 real reviews) |
| qa-engineer | `.claude/agents/qa-engineer.md` | 63 lines | 2026-09-28 (`b2a3466`) | committed | 1 |
| ux-designer | `.claude/agents/ux-designer.md` | 60 lines | 2026-09-28 (`b2a3466`) | committed | **0** |
| product-manager | `.claude/agents/product-manager.md` | 57 lines | 2026-09-28 (`b2a3466`) | committed | **0** |

Retention caveat: only 10 session transcripts are retained, so "0 runs" means "none retained", not
"never used". It does mean no output from ux-designer or product-manager is available to assess.

### 2.1 code-reviewer

| Field | Content |
|---|---|
| Role | Senior technical reviewer, Kotlin + Swift, custom local protocol (`:7–9`) |
| Primary responsibility | Review after significant implementation changes (description, `:3`) |
| Instructions | Must read the real repo before claims (`:11–16`); 11-item priority list from correctness to regressions (`:18–36`) |
| Constraints | No file changes; no invented APIs; no style-only criticism; do not approve on "compiles" (`:38–46`) |
| Tools | Read, Grep, Glob — **no Bash, so no `git diff`/`git log`** |
| Knowledge sources referenced | None by name (no `ARCHITECTURE.md`, `docs/protocol.md`, `SECURITY_STATUS.md`) |
| Dependencies on other agents | None stated; `CLAUDE.md` says security-reviewer "complements code-reviewer" |
| Expected input | Unspecified; in practice an ad-hoc prompt naming changed files and the base commit [H] |
| Output | Per finding: severity (blocking/significant/minor), location (file, function/class), problem, why, direction (`:48–55`); closing sections Confirmed / Potential / Looks correct (`:61–67`) |

### 2.2 security-reviewer

| Field | Content |
|---|---|
| Role | Security reviewer against an explicit attacker model (`:7–10`) |
| Primary responsibility | Handshake, crypto, keys, pairing/trust/forget, new transport or non-session message kind, permissions/input capture, data leaving the device (description `:3`, mirrored in `CLAUDE.md`) |
| Instructions | Inspect real code end to end (`:12–18`); 5 attacker models (`:20–33`); 7-area review order (`:35–56`); evidence and citations (`:58–69`); deviation register (`:71–76`); composition analysis (`:78–83`); adversarial self-check (`:85–89`); 3-way classification (`:91–95`) |
| Constraints | No file changes, no exploits, no invented checks, no generic advice, "AI review is not an audit" (`:97–107`) |
| Tools | Read, Grep, Glob |
| Knowledge sources | `security-knowledge/index.md` + `sources.yaml` (`:60–69`) |
| Dependencies | None stated |
| Output | Per finding: severity (critical/high/medium/low), attacker, location (file:line), problem+impact, direction (`:109–115`); 8 closing sections (`:120–129`) |
| Note | Lines 58–96 and three closing items (`:124`, `:126–127`) are **uncommitted** (P0 of the KB work, 2026-10-31). P1 confirmed they load [P1]. |

### 2.3 qa-engineer

| Field | Content |
|---|---|
| Role | Testing and failure analysis; "find ways Bridgey can fail" (`:7–10`) |
| Primary responsibility | Before significant work is called complete; networking/reconnect/lifecycle/cross-platform changes (`:3`) |
| Instructions | 11 risk areas (`:12–29`); 6-step method incl. concrete scenarios and regression risks (`:31–42`) |
| Constraints | No implementation changes; no assumed test results; no hidden uncertainty (`:44–50`) |
| Tools | Read, Grep, Glob — cannot run tests or builds |
| Knowledge sources | None by name (no test docs, CI, HW-test history) |
| Output | Happy path / Edge cases / Failure scenarios / Regression risks / Recommended tests (`:52–60`) |

### 2.4 ux-designer

| Field | Content |
|---|---|
| Role | UX and interaction design, Android + macOS (`:7–10`) |
| Primary responsibility | User-facing flow, interaction, copy, pairing/permission/connectivity UI (`:3`) |
| Instructions | Ground in existing UX by reading source (`:14–17`); 6 focus areas (`:19–28`); explicit edge cases (`:30–32`) |
| Constraints | No code, no files, no architecture decisions, no invented functionality (`:34–42`) |
| Tools | Read, Grep, Glob (cannot view `design/penpot/*.png` meaningfully beyond what Read renders; not referenced anyway) |
| Knowledge sources | None by name (no `ui/README.md`, no HIG/Material, no accessibility reference) |
| Output | Current UX / Problems / Proposed flow / Edge cases / Open questions (`:44–56`) |

### 2.5 product-manager

| Field | Content |
|---|---|
| Role | Product scope and user value (`:7–10`) |
| Primary responsibility | When value, scope or MVP boundary is unclear before implementation (`:3`) |
| Instructions | 7 questions from user problem to fit (`:14–25`); challenge engineering-driven scope (`:27–30`); read README/docs/source (`:32–34`) |
| Constraints | No code; no architecture decisions unless asked; no "possible ⇒ valuable" (`:36–42`) |
| Tools | Read, Grep, Glob |
| Knowledge sources | README, `docs/` generically; no roadmap document named |
| Output | 7 sections, User problem → Open questions (`:44–54`) |

## 3. Other actors in the workflow

| Actor | Where defined | Role | Status |
|---|---|---|---|
| Main Claude session ("technical lead") | `CLAUDE.md` §AI Development Team | Decides when to delegate; owns architecture, implementation, final decisions | Active; the only actor with Edit/Write/Bash |
| `delegate_to_coworker` (local Qwen) | `CLAUDE.md` §Local AI coworker; MCP `local-ai` | Repo exploration, first-pass analysis; CLAUDE.md says "use it proactively" | **User declined it on 2026-10-25** [M]; `CLAUDE.md` not updated |
| Built-in agents (Explore, Plan, general-purpose, claude-code-guide) | Claude Code | Generic; `general-purpose` was used once for web research [H] | Not part of the documented team |
| Built-in skills `/code-review`, `/security-review` | Claude Code | Review the current diff (they have git access) | **Overlap** with code-reviewer / security-reviewer; not mentioned in `CLAUDE.md` |

## 4. Knowledge available to agents

Agents can Read any file, but only security-reviewer is *pointed* at a curated source.

| Source | Path | Referenced by any agent? | Most relevant to |
|---|---|---|---|
| Security knowledge base v1 (40 registry entries, 27 RFC/protocol texts with section maps, 6 NIST maps, 12 cards, `verify.py`) | `security-knowledge/` (uncommitted; `_cache/` gitignored) | security-reviewer | security-reviewer |
| Authoritative architecture contract | `ARCHITECTURE.md` (+ 15 domain `README.md`s) | **no** | code-reviewer, tech lead, product-manager |
| Historical architecture (marked historical) | `docs/architecture.md` | no | — (risk of being read as current) |
| Wire protocol | `docs/protocol.md` (877 lines) | no | code-reviewer, security-reviewer, qa-engineer |
| Security status and finding register (F1–F17, N-conditions) | `docs/SECURITY_STATUS.md` (uncommitted) | **no** | security-reviewer, code-reviewer |
| Security testing approach, CI | `docs/security-testing.md`, `.github/workflows/*.yml` (5) | no | qa-engineer |
| Release acceptance | `docs/testing-0.6.md`, `docs/releasing.md` | no | qa-engineer |
| HW test record | `docs/status/hw1-multi-device-2026-10-04.md`, `docs/md11/POC_LOG.md` | no | qa-engineer |
| Architecture decisions roadmap, identity/trust policy | `docs/md11/11-*.md`, `docs/md11/09-*.md` | no | tech lead, security-reviewer, product-manager |
| UI shell contract (peer-centric shell, selection rules) | `ui/README.md` | no | ux-designer |
| Design files | `design/penpot/` (uncommitted; 1 SVG + 1 PNG) | no | ux-designer |
| Feature state files | `BRIDGEY_*_STATE.md`, `KVM_*.md` (root) | no | product-manager, qa-engineer |
| Unit tests | 141 test files (`macos/Tests`, `android/app/src/test`, `platform/android/discovery/src/test`) | no | qa-engineer, code-reviewer |
| User memory (`MEMORY.md` + topic files) | `~/.claude/projects/…/memory/` | not by design, but **leaks into subagent context** per P1 [P1] | — |
