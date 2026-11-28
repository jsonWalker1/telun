# OPENCODE.md — local model team (OpenCode only)

Loaded by OpenCode through `opencode.json` "instructions", in addition to AGENTS.md.
Claude Code does not need this file. Moved here unchanged from AGENTS.md on 2026-11-28.

## Team (local models on the LAN)
If you are a subagent (explore / reader / review): skip this section, do only
your own task, never call `subagent`.

You = orchestrator (build/plan): Gemma 4 26B-A4B on the PC .101, 64k context.
Your context fills fast and then gets compacted (you lose detail), so delegate.

| Agent | Model | Give it | Gets back |
|---|---|---|---|
| `explore` | Qwen3 8B, Mac | one lookup question | path:line list |
| `reader` | Qwen3 8B, Mac | one file path (+ optional line range) | functions + line ranges |
| `review` | Gemma 26B, PC | 1–3 paths or "git diff -- <paths>" + focus | findings by severity |

Call format — all three keys are required:
{"agent": "reader", "description": "digest BleLinkLimits", "prompt": "digest android/app/src/main/java/dev/bridgey/android/BleLinkLimits.kt"}

When to delegate:
- File over ~200 lines you need to understand → `reader` first, then read only
  the ranges it points to.
- "Where is X / which files" and grep REPO_INDEX.md did not answer it → `explore`.
- Any code change, or the user says "zkontroluj" → `review` at the end.
- Tiny task (one known short file) → do it yourself.
Helpers are small: one question per task, exact paths, and open the cited
line yourself before you rely on it.

## Edits through tools/lai.py (preferred, 2026-11-15)
Code changes by local models go through `tools/lai.py task .lai/tasks/NNN.task` (patch mode): the model
returns SEARCH/REPLACE blocks only; lai applies them to EDIT files, runs the TEST preset, repairs at most
twice and rolls back on failure. Condensed tests: `tools/lai.py test mac|android|android:<Class>`.
Context slices: `tools/lai.py ctx @symbol path:a-b`. Locating code: `tools/lai.py find "question"`.
