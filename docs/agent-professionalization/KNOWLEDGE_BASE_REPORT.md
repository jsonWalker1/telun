# Knowledge base report

## Structure (`agent-knowledge/`, 2026-11-01)
| Directory | Files | Contents |
|---|---|---|
| `README.md` | 1 | How agents use the bases; status labels; maintenance |
| `shared/` | 9 | README, INDEX, SOURCE_REGISTER, QUALITY_STANDARD, PRODUCT, ARCHITECTURE_FACTS, TRUST_AND_SECURITY_MODEL, PLATFORM_CONSTRAINTS, GLOSSARY |
| `code-reviewer/` | 9 | README, INDEX, SOURCE_REGISTER, REVIEW_WORKFLOW, BRIDGEY_DEFECT_CHECKLIST, KOTLIN_ANDROID, SWIFT_MACOS, ARCHITECTURE_CONFORMANCE, TEST_GAPS |
| `security-reviewer/` | 7 | README, INDEX, SOURCE_REGISTER, REVIEW_METHOD, SEVERITY_AND_VERDICTS, THREAT_MODEL, P1_LESSONS (primary sources remain in `security-knowledge/`, unchanged) |
| `qa-engineer/` | 8 | README, INDEX, SOURCE_REGISTER, METHODOLOGY, TEST_ESTATE, FAILURE_INJECTION, REGRESSION_LIBRARY, HW_TESTING |
| `ux-designer/` | 5 + 7 | README, INDEX, SOURCE_REGISTER, CURRENT_UI_INVENTORY, UX_REVIEW_METHOD; `bridgey-design-system/` (README + 6 documents) |
| `product-manager/` | 7 | README, INDEX, SOURCE_REGISTER, PRODUCT_STRATEGY, DISCOVERY_AND_PRIORITIZATION, ACCEPTANCE_CRITERIA, ROADMAP_CONTEXT |

## Retrieval design
- Placing files in a folder does not make an agent read them (P1 showed agents skip referenced cards).
  Each agent definition therefore names **which files are always read** (short: QUALITY_STANDARD, INDEX,
  method file) and **which are read by topic** (INDEX lookup tables).
- Files are short (mostly under 150 lines) and topic-scoped, so a review reads 3–6 of them, not a corpus.
- Every Bridgey fact points to the authoritative repository file; "the repository wins" if they differ.

## Bridgey-specific knowledge added
- Peer model, layers, security distinctions, and the three separate concepts selected / preferred / routed.
- Delivery classes and the exact BLE allowlist (three media kinds).
- Pairing security vs session record security (separate layers, separate open findings).
- Current honest security posture; privacy rules for diagnostics; declared Android permissions.
- Platform facts measured from the code: macOS 13, Swift 5 language mode, `MenuBarExtra(.window)`,
  Android 26–36, Compose/M3 1.3.1, fixed purple theme, FGS types, locales.
- Recurring defect classes from 2026-09/10 reviews (C1–C12), architecture rules (A1–A11), test estate,
  regression library tied to finding IDs, HW confounders.
- Current UI inventory with measured gaps: 4 accessibility modifiers on macOS, 7 corner radii, 56
  hard-coded Android strings vs 4 resources.
- Product strategy as jobs to be done; decisions already taken; open product decisions.

## Facts taken from maintainer notes (not in repository docs)
Marked in the files as "maintainer observation": S23 nightly mode cutting TCP+BLE, APK reinstall
disabling the accessibility service, recorded test totals (676/688), ML Kit rejection, Web Handoff
explicit Open. The user should confirm these may stay in the repository (`OPEN_DECISIONS.md` D6).

## Known limitations
- Apple Swift/SwiftUI API pages, the Swift book and Material 3 site are JavaScript-rendered and were
  not read; they are registered as URL only, marked `not read`.
- Security KB gaps from the audit (empty case studies, `verify.py` heading check, OBSOLETED banners)
  were **not** addressed: the program forbade modifying `security-knowledge/`. They are listed in
  `OPEN_DECISIONS.md`.
- Facts are dated 2026-11-01; counts (tests, accessibility modifiers) will drift.
