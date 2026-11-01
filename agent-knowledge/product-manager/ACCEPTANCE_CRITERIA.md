# Acceptance criteria

Criteria are the contract between product-manager, qa-engineer and the implementation. Each must be
**observable and testable** at a named level (unit, HW).

## Format
`AC<n> [level] Given <state>, when <action/event>, then <observable result on each device>.`

## Required categories for any feature
1. **Core outcome** on both platforms (or state that it is one-platform by design).
2. **Multi-device**: with two Macs (or two phones) connected, the action reaches only the intended device.
3. **Failure**: network loss, sleep/Doze, app restart, permission denied — the user sees a truthful state
   and can recover without reinstalling.
4. **Privacy**: what leaves the device, to whom; diagnostics contain no content.
5. **Security** (if trust, pairing, transport or permissions are touched): reference the security-reviewer conditions.
6. **Non-regression**: named existing behaviours that must not change (use qa-engineer library IDs).
7. **HW sign-off**: the scenario list for S23 + MacBook Air.

## Example (from the 2026-11-01 baseline, Mac "Forget device")
- AC1 [UI] Given a paired device in Settings, when the user chooses Forget, then a confirmation names
  the device and states the consequence; Cancel changes nothing.
- AC2 [HW] Given two connected phones, when one is forgotten on the Mac, then only that session ends,
  without reconnect, and the other phone stays connected.
- AC3 [HW] Given a forgotten phone that keeps dialing, when it reconnects for 10 minutes, then the Mac
  shows no verification prompt.
- AC4 [privacy] Diagnostics record the forget with an id prefix only.

Avoid: criteria that depend on internal state the user cannot observe (put those in tests, not ACs);
vague words ("fast", "intuitive") without a measurable bound.
