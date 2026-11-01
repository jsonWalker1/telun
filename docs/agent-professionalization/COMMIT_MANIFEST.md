# Proposed commit manifest (D15) — NOT committed

Prepared 2026-11-01 on `feature/multi-device` at `189462f`. **No `git add`, commit, push or merge was run.**
Exact file list: `COMMIT_MANIFEST.files` (one path per line, usable with
`git add --pathspec-from-file=docs/agent-professionalization/COMMIT_MANIFEST.files`).

## 1. Included (172 paths)

| Group | Files | Size | Why |
|---|---|---|---|
| `.claude/agents/*.md` (modified) | 5 | 32 KB | Updated agent definitions incl. D12/D13 |
| `.gitignore` (modified) | 1 | — | Adds `security-knowledge/_cache/` (keeps downloaded NIST PDFs/texts out of Git); required by the KB |
| `agent-knowledge/` (new) | 53 | 236 KB | Shared + per-agent knowledge bases, design system |
| `security-knowledge/` (new) | 66 | 1.7 MB | **Dependency** of security-reviewer (primary-source KB). `_cache/` excluded by `.gitignore`; `tools/verify.py` → `OK` |
| `docs/SECURITY_STATUS.md` (new) | 1 | 32 KB | **Dependency** of code-reviewer, security-reviewer, product-manager (finding register) |
| `docs/agent-review/` (new) | 6 | 88 KB | Audit that started the programme |
| `docs/agent-professionalization/` (new) | 40 | ~550 KB | Programme docs, D14 triage, this manifest, repository-safe validation evidence (inputs, answer keys, run map, prompts, reports, audit, void runs, tools, REPRODUCE.md) |

Largest files: RFC texts in `security-knowledge/standards/` (≤ ~350 KB each); nothing over 1 MB.

## 2. Deliberately excluded (left untouched in the working tree)

| Path | Reason |
|---|---|
| `README.md` (modified) | Your own rewrite, unrelated to this programme |
| `docs/QR_PAIRING_V1.md` | Unpublished draft specification. Referenced by 4 knowledge files (as SPECIFIED/uncommitted) and needed to reproduce run s9e0 → **decision D16** |
| `docs/record-layer-v2-analysis.md` | Not created by this programme; not referenced by agent files |
| `design/` | Your Penpot files; referenced by the UX knowledge base only as "when present" |
| `docs/md11/Archiv.zip`, `ip`, `my-doc/` | Your files; protected / unrelated |
| Raw transcripts and spec inputs | Local only: `~/projekty/bridgey-hw1/agent-validation-2026-11-01/` (contain e-mail, local paths, unpublished spec) |

## 3. Pre-commit checks (all run 2026-11-01; tool: `validation/tools/precommit_check.py`)

| # | Requirement | Result |
|---|---|---|
| 1 | Inspect the complete diff | Tracked changes: the 5 agent files, `.gitignore` (+3 lines, `_cache/`), `README.md` (excluded). Untracked groups listed above. Agent-file diffs reviewed line by line during the programme; previous security-reviewer rules retained (line-by-line check) |
| 2 | Agent references resolve in the same checkout | All repository paths in `.claude/agents/` and `agent-knowledge/` resolve to tracked files or files in this manifest, **except** `docs/QR_PAIRING_V1.md` (D16). Remaining unresolved strings are non-files (branch name, `.build/` output, placeholder `path/to/File.kt`, `res/values*` relative names, `gate_test.py` documented as "not in the repository") |
| 3 | `security-knowledge/` and `SECURITY_STATUS.md` included | Yes; `.gitignore` included so `_cache/` stays out; `verify.py` → `OK` |
| 4 | No production code, tests, specifications or protected files changed | `git diff` on `android macos features core ui app protocol platform diagnostics experiments context modes SECURITY.md ARCHITECTURE.md CLAUDE.md` → 0 files. `docs/QR_PAIRING_V1.md` unchanged (SHA-256 `95bae903…` equals the copy taken before the runs). `my-doc/`, `MEMORY.md`, P1 archive, `/Applications/Bridgey.app` not touched |
| 5 | No transcripts, e-mails, personal paths, credentials | No transcripts in the manifest. No absolute home paths or user name (reports regenerated with path sanitising). Credential patterns: none. E-mail hits: 206 author addresses inside verbatim RFC/Noise texts (public; the IETF licence requires unmodified copies) plus the `noreply@anthropic.com` attribution in the proposed commit message. Generic `~/.claude/projects/<project>/…` placeholders remain (no user name) |
| 6 | Validation evidence complete and reproducible | 14/14 reports, run map, exact prompts (`round2/PROMPTS.md`), 5/5 answer keys, void-run record, audit, tools; `REPRODUCE.md` with SHA-256 for every input. Two inputs (s3a1, s9e0) are local-only because they are copies of the unpublished spec; their hashes and regeneration steps are recorded |

Note: `docs/agent-review/` and some programme docs quote one short user remark and describe memory
contents in general terms (no personal data). Review if that is unwanted in a public repository.

## 4. Proposed commit message

```
agents: professionalize the five Bridgey agents with knowledge bases

Rewrite code-reviewer, security-reviewer, qa-engineer, ux-designer and
product-manager definitions: required inputs, knowledge retrieval, role
workflows, shared severity/confidence standard and first-line conclusions.
Allow proportional KB reading for small diffs (D12) and card-or-primary
reading for the security reviewer (D13).

Add agent-knowledge/ (shared Bridgey facts, per-agent bases, macOS/Android
design system), the security-knowledge/ primary-source base it depends on
(downloaded cache ignored) and docs/SECURITY_STATUS.md.

Document the audit (docs/agent-review/) and the programme with validation
evidence (docs/agent-professionalization/): 14 native runs, all criteria met;
raw transcripts kept local.

No production code, tests or specifications changed.

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>
```

One commit is proposed because the agent definitions reference both knowledge bases and the finding
register; splitting would leave intermediate commits with unresolved references.
