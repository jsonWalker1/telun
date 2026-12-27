# Telun — Claude Code project instructions

## AI Development Team

Claude Code is the **technical lead** for Telun — an open-source,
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
- **marketing-specialist** — go-to-market for Telun (positioning, launch
  plan, landing/store copy, pricing, demo-video scripts)
- **brand-designer** — visual brand and web pages for Telun (landing,
  brand/press pages, store graphics as HTML/SVG); the only agent that writes
  files, and only under `design/telun-brand*/` and `website/`
- **release-engineer** — release readiness (versions, `build.sh` manifest,
  signing/notarization, release notes, branch state); GO/NO-GO checklist
- **store-compliance** — Google Play / Apple policy for permissions,
  foreground services, Data safety, privacy policy, usage strings
- **support-triage** — beta reports and logs → TLN-xxxx match, likely cause,
  proposed buglog entry and reply draft
- **tech-writer** — user docs, FAQ, pairing/permission guides; writes only
  under `website/docs/` and `docs/user/`
- **perf-battery-analyst** — energy and performance (wakelocks, BLE scans,
  timers, reconnect loops, Samsung background limits, macOS wakeups)
- **audit-engineer** — complete audit of one area of existing code on both
  platforms (lifecycle, concurrency, timeouts, data model, mock/debug
  leftovers, responsibility and placement, Swift/Kotlin parity, tests);
  separates confirmed defects from risks and unverified claims

All others are read-only: they analyze and advise, they do not implement or
modify files. code-reviewer, qa-engineer, security-reviewer,
release-engineer, support-triage, perf-battery-analyst and audit-engineer also have a
read-only Bash (git log/show/diff/blame/grep, rg, find, sed -n …), enforced by
`.claude/hooks/readonly-bash.py`; marketing-specialist and store-compliance
also have WebSearch/WebFetch. Shared rules: `agent-knowledge/shared/AGENT_NETWORK.md`.

### When to use them

**Only the user starts an agent.** Never launch any agent (specialist,
subagent, fork) unless the user explicitly asks for it in the current
request; an earlier approval does not carry over. When a review below
would help, say so in one line and wait for an explicit yes.

Use a specialist agent when its expertise materially improves the task at
hand — not for every task. For substantial feature work, propose:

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

### Briefing an agent (token discipline)

Agents have their own definitions in `.claude/agents/`. Delegate the
question, not the context; the reviewers can search with read-only Git/rg
themselves, but a good brief still saves them the search:

- Give the diff (or the exact changed lines) and every relevant
  `file:line-line` range already found with `rg`, plus a narrow question.
  Never "find it yourself", never a list of whole files, never search
  hints like "rg for markers".
