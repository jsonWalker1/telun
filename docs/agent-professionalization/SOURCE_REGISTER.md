# Consolidated source register

All external sources researched for this program. Per-agent details (exact pages, capability) are in
`agent-knowledge/<agent>/SOURCE_REGISTER.md`. **No external document was downloaded into the
repository.** Apple HIG page text was fetched into the session scratchpad (temporary, outside the repo)
to read it; only URLs and original summaries are in the repository.

"Read" = fetched and read on 2026-11-01. "Found" = located (search) but not read.

| Source family | Issuer | Version / date | Licence (verified?) | Stored in repo | Agents | Capability |
|---|---|---|---|---|---|---|
| Apple Human Interface Guidelines: 32 pages (Designing for macOS, The menu bar, Settings, Alerts, Accessibility, VoiceOver, Color, Typography, SF Symbols, Materials, Dark Mode, Layout, Windows, Panels, Popovers, Sheets, Privacy, Notifications, Keyboards, Writing, Feedback, Progress indicators, Motion, Onboarding, Toggles, Context menus, Buttons, Sidebars, Toolbars, Icons, App icons, …) | Apple | per-page change-log dates 2023-06-21 … 2026-10-28; read | Apple copyright (no licence to copy) | URL + original summary | ux-designer, product-manager (Privacy) | macOS-native design, accessibility |
| Android Developers: Material 3 in Compose; Edge-to-edge; Request runtime permissions; Compose accessibility; FGS types; Doze/App Standby; Coroutines best practices; Coroutines testing | Google | updated 2026-06-13 … 2026-10-28; read | **Apache 2.0** for docs (verified at developer.android.com/license) | summaries (quoting allowed with attribution) | ux-designer, code-reviewer, qa-engineer, shared | Android-native design, lifecycle, concurrency, testing |
| Google Engineering Practices (code review) | Google | repository; read | **CC BY 3.0** (verified) | URL | code-reviewer | Review discipline |
| The Swift Programming Language (Concurrency) | Swift project / Apple | current; **not read** (JS) | **Apache 2.0** repo (verified) | URL | code-reviewer | Swift concurrency |
| Swift 6 migration guide | Swift project | **not read** (JS) | not verified | URL | code-reviewer | Data-race safety |
| JLS Ch. 17 (memory model) | Oracle | SE 21; not read | Oracle copyright | URL | code-reviewer | Happens-before |
| CWE | MITRE | terms read | reproduction allowed with MITRE notice (verified) | IDs only | code-reviewer, security-reviewer | Defect naming |
| OWASP MASVS (8 control groups) | OWASP | read; version not shown | **CC BY-SA 4.0** (repo badge, verified) | CRYPTO excerpt already in `security-knowledge/`; nothing new | security-reviewer | Mobile security |
| OWASP Threat Modeling Cheat Sheet | OWASP | read | **CC BY-SA 4.0** (verified) | summary | security-reviewer | Threat modelling |
| OWASP MASTG | OWASP | not read | CC BY-SA 4.0 (not re-verified) | URL | qa-engineer, security-reviewer | Security tests |
| Bluetooth Core Specification 6.0 (Vol 3 Parts C, H) | Bluetooth SIG | v6.0 index found | Bluetooth SIG copyright | URL | security-reviewer | BLE privacy and pairing |
| Toxiproxy | Shopify | repository; read | **MIT** (verified) | URL (tool not installed) | qa-engineer | TCP fault injection |
| Network Link Conditioner | Apple | found via search | Apple | URL | qa-engineer | Network conditions |
| XCTest asynchronous tests | Apple | **not read** (JS) | Apple copyright | URL | qa-engineer | Async tests |
| WCAG 2.2 | W3C | Recommendation; not re-read | **W3C Document License** (verified: copies with notice allowed; no derivative specs) | contrast thresholds cited | ux-designer | Accessibility |
| The Four Big Risks | Marty Cagan, SVPG | 2017-12-04; read | copyright | URL + summary | product-manager | Discovery |
| Know Your Customers' Jobs to Be Done | Christensen et al., HBR | 2016-09; abstract read | copyright, paywalled | URL | product-manager | Problem framing |
| Shape Up | Ryan Singer, 37signals | read | © 37signals, all rights reserved | URL + summary | product-manager | Appetite, scoping |
| RICE prioritization | Intercom | read | copyright | URL + adapted summary | product-manager | Prioritisation |
| Local-first software | Kleppmann et al., Ink & Switch / Onward! 2019 | April 2019; read | no licence stated | URL + summary | product-manager, shared | Positioning |

## Licensing decisions
- Nothing copyrighted was copied. Where a licence permits storage (Android docs Apache 2.0, OWASP CC BY-SA,
  Google eng-practices CC BY 3.0, W3C), this program still stored only summaries: the agents need the
  applicable rules, not the full text, and summaries are easier to keep current.
- If full texts are wanted later (e.g. WCAG 2.2, MASVS full, Android pages), storing them is permitted
  with notices; that is `OPEN_DECISIONS.md` D7.
