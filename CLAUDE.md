# Bridgey — Claude Code project instructions

## AI Development Team

Claude Code is the **technical lead** for Bridgey — an open-source,
local-first bridge between Android and macOS.

Available specialist agents (project-local, `.claude/agents/`):

- **ux-designer** — UX and interaction design (Android/macOS flows,
  pairing/permissions/connectivity states, error/recovery UX)
- **product-manager** — product scope and user value (user problem, MVP
  boundary, dependencies, risks)
- **qa-engineer** — testing and failure analysis (edge cases, failure
  scenarios, regression risks, concrete test suggestions)
- **code-reviewer** — technical review (correctness, concurrency,
  lifecycle, networking, reconnect behavior, security)
- **security-reviewer** — security review against an explicit attacker
  model (handshake/crypto, pairing/trust, transport authorization,
  permissions/input capture, privacy of exports/logs)

All five are read-only (Read/Grep/Glob only — no Edit/Write/Bash): they
analyze and advise, they do not implement or modify files.

### When to use them

Use a specialist agent when its expertise materially improves the task at
hand — not for every task. For substantial feature work:

- consult **product-manager** when scope or user value is unclear
- consult **ux-designer** when the feature changes user interaction
- consult **qa-engineer** before considering significant work complete
- consult **code-reviewer** after significant implementation changes
- consult **security-reviewer** only when a change touches: the handshake,
  cryptography or keys; pairing, trust or forget; a new transport or a
  message kind allowed outside the TCP session; new OS permissions or
  input capture; or data leaving the device (exports, sync, logs). It
  complements code-reviewer, it does not replace it. It is not an audit:
  security-critical protocol work (e.g. the P3 SIGMA-I handshake) still
  needs human cryptographic review before wider use.

Do **not** call every agent for every task. A trivial bug fix should
probably use none of them. The technical lead (you) decides when
specialist input is worth the round trip — use judgment, and avoid
unnecessary delegation and token usage.

Specialist output is expert input, not unquestionable truth. The final
decision and all implementation remain under your control.

### Example flow

For "add Call Continuity"-scale feature work, a reasonable breakdown:

1. **product-manager** → clarify user value and MVP scope
2. **ux-designer** → design the user flow
3. **delegate_to_coworker** (local AI coworker) → investigate existing
   call/network/transport code
4. **Claude** → synthesize findings into an implementation plan
5. **qa-engineer** → identify failure and regression scenarios up front
6. **Claude** → implement
7. **code-reviewer** → review the resulting implementation

For a trivial fix, skip straight to implementation.

This is a small, useful engineering team — not an autonomous swarm. Do
not add agents beyond these five without deliberate reconsideration of
this document. (security-reviewer was added deliberately on 2026-10-23,
at the user's request, because of Bridgey's custom crypto, BLE transport
and input-capture surface.)

---

## Local AI coworker (`delegate_to_coworker`)

> Status 2026-11-15: the MCP server is currently unavailable (missing venv);
> `tools/lai.py` (local Gemma 26B on 192.168.0.101 + Qwen 8B on this Mac) is
> the primary local-AI path — see `.lai/README.md` and the constraints below.

Separate from the specialist agents above: a Linux-hosted Qwen/Devstral
model, reached via the `delegate_to_coworker` MCP tool, for:

- repository exploration
- investigating unfamiliar subsystems
- tracing code/data/control flow across multiple files
- broad codebase research
- bug investigation
- independent implementation analysis

It is **not** a product manager, UX designer, or final decision-maker,
and it does not replace your own reasoning. Use it for repository
research when a task is broad/exploratory rather than a precise,
already-known location. Treat its output as a first-pass draft: verify
any claim that matters before acting on it or reporting it as fact —
this matters especially when multiple similarly-named files could be
conflated in its answer (see `benchmarks/` history in the `localAI`
project for a concrete case of this).

Do not modify the MCP server, retrieval logic, or worker implementation
as part of unrelated Bridgey work — that project lives outside this
repository (`~/projekty/localAI`) and changes to it are out of scope
here unless explicitly requested.

### Workflow: use it proactively, not just when asked

Before starting non-trivial feature work in this repo:

1. **Health-check first.** Send one cheap `delegate_to_coworker` call
   before relying on it for a whole task. If it's unreachable, say so
   immediately and fall back to direct `Read`/`Grep` — don't discover the
   outage mid-task after several failed calls have already burned turns.
2. **Delegate subsystem mapping before reading source yourself.** For any
   feature touching an existing subsystem (e.g. "extend telemetry",
   "modify pairing lifecycle"), open with a `delegate_to_coworker` call
   (`explain_architecture` or `find_related_files`) asking it to map the
   exact functions/line ranges/message flow you'll need — then read only
   those specific ranges yourself. Don't manually grep-and-read your way
   through a whole file when this would answer it in one call.
3. **Use `review_code` as a cheap post-edit sanity pass** after a batch of
   related edits (e.g. "did every lifecycle-reset site get the new field
   added"), before you consider the change done. It's a first-pass check,
   not a substitute for your own review of anything that actually matters
   (security, correctness of the core logic, concurrency).

Its output is still a smaller model's first-pass draft — always verify
before acting on a claim that matters. This workflow makes it the default
first move for research/mapping, not an afterthought.

---

## Constraints on this team setup

- Routing between local AI models only through the deterministic rules in
  `tools/lai.py` (task KIND, capabilities in `tools/lai-models.json`, health,
  size; order in `tools/lai-policy.json`). No AI-based router. Every run prints
  its route and the reason (`tools/lai.py route <task>`).
- Mac-local Qwen (Ollama) is used only through `tools/lai.py` and only for read
  tasks (`find`, `digest`). It never edits code.
- Local models never get file-system or shell access: they return
  SEARCH/REPLACE blocks that `lai.py` applies to the task's EDIT files only
  (all or nothing); `lai.py` runs the tests (allow-listed presets only), at most
  2 stateless repairs, rollback on failure.
- Local models never touch the paths in `tools/lai-policy.json` "forbidden"
  (handshake, crypto, keys, identity/trust, QR, BLE transport/admission/link
  limits, security docs, build/permission files, the policy and lai itself,
  CLAUDE.md/AGENTS.md, `.claude/`, `my-doc/`), never commit, never do security
  or final review. Claude reviews every diff (`.lai/results/NNN.diff`); a
  SECURITY-TOUCH flag means read the whole diff and decide on security-reviewer.
- One Claude session per batch: start from `.lai/HANDOFF.md` (git-excluded),
  not from the previous conversation; end the batch by updating it.
- No additional specialist agents beyond the five listed above.
- No autonomous multi-agent orchestration framework — keep delegation
  explicit and judgment-driven.
