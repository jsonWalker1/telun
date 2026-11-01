# Bridgey agent ecosystem — knowledge gaps

Nothing was downloaded or added for this document. "Available" means present on this machine today.
Licence statements marked *verify* are from general knowledge and must be checked on the source's
own licence page before anything is stored locally. Default policy, as already used by
`security-knowledge/` (index.md §Licences): store a text locally only if its licence clearly
permits it; otherwise keep **metadata + URL** and let the agent say "no local source".

## 1. Principle: internal knowledge first

The largest gaps are not external. The agents are simply **not pointed at the project's own
documents**, which are authoritative for Bridgey by definition and free of licence questions.

| Internal source | Agent(s) | Capability improved | Available | Action |
|---|---|---|---|---|
| `ARCHITECTURE.md` + 15 domain `README.md`s | code-reviewer, product-manager | Architecture conformance; scoping against the real system | yes | Reference in agent text (CR-5, PM-1) |
| `docs/architecture.md` (historical) | all | — (risk) | yes | Tell agents it is historical; never cite as current |
| `docs/protocol.md` | code-reviewer, security-reviewer, qa-engineer | Protocol-contract violations; malformed-input scenarios | yes | Reference |
| `docs/SECURITY_STATUS.md` (F1–F17, statuses) | security-reviewer, code-reviewer | Known vs new vs regression | yes, **uncommitted** | Reference (SR-4/CR-4) after X-4 decision |
| QR pairing review conditions N1–N12 | security-reviewer | Same | **only in memory/outside repo** (SECURITY_STATUS.md says so) | Move into repo with approval |
| `docs/security-testing.md`, `docs/testing-0.6.md`, `.github/workflows/*.yml` | qa-engineer | Knows existing gates and acceptance rules | yes | Reference (QA-2) |
| `docs/status/hw1-*.md`, `docs/md11/POC_LOG.md` | qa-engineer | HW evidence history | yes | Reference |
| 141 test files | qa-engineer, code-reviewer | Map scenarios to existing coverage | yes | Grep-based mapping rule (CR-2, QA-1) |
| `docs/md11/11-architecture-decisions-roadmap.md`, `09-identity-trust-policy.md` | product-manager, security-reviewer, tech lead | Decisions already taken | yes | Reference |
| `ui/README.md` | ux-designer | Peer-centric shell rules | yes | Reference (UX-3) |
| `design/penpot/` | ux-designer | Current visual design | yes, uncommitted | Reference |
| Historical reviewer findings (transcripts) | code-reviewer | Recurring defect classes | local transcripts only (contain e-mail; keep local) | Distil into the CR-3 checklist (no transcript content copied) |
| HW confounders (night mode, lock screen, accessibility service) | qa-engineer | Valid HW conclusions | **memory only** | Move into repo text with approval (QA-2) |
| Battery-conscious sync rule | product-manager | Scope constraint | **memory only** | Same (PM-1) |

## 2. External sources by agent

### 2.1 code-reviewer

| Source | Capability | Why authoritative | Available | Licence / storage |
|---|---|---|---|---|
| Kotlin coroutines guide (kotlinlang.org: cancellation, shared mutable state, dispatchers) | Coroutine lifecycle, job identity, confinement | Language vendor's documentation | no | Docs repo is open source (*verify* licence); default URL only |
| Java Language Specification ch. 17 (memory model, happens-before) | Cross-thread visibility (`@Volatile`, `synchronized`) — the class of the `localConfirmed` race [H] | Normative JVM spec | no | Oracle copyright → URL only |
| The Swift Programming Language — Concurrency; Swift Evolution SE-0306/0337 (actors, strict concurrency) | Actor isolation, `Sendable`, main-actor rules | Language specification / accepted proposals | no | swift-book and swift-evolution are open source (*verify*: Apache 2.0); excerpt possible after verification |
| Android developer docs: background work, foreground service types (Android 14+), Doze/App Standby | Platform lifecycle constraints | Platform vendor | metadata only for crypto pages in `sources.yaml` | Stated CC BY 4.0 for content (*verify*; same note as `sources.yaml`); URL first |
| Apple docs: Network.framework `NWConnection` states, CoreBluetooth central lifecycle, sleep/wake notifications | Mac connection lifecycle | Platform vendor | no | Apple copyright → URL only |
| MITRE CWE entries: CWE-362 (race), CWE-367 (TOCTOU), CWE-400 (resource exhaustion), CWE-294 (capture-replay), CWE-1188 (insecure default) | Naming and recognising defect classes | De-facto taxonomy | no | CWE terms of use permit reproduction with attribution (*verify*); a short local list of IDs + one-line definitions is enough |

### 2.2 security-reviewer (beyond the existing KB)

