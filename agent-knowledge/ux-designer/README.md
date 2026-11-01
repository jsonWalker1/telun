# ux-designer knowledge base

Purpose: make Bridgey feel like a native Mac app on the Mac and a native Android app on Android,
with one consistent set of concepts, terms and outcomes across both. The Bridgey design system lives
in `bridgey-design-system/`.

Start with `INDEX.md`; read `../shared/QUALITY_STANDARD.md` first.

## What is here
- `CURRENT_UI_INVENTORY.md` — what the UI is today, measured from the code (surfaces, tokens in use,
  accessibility and localisation state).
- `UX_REVIEW_METHOD.md` — workflow, state-table requirement, output format.
- `bridgey-design-system/` — principles, tokens, macOS and Android guidelines, cross-platform UX,
  accessibility.
- `SOURCE_REGISTER.md` — Apple HIG and Android sources with dates and licences.

## Known limitations and outdated references
- Apple HIG is Apple-copyrighted: only URLs and original summaries are stored. HIG pages were read on
  2026-11-01 through Apple's documentation JSON; each page carries its own change-log date in the register.
- HIG now includes Liquid Glass guidance for the newest macOS. Bridgey supports macOS 13+, so guidance
  that depends on Liquid Glass applies only when running on a release that has it; prefer system
  materials and controls, which adapt automatically.
- Material Design 3 (m3.material.io) pages are JavaScript-rendered and were not read directly. Android
  guidance here comes from developer.android.com (Apache 2.0), which documents Material 3 in Compose.
- The design system is new (2026-11-01). Its token values describe what the code should converge to;
  the code does not follow them yet (see CURRENT_UI_INVENTORY.md). Brand colour is an open decision.
- The ux-designer reads code and images; it cannot run the app. Visual claims about rendering need a
  screenshot or a run by the main session.
