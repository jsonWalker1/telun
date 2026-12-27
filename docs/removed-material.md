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
| `docs/SECURITY_STATUS.md`, `docs/record-layer-v2-analysis.md`, `protocol/record-layer-v2.md`, `protocol/test-vectors/record-v2.properties`, `docs/ble-p3-admission-ticket.md` | security status and analyses of the removed application-layer (V1) transport and an unimplemented BLE admission proposal |
| `docs/status/`, `docs/testing-0.6.md`, `docs/hfp-handsfree-spike.md`, `docs/architecture.md`, `docs/reskin.md`, `docs/rollbacks/`, `modes/` | old hardware test reports, the 0.6 checklist, a parked spike, the superseded architecture notes, the reskin plan and a concept-only README |

Read a removed file from history (the removal is commit `4c34a34`):

```sh
git show 4c34a34^:experiments/tls-exporter-spike/RESULTS.md
git ls-tree -r --name-only 4c34a34^ -- experiments/
```

The TLS 1.3 design, threat model and test vectors stay: `docs/architecture/security/tls13/` and
`protocol/test-vectors/tls13/`.
