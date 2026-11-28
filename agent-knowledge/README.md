# Bridgey agent knowledge

Curated knowledge for the five project agents in `.claude/agents/`. Created 2026-11-01 by the
agent professionalization program (`~/projekty/telun/plan/archive-agent-audits/agent-professionalization/`, outside the repository).

```
agent-knowledge/
├── shared/              stable Bridgey facts + the common quality standard (all agents)
├── code-reviewer/       review checklists, Kotlin/Android + Swift/macOS review notes, test-gap method
├── security-reviewer/   method, threat model, P1 lessons; primary sources stay in security-knowledge/
├── qa-engineer/         test estate, methodology, failure injection, regression library, HW testing
├── ux-designer/         current UI inventory + bridgey-design-system/
└── product-manager/     principles, discovery and prioritisation, acceptance criteria, roadmap context
```

## How agents use this

Placing a file here does not make an agent read it. Each agent definition names the files it must
read and **when**. The rule for every agent:

1. Always read `shared/QUALITY_STANDARD.md` (short) and your own `INDEX.md`.
2. Use the INDEX to open only the topic files the task needs. Do not read whole directories.
3. Bridgey facts come from the repository. These files summarise and point to the
   authoritative file. When a summary and the repository disagree, **the repository wins**:
   report the discrepancy.
4. External guidance is cited by its URL from the agent's `SOURCE_REGISTER.md`. Copyrighted
   sources (Apple, most papers, books) are stored as URL plus an original summary only.

## Status labels used in every knowledge file

| Label | Meaning |
|---|---|
| IMPLEMENTED | In production code; a file is cited |
| SPECIFIED | Written in a spec or design doc; not implemented |
| EXPERIMENTAL | Implemented behind a flag, debug-only or off by default |
| HISTORICAL | Was true or planned once; superseded |
| UNVERIFIED | Not confirmed from the repository; treat as a hypothesis |
| EXTERNAL | Guidance from an external source; applies only as far as it fits Bridgey |

Facts carry the date they were checked (2026-11-01 unless stated otherwise) against
`feature/multi-device` at `189462f` plus the uncommitted working tree.

## Maintenance

- Owner: the main Claude session (the technical lead), with the user's approval for changes.
- Re-check `shared/PRODUCT.md` status rows when a feature changes stage.
- Re-check each `SOURCE_REGISTER.md` entry's version or date quarterly, or when an agent reports
  a source as outdated.
- Do not copy specifications into these files. Link to them.
- Nothing here replaces `security-knowledge/` (the primary-source crypto base, unchanged by this
  program), `docs/SECURITY_STATUS.md` or `ARCHITECTURE.md`.
