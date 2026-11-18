# Roadmap after 0.6.0-rc.3 (2026-11-17)

Order agreed on 2026-11-17. Each phase leaves both apps working and deployable.

| # | Phase | State |
|---|---|---|
| 1 | Release 0.6.0 on the current code | rc.3 on `main` (`4a81f08`), on both Macs and the phone; in daily use as the soak test |
| 2 | UI state model: one model between the core and the UI, on both platforms | done 2026-11-18 (steps 1–4) |
| 3 | Reskin (Telun, dark Ink) on top of the state model | **next** |
| 4 | Core rewrite (strangler): new core beside the old one, features moved one by one | not started |

## 1. Release 0.6.0

The rc.3 build is in daily use. Open checks before 0.6.0:
- a BLE-only run longer than one hour, and overnight,
- Forget on hardware,
- a second Mac with BLE.

Release means a `git push` of `main` only (private repository, no tag, no GitHub Release).

## 2. UI state model

**Problem.** The UI reads the core's objects directly:
- Mac: the UI uses about 80 members of `Pairing.swift` (5,784 lines), 33 of them `@Published`.
- Android: `MainActivity.kt` uses about 52 members of `PairingCoordinator.kt` (4,795 lines), which holds
  about 48 state holders.

A reskin on top of that would bind the new UI to the old core, and a core rewrite would have to keep
every member the UI touches.

**Goal.** One read-only state model per platform, and a small set of actions the UI may call. The UI
reads only the model and calls only the actions. The core fills the model. The new core (phase 4) fills
the same model later. The existing `DeviceList` and `DeviceCore` are the starting point.

**Not changed:** pairing, QR, handshake, `ChannelSecurity`, crypto, the trust registry, P3 BLE
admission, the identity model and the wire protocol. Core logic stays as it is; only the path from the
core to the UI changes.

| Step | Content | Estimate |
|---|---|---|
| 0 | Design: the model's fields, the UI actions, the mapping from today's members. Doc only, no code. | ½ day |
| 1 | Devices and connection: TCP / BLE / looking, battery, the BLE note, per-device status | 1½–2 days |
| 2 | Features and availability: what works over BLE, what needs Wi-Fi, permissions | 1 day |
| 3 | Notices and one-off messages: errors, "needs Wi-Fi", pairing prompts | 1 day |

Each step has unit tests for the model and a short HW smoke test (phone with both Macs, Wi-Fi off/on for
BLE). Total about 4–6 working days, plus about 1 day of tests spread over the steps.

**Done when:** no UI file reads a member of `Pairing` / `PairingCoordinator` other than the model and
the action set, and the tests and the HW smoke test pass.

## 3. Reskin

On top of the state model. Inputs:
- the Telun v3 notch study (dark Ink only),
- the macOS integration study,
- `design/telun-brand-study/IMPLEMENTATION_PROMPT.md` (M1–M8).

These live in `design/` and are not committed. UI strings stay "Bridgey" until a rename is decided.

## 4. Core rewrite

A strangler rewrite: the new core beside the old one, features moved one by one, filling the state
model from phase 2. Rough estimate from the upstream audit (2026-11-01): 6–10 weeks.

Order:
1. Session and handshake as an explicit state machine (root of F12/F13/F15); authenticated acks and
   cancel.
2. File transfer with flow control instead of base64 chunks.
3. The remaining features.

Needs security-reviewer, and human cryptographic review before wider use.

Before it starts, `git blame` is measured again to see how much upstream code is left and where (the
2026-11-01 figure was 16.7 %).
