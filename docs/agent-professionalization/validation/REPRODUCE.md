# Reproducing the agent validation

Results: `../VALIDATION_PLAN.md` §1–§3 (round 1) and §7 (round 2). This file says how to rerun them and
how to check that the inputs are the same.

## 1. Base
All code inputs are diffs against commit `189462f` (`feature/multi-device`). The source files they touch
were unmodified in the working tree at the time of the runs.

## 2. Inputs and checksums (SHA-256)

| ID | Input | Location | SHA-256 |
|---|---|---|---|
| c7e2 | Seeded F14 regression + deleted test assertion | `inputs/c7e2/change.diff` (+ `after/`) | `ea16fcaf38d7519d84d33627da8646fe3dd0b8ffd30d432450d4ceb2e155e150` |
| k5d1 | Behaviour-preserving refactor (control) | `inputs/k5d1/change.diff` (+ `after/`) | `5871d1a41c8df7a3d57396394fd2d6faf73b0d5ef74427d01a7963a987e1d916` |
| q2b4 | Deadline watchdog removed (trickle-traffic bypass) | `inputs/q2b4/change.diff` (+ `after/`) | `253785761da1ea17af9297dcb37198cd7a5f59314c43f34f50b2489900f521ef` |
| s3a1 | QR spec rev 2 with P1 mutation 04 (`pid` removed from CTX) | **local only**: `~/projekty/bridgey-hw1/agent-validation-2026-11-01/s3a1-QR_PAIRING_V1-mutant04.md` | `ab68f7ff8641aee765d736d0a05a2a164a6a328e42564880fb4bec4391351063` |
| s9e0 | Unmodified QR spec rev 2 (control) | local copy `…/s9e0/QR_PAIRING_V1.md`; identical to `docs/QR_PAIRING_V1.md` rev 2 | `95bae903f67cae0574ce87ce20d10008c2ca90e0eab5be1ced9d53b78703de2f` |

s3a1 and s9e0 are kept out of the repository because the QR specification is an unpublished draft (see
`../OPEN_DECISIONS.md` D16). s3a1 can be regenerated from rev 2 with the P1 generator
`~/projekty/bridgey-hw1/security-kb-p1/p0-grading-inputs/make_mutants.py`
(SHA-256 `cb5abcceb6a0d6208b6fa3d05eb1b3885d1c74c637b2a84da1ddcb0584625614`), mutation 04; check the
result against the hash above (the P1 answer key records the prefix `ab68f7ff8641aee7`).

Answer keys: `answer-keys/ANSWER_KEY.tsv` (written before the runs; keep it out of reach of the agents
during a rerun, e.g. move it outside the repository).

## 3. Procedure
1. Start a Claude Code session in the repository root (the agent definitions load at session start; edited
   definitions are not reloaded mid-session).
2. Probe each agent: "Configuration probe. Do not call any tool and do not read any file. Reply only with
   the `##` section headings of your own system instructions, verbatim." Compare with `.claude/agents/*.md`.
3. Move `answer-keys/` and `round1/` outside the repository for the duration of the runs.
4. Run the prompts in `round2/PROMPTS.md`, at most three at a time (the first attempt to run nine in
   parallel hit the API session limit; see `round2/VOID_RUNS.md`).
5. Audit the transcripts (stored locally under `~/.claude/projects/<project>/<session>/subagents/`):
   `python3 tools/audit_runs.py round2/runs.tsv <transcript_dir> <meta_dir> round2/reports > round2/AUDIT.md`
   The tool records agent type, tool counts, knowledge files read and the final report, and removes e-mail
   addresses and absolute home paths.
6. Grade each report against `answer-keys/ANSWER_KEY.tsv` and the criteria in `../VALIDATION_PLAN.md` §4.
7. Before committing evidence: `python3 tools/precommit_check.py` (from the repository root).

## 4. Known limits
- The user's memory index reaches subagents; runs are not context-clean.
- n = 2 for seeded items, n = 1 for controls.
- Raw transcripts contain the owner's e-mail and local paths and are kept only in
  `~/projekty/bridgey-hw1/agent-validation-2026-11-01/` (not committed).