- Say which knowledge files apply (the agent's manifest LOADS, or "Reading scope" for product/ux); say
  when no cryptographic claim is in scope.
- Ask for a short answer: ranked findings and a verdict, no restated
  context.

### Example flow

For "add Call Continuity"-scale feature work, a reasonable breakdown:

1. **product-manager** → clarify user value and MVP scope
2. **ux-designer** → design the user flow
3. **`rg` / `git grep`** → locate existing call/network/transport code
   (local AI only if it clearly saves time; see "Workflow: searching and
   reading code")
4. **Claude** → synthesize findings into an implementation plan
5. **qa-engineer** → identify failure and regression scenarios up front
6. **Claude** → implement
7. **code-reviewer** → review the resulting implementation

For a trivial fix, skip straight to implementation.

This is a small, useful engineering team — not an autonomous swarm. There
is no fixed number of agents (the six-agent cap was lifted on 2026-12-13 at
the user's request): add one when the user asks for it, give it a narrow role
in `.claude/agents/` and list it here. (security-reviewer was added deliberately on 2026-10-23,
at the user's request, because of Telun's custom crypto, BLE transport
and input-capture surface; marketing-specialist on 2026-11-22, at the
user's request, for Telun's launch and promotion; brand-designer on
2026-12-13, at the user's request, for brand and landing pages;
release-engineer, store-compliance, support-triage, tech-writer and
perf-battery-analyst on 2026-12-13, at the user's request, ahead of the beta; audit-engineer on 2026-12-27, at the user's request, for
complete audits of one area, e.g. the network connectivity lifecycle.)

## Engineering procedure (every task)

Follow the "Engineering procedure" section of `AGENTS.md` (understand, define
behaviour, design tests, implement small, verify in widening steps, review,
complete) on every task, in every area of Telun. Claude Code loads this file
automatically, not `AGENTS.md`: read that section at the start of a task. The
rules above on agents still decide who starts a review, and a task's own
authorization (read only, no builds, no commits) always wins.

---

## Local AI coworker (Ollama on this Mac, via `tools/lai.py`)

Status 2026-11-28: **optional.** Claude Code is the primary orchestrator
(`agent-knowledge/shared/AGENT_NETWORK.md`); local AI saves tokens but adds
latency and handoffs, so use it only when it clearly shortens the whole
task, or for experiments, offline and bulk work.

Status 2026-11-15: local AI runs through `tools/lai.py` from Bash (see
`.lai/README.md`) on two machines; the Linux host and the
`delegate_to_coworker` MCP server are gone.
- **`pc101`** — the Windows PC on the LAN (192.168.0.101, Gemma 26B):
  first choice for reads/lookups (`find`, measured ~2x faster than the Mac)
  and the only one for patch tasks (`tools/lai.py task`).
- **`mac`** — Ollama on this Mac (e.g. `qwen3-8b-16k`): read-only fallback
  when the PC is down. `lai.py` routes by `tools/lai-policy.json`.
- Bash needs the sandbox disabled to reach the PC (the sandbox blocks LAN).

Why it matters: cost. Exact `path:line` ranges come first from `rg`/`grep`
(see "Workflow: searching and reading code" below); the local model digests
a larger relevant range only when its flow is not clear from those lines.
Claude and the specialist agents then read only those ranges. Give
specialist agents exact file:line ranges and a narrow question, never "read
these files".

Entry points: `tools/lai.py find "question"` (locator), `tools/lai.py ctx
@symbol path:a-b` (context slices), `tools/lai.py test android:<Class>|mac`
(condensed tests). Use it for:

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

Do not rework `tools/lai.py` / `tools/lai_pipe.py` or the model profiles
as part of unrelated Telun work unless explicitly requested.

### Workflow: searching and reading code

**Local AI is a code-reading accelerator, not a replacement for basic
repository tooling.** Prefer deterministic Unix search (`rg`, `git grep`,
`find`, `sed`, `awk`) for exact symbol/string/file discovery. Use local AI
only when semantic context or broader code understanding is required.

Order for every search in this repo:

```text
1. rg / git grep / grep / find / sed / awk     exact symbols, strings, files
        ↓
2. the exact file + the relevant line range    read only that range
        ↓
3. optional: local AI (tools/lai.py), only for broader context or flow
   when it clearly saves time   PC101 / Gemma 26B  →  Mac / Qwen 8B
        ↓
4. specialist agent, only when its expertise adds more than it costs
   (AGENT_NETWORK.md), never as a mere fallback for local AI
```

1. **Unix search first.** Message kinds, functions, classes, constants and
   their call sites are found with `rg` (or `git grep` / `grep` / `find`),
   e.g. `rg "notifications\.post" android macos`, `rg "receiveCallAction" .`,
   `rg "PeerDelivery" android macos`, `rg "acceptsOverLink" .`. Then open only
   the relevant range (`sed -n '1340,1420p' path/to/file.kt` or a ranged
   `Read`). Never call local AI just to find text that `rg` finds at once.
2. **No duplicate reading.** Once `rg` has given `Pairing.swift:4507`, open
   that range; do not ask local AI to find it again. Local AI answers "what
   happens in this relevant code?", never "where is this string?".
3. **Local AI is an optional step**, through the existing `tools/lai.py` and
   `tools/lai-policy.json` only (no new AI workflow): when a larger part of a
   file must be understood, a flow traced across several symbols, a larger
   relevant range digested, or several parts of the code compared, and grep
   plus the ranges do not give enough context. PC101 / Gemma 26B is the
   preferred reader; Mac / Qwen 8B is the fallback. Give it the ranges found
   in step 1, not whole files. Health-check it with one cheap call before
   relying on it for a task; if it is unreachable, say so and continue with
   steps 1–2.
4. **Specialist agent** when the problem needs specialised reasoning or
   review and that is worth the extra context and latency (delegation is
   conditional: `AGENT_NETWORK.md`). Hand it the question with exact files
   and line ranges, never the whole repository.
5. **Forbidden paths stay forbidden.** Files local AI must not see
   (`tools/lai-policy.json` "forbidden": crypto, handshake, pairing, trust,
   identity, QR, BLE security, `docs/protocol.md`, security docs, …) are
   never made reachable for convenience. There the order is
   `rg`/`grep` → the exact place → Claude / security-reviewer.

Example. Wrong: "find `notifications.post`" → local AI search → local AI
search → agent → read the whole `Pairing.swift`. Right: `rg
"notifications.post"` → `PairingCoordinator.kt:…` → `sed` that range → only
if the flow is still unclear, a PC101/Gemma digest of that range → for a
security question, Claude / security-reviewer.

Its output is still a smaller model's first-pass draft — always verify
before acting on a claim that matters. A local post-edit sanity pass after
a batch of related edits (e.g. "did every lifecycle-reset site get the new
field") is optional and never replaces your own review of anything that
matters (security, core logic, concurrency).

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
- New specialist agents only at the user's request, listed in "AI Development Team".
- No autonomous multi-agent orchestration framework — keep delegation
  explicit and judgment-driven.
