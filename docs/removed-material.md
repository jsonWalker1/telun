# Material removed from the repository

Before the repository became public, working material that is not part of the product was removed
from the current tree. **Nothing was rewritten**: all of it is still in the git history, and some
documents and code comments still mention these paths.

| Path (no longer in the tree) | What it was |
|---|---|
| `experiments/` | throwaway spikes and POCs: `tls-exporter-spike`, `hw-key-auth-spike`, `hfp-audio-poc`, `ble-transport-poc` |
| `docs/md11/`, `docs/qr-pairing-v2/` | working history of the connectivity and QR pairing v2 analyses, reviews and test runs |
| `security-knowledge/` | local reference library of third-party standards and papers used during reviews |
| `agent-knowledge/`, `.claude/`, `CLAUDE.md`, `AGENTS.md`, `OPENCODE.md`, `tools/lai*` | instructions and knowledge for the AI agents that helped build Telun |
| `KVM_*.md`, `TELUN_*_STATE.md` | per-feature status and measurement notes (KVM, notifications, telemetry, web handoff) |
| `design/`, `design-study/`, `branding/` | brand and UX studies, app icon master and concept images |
| `docs/project-handbook.md`, `REPO_INDEX.md` | an internal handbook and a generated file index |

Read a removed file from history (the removal is commit `4c34a34`):

```sh
git show 4c34a34^:experiments/tls-exporter-spike/RESULTS.md
git ls-tree -r --name-only 4c34a34^ -- experiments/
```

The TLS 1.3 design, threat model and test vectors stay: `docs/architecture/security/tls13/` and
`protocol/test-vectors/tls13/`.
