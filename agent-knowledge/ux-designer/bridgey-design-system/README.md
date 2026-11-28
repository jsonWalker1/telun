# Bridgey design system

Version 0.1 (2026-11-01). Status: **adopted as guidance for agents; not yet applied to the code.**
Every rule cites either a platform guideline (`../SOURCE_REGISTER.md`) or a Bridgey principle.

| Document | Use it to |
|---|---|
| [DESIGN_PRINCIPLES.md](DESIGN_PRINCIPLES.md) | decide between alternatives |
| [BRIDGEY_DESIGN_TOKENS.md](BRIDGEY_DESIGN_TOKENS.md) | choose type, colour roles, spacing, radii, icons, motion |
| [MACOS_DESIGN_GUIDELINES.md](MACOS_DESIGN_GUIDELINES.md) | design any Mac surface (menu bar, panel, Settings, alerts, notifications, permissions) |
| [ANDROID_DESIGN_GUIDELINES.md](ANDROID_DESIGN_GUIDELINES.md) | design any Android surface (Compose, Material 3, permissions, notifications, edge-to-edge) |
| [CROSS_PLATFORM_UX.md](CROSS_PLATFORM_UX.md) | keep concepts, terms and outcomes identical across platforms |
| [ACCESSIBILITY.md](ACCESSIBILITY.md) | make every control and state usable with VoiceOver, TalkBack, keyboard, larger text, reduced motion |

How it is built:
- **Native first.** Tokens are mostly *roles* that map to system APIs (SwiftUI text styles and
  semantic colours; Material 3 `MaterialTheme` roles), not hard-coded values.
- **No invented brand.** The only brand assets are the app icon and the existing Android purple scheme.
  Whether Bridgey has a cross-platform brand colour is an open decision (`~/projekty/telun/plan/archive-agent-audits/agent-professionalization/OPEN_DECISIONS.md`).
- **Same concepts, platform presentation.** A Mac user and an Android user meet the same nouns,
  states and outcomes, each in their platform's idiom.

Change process: propose changes in a ux-designer report; the main session edits these files only with
the user's approval; bump the version and date.
