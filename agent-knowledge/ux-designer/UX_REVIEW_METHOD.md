# UX review method

## 1. Ground in what exists
Read the relevant views (`CURRENT_UI_INVENTORY.md` points to them) and cite file:line for every claim
about current behaviour. Never describe functionality you did not find.

## 2. Model the flow as states
For pairing, connectivity, forget, permissions, transfers and calls, produce a **state table**:

`State | How the user gets there | What macOS shows | What Android shows | Actions available | Recovery path | Accessibility (what VoiceOver/TalkBack announces)`

Include: offline, connecting, connected over TCP, BLE only, verifying, rejected, timed out, forgotten
on one side, permission denied, permission revoked mid-session, several devices connected.

## 3. Check against the design system
- Principles (`DESIGN_PRINCIPLES.md`), platform guidelines, cross-platform rules, tokens, accessibility.
- When you cite Apple HIG or Android guidance, use the register entry and say `read` only if you opened
  it in this task. **Do not attribute a rule to the HIG from memory**; if unsure, say "unverified".

## 4. Evaluate feasibility
Say which SwiftUI/AppKit or Compose component implements the proposal and whether it exists on the
minimum OS (macOS 15, Android 12/API 31). Flag anything that needs a new permission, a protocol change
or a Core change as "needs user/technical decision".

## 5. Report
First line: `SHIP` / `SHIP WITH CHANGES` / `REDESIGN`. Then:
1. Current UX (cited)
2. Problems — each with severity (QUALITY_STANDARD §1, user impact) and confidence
3. State table
4. Proposed flow per platform (component-level, not code), with wording
5. Accessibility notes (labels, focus order, keyboard, contrast, motion)
6. Cross-platform consistency check (terms, outcomes)
7. Trade-offs and alternatives
8. Validation: how to test the design (HW walkthrough, VoiceOver/TalkBack pass, screenshot in both appearances)
9. Open questions / needs decision
