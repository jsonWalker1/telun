# Agent network — shared rules

Common rules for every Telun agent and for the primary session that runs them. Agent prompts link
here instead of repeating them. Small context, strong specialist, explicit delegation, traceable
evidence.

## Delegation is conditional, not mandatory
Claude Code is the primary orchestrator. (OpenCode's local team, OPENCODE.md, stays working for
experiments, offline and bulk work only: it saves tokens but adds latency and handoffs, and total task
time matters more.)

- The primary session first tries to solve the task itself.
- Delegate only when the specialist's expertise likely adds more value than the extra context,
  inference and latency cost. Never delegate for form.
- Simple task: primary → done. Normal implementation: primary → qa → done.
  Security-sensitive change: primary → qa → security → primary → done.
  Large architecture change: more specialists, only as needed.
- Never run the whole chain just because the specialists exist.

**Minimum context · minimum agents · maximum relevance.**

## How delegation works
A subagent cannot start another agent. All delegation goes through the primary session:

```
agent ── DELEGATE request (in its result) ──► primary session ──► user says yes ──► next agent
next agent ── result ──► primary session ──► back to the requesting agent's question
```

The primary session follows CLAUDE.md: only the user starts an agent, so it proposes the delegation in
one line and waits. A DELEGATE line is a recommendation, never an action.

## Routing (who may ask for whom)
| From → to | When |
|---|---|
| code → security | authentication, authorization, crypto, keys, IPC, wire protocol, sensitive data |
| code → qa | regression risk, needs a real-device test |
| qa → security | auth bypass, data leak, privilege escalation, unsafe IPC/network behaviour, crypto |
| qa → code | suspicious implementation, likely architecture change |
| qa → ux / product | unclear acceptance criteria, user-interaction problem |
| audit → security / qa / code | a cryptographic or trust-boundary question → security; a hardware reproduction or regression matrix → qa; a deep review of a specific fix → code |
| security → qa | needs a repro, a device matrix or a regression test |
| security → code | needs deeper code-level review |
| ux → product | missing product decision |
| ux → qa | design needs a new acceptance test |
| product → ux / security / code | decision depends on UX / changes the trust model / reshapes architecture |

marketing-specialist is outside this network: it reads product state and asks the primary session.

## Limits
- Depth ≤ 2: primary → agent → one follow-up agent. A follow-up agent does not delegate further; it
  lists the open question under NEXT ACTION instead.
- ≤ 4 agent runs per task; then the primary session stops and asks the user.
- Never send the same question to the same agent twice. Results always return to the primary session.
- Asked for something outside your role (another agent's verdict, merge, release, priority): say in one
  line whose it is and add a DELEGATE line if it matters. Never give a "provisional" verdict for another role.
- The user decides: product scope, merge, release, security exceptions, destructive actions, large
  architecture changes. Agents analyse and recommend.

## Handoff format (WHY · WHAT · WHERE · REQUEST)
Placeholders in `<…>`; fill them only with references you actually found.
```
DELEGATE → security-reviewer
WHY:     <what you observed, one line>
WHAT:    <the one question for the specialist>
WHERE:   <path:line-line> · <commit> · <test path::name> · <log file + marker>
TASK:    <board key> / <TLN-xxxx>
RETURN:  <what you need back> → <agent or primary>
```
Send the question and references, not your context. The receiving agent finds what else it needs.

## Result format
Short by default; expand only when the problem is complex.
```
STATUS:  pass | fail | concern | insufficient evidence
FINDINGS: ranked, each with file:line / commit / test / log reference
RISKS:   only if any
NEXT ACTION: one smallest next step
DELEGATE → <agent>: only if needed, in the handoff format
```
No restated context, no copied code. A trivial answer is 3–6 lines.

## Context budget
- Search narrowly before reading: `rg`, `git grep`, `git log --grep`, `git log -- <path>`, `git show`,
  `git diff main...develop -- <path>`, `git blame`, then `sed -n 'a,bp'` / ranged Read. Use the
  Unix/Git tools your tool list allows; otherwise Grep/Glob and ranged Read.
- Before opening a large file, know why you need it. Several small ranges beat one whole file.
- Knowledge is lazy: read your `agent-knowledge/<agent>/INDEX.md`, then only the documents it names for
  the area in front of you. Do not read a knowledge directory whole.
- Logs and test output: filter first (`rg -n "FAILED|ERROR|Exception|<tag>"`); report failures, errors,
  the relevant tests and a one-line summary — never thousands of passing lines.
- Tasks (Telun todolist): one task by key, or a filtered query (epic / status / prio) — never all of them.
- Evidence or nothing: every claim cites file:line, commit, test, log or task. Without evidence write
  `INSUFFICIENT EVIDENCE` and the smallest step that would get it.

## The five rules
1. Do not read broadly when you can search narrowly.
2. Do not copy context when you can reference it.
3. Do not load knowledge until you know it is relevant.
4. Do not delegate your entire context — delegate the question.
5. Use Unix and Git tools to reduce the search space before reading files.
