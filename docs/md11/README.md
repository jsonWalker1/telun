# MD-11 — Connectivity, Recovery & Health Engine

All MD-11 POCs, audits and research in one place. A Czech translation of every document is in `cs/` (English stays authoritative). Start with **`FINAL_REPORT.md`**, then
**`11-architecture-decisions-roadmap.md`** for decisions and order.

| File | Kind | Content |
|---|---|---|
| `FINAL_REPORT.md` | summary | what was built, what is proven, recommended decision and order |
| `POC_LOG.md` | log | entry 0 Diagnostics V1, entry 1 POC-1, entry 2 POC-2; open questions; decision |
| `01-connectivity-recovery-audit.md` | audit | connectivity & recovery paths + competitive benchmark |
| `02-listener-and-macos-lifecycle-verification.md` | verification | listener death, macOS network/wake handling |
| `03-connectivity-diagnostics-audit.md` | audit | diagnostics before V1 and the proposed model |
| `04-google-identity-research.md` | research | Google identity & native cross-device capabilities |
| `05-spotify-connect-research.md` | research | Spotify Connect discovery / identity / connectivity |
| `06-cloud-fallback-research.md` | research | optional cloud fallback (FCM / APNs / relay) |
| `07-health-engine-vision.md` | research | Health / Selfcare Engine vision + minimal cloud |
| `08-phase0-decision-quality-audit.md` | audit | quality of current recovery decisions, metrics, data model |
| `09-identity-trust-policy.md` | audit + policy | identity layers, pairing / trust lifecycle, findings F1–F9, target model |
| `10-context-incident-timeline.md` | audit + design | what diagnostics must add to rebuild an incident; attribution, retention, privacy |
| `11-architecture-decisions-roadmap.md` | decisions | status A–D, decided vs open decisions, roadmap per area, next step |

## Code (stays in the source tree, uncommitted)
- **Diagnostics V1** (wired into the app, diagnostics only):
  `diagnostics/android/LinkDiagnostics.kt`, `diagnostics/macos/LinkDiagnostics.swift`,
  changes in `BridgeyDiagnostics.{kt,swift}`, `PairingCoordinator.kt`, `Pairing.swift`,
  `diagnostics/README.md`; tests `diagnostics/tests/android/LinkDiagnosticsTest.kt`,
  `diagnostics/tests/macos/LinkDiagnosticsTests.swift`.
- **POC-1** (isolated): `android/app/src/main/java/dev/bridgey/android/LinkRecoveryPoc.kt`;
  tests `LinkRecoveryPocTest.kt`, `LinkRecoveryTransportPocTest.kt`.
- **POC-2** (isolated): `android/app/src/main/java/dev/bridgey/android/LinkRecoveryLearningPoc.kt`;
  test `LinkRecoveryLearningPocTest.kt` (includes the simulation).

Branch `feature/multi-device`, base `a568282`.