| Source | Capability | Why authoritative | Available | Licence / storage |
|---|---|---|---|---|
| Krawczyk, SIGMA (CRYPTO 2003) | Sign-and-MAC identity binding — the design QR pairing follows | Original protocol paper | metadata (`krawczyk-sigma-2003`, unverified) | Publisher copyright → URL; author copy may exist |
| Drucker–Gueron, Selfie (ePrint 2019/347) | PSK reflection | Original attack paper | metadata | URL only unless the ePrint licence permits (*verify*) |
| Hlauschek et al., KCI (2015) | Key-compromise impersonation | Original attack paper | metadata | URL only |
| Dowling–Fischlin–Günther–Stebila, TLS 1.3 analysis (JoC 2021) | What TLS 1.3 proofs assume (proof transfer arguments in deviation rows) | Peer-reviewed proof | metadata | URL only |
| OWASP MASVS v2: STORAGE, NETWORK, PLATFORM, PRIVACY (not only CRYPTO) | Keychain/Keystore storage, exported components, logs/exports privacy | Industry mobile security standard | CRYPTO excerpt only | CC BY-SA 4.0 → storable with attribution, file stays CC BY-SA |
| OWASP MASTG (relevant test cases) | Turning findings into verifiable tests | Companion test guide to MASVS | metadata (`owasp-mastg`, unverified) | CC BY-SA 4.0 → storable excerpt |
| Bluetooth Core Specification, Vol 3 Part C (privacy, address rotation) and Part H (Security Manager) | BLE attacker model 2; address rotation interacting with trust | Normative BLE spec | no | Bluetooth SIG copyright → URL only |
| Apple Platform Security guide, Android Keystore docs | Key storage claims | Platform vendors | metadata (unverified) | URL only (Apple); Android *verify* |
| Own case studies (F1, F12, F14, F16) | Pattern recognition in this codebase | Project's own verified records | facts available in `SECURITY_STATUS.md` | No licence issue (SR-6) |
| CVE advisories already listed in `case-studies/README.md` | Comparable local-bridge pairing flaws | NVD / vendor advisories | listed, not read | Facts are citable; store a summary with URL |
| FIRST CVSS v4.0 specification | Vocabulary for impact dimensions in the severity rubric (not for scoring designs) | Industry standard | no | FIRST permits use with attribution (*verify*); URL is enough |
| OWASP Threat Modeling Cheat Sheet | Lightweight threat-model structure for new features | Community standard | no | CC BY-SA 4.0 |

### 2.3 qa-engineer

| Source | Capability | Why authoritative | Available | Licence / storage |
|---|---|---|---|---|
| Android testing fundamentals (unit vs instrumented, test doubles) | Correct test level per scenario | Platform vendor | no | *verify*; URL |
| Apple XCTest documentation (expectations, async tests) | Same on macOS | Platform vendor | no | URL only |
| OWASP MASTG | Security test cases | see above | metadata | CC BY-SA 4.0 |
| Android Doze/App Standby testing guide (adb commands to force idle) | Reproducible lifecycle failure injection | Platform vendor | no | *verify*; URL |
| Project HW confounders and test record | Valid HW evidence | Project's own records | memory + `docs/status/` | internal |

No general testing books are recommended; the measured gap is project grounding and an evidence
model, not testing theory.

### 2.4 ux-designer

| Source | Capability | Why authoritative | Available | Licence / storage |
|---|---|---|---|---|
| Apple Human Interface Guidelines: menu bar extras, settings, alerts, onboarding, privacy/permissions | macOS conventions for the menu-bar panel and permission flows | Platform vendor | no | Apple copyright → URL only |
| Material 3 + Android "Permissions" and "Notifications" design guidance | Android conventions; runtime-permission rationale | Platform vendor | no | *verify*; URL only by default |
| WCAG 2.2 (W3C Recommendation), success criteria 1.4.3, 1.4.11, 2.1.1, 4.1.2 | Contrast, keyboard, name/role/value | International accessibility standard | no | W3C Document License permits copies with notice (*verify*); excerpt possible |
| Apple Accessibility (VoiceOver, Dynamic Type) and Android Accessibility (TalkBack, font scale) developer guides | Platform accessibility APIs and checks | Platform vendors | no | URL only (Apple); *verify* (Android) |

### 2.5 product-manager
No external source is needed. The gap is internal (roadmap, state files, principles in memory).

### 2.6 Architecture (tech lead / code-reviewer CR-5)

| Source | Capability | Available | Licence / storage |
|---|---|---|---|
| `ARCHITECTURE.md`, `docs/md11/11-*.md` | The actual contract and decisions | yes | internal |
| Nygard, "Documenting Architecture Decisions" (2011) | ADR format, if `docs/md11/` style is formalised | no | copyright → URL; the format itself is a 5-heading convention |

## 3. What not to add
- Large documentation dumps (whole HIG, whole Android docs): agents with Read/Grep cannot use them
  efficiently, and P1 showed that agents don't open even the short cards on their own initiative.
  A short list of named sections beats a corpus.
- Generic secure-coding books: no evidence of a gap that they would close.
- Anything whose licence forbids local copies: store URL + metadata only, exactly as
  `security-knowledge/sources.yaml` already does.
