# AGENTS.md — Telun (Bridgey): rules for every AI agent

Shared by Claude Code and OpenCode. OpenCode's local model team: OPENCODE.md.

## Golden rules (read these even if you read nothing else)
1. Answer the user in Czech. Code, paths, identifiers and logs stay as they are.
2. Never invent. Every file:line, function name or behaviour you state must come
   from a tool result in THIS session. If you did not read it, write "neověřeno".
3. Small context: grep first, then `read` with offset/limit (≤120 lines).
   Never read a whole file over 200 lines, never `ls -R`, never read REPO_INDEX.md
   whole (grep it).
4. Never commit, push, or run git reset/checkout/clean/stash/rebase.
5. Do not touch crypto, handshake, keys, pairing or trust unless the task says so.
6. Mac and Android are two halves of one protocol: always check the other side.
7. Done = code + tests green + comments/docs updated + short report. Not before.

## The project
Telun (working name; the code, package and repo are still called Bridgey — never
rename) is a local-first, open-source bridge between Android phones and Macs on
one LAN: notifications synced as state, media continuity, clipboard, files,
photos, calls, device status, find & ping, web/Books handoff, BLE fallback,
remote input (KVM) and screen share. No accounts, no cloud, no telemetry.
Every install is an equal peer (one phone ↔ several Macs). Test hardware:
Samsung Galaxy S23 Ultra + MacBook Air M4.

Architecture (full: ARCHITECTURE.md). Layers, dependencies point down only:
UI → App → Features → Core → Platform adapters.
- Core = Identity, Trust, Presence, Connection, Messaging, Authorization,
  Lifecycle. Core never knows any feature.
- Devices find each other via Bonjour/NSD and talk over TCP (Mac listens on
  42458), plus an optional authenticated BLE link (phone = peripheral,
  Mac = central). Sessions are encrypted (AES-GCM).
- Trust: a new pairing is only possible via QR Pairing v1 (docs/QR_PAIRING_V1.md).
  Pinned identity keys never change over the network; identity is
  hardware-backed (Secure Enclave / Android Keystore).
- Discovery or BLE data is never trusted before authentication.
- Wire format changes: docs/protocol.md first, then code on both sides.
- Battery: only telemetry stops in background; connectivity, notifications,
  clipboard and calls must keep working.

## Task size
- One session = one small change: one class/function + its tests, or one doc.
- If the task touches more than ~3 files or both platforms, do NOT start
  editing. First reply with a numbered split into small steps (each: files,
  what changes, how to test) and ask which step to do. The user runs each step
  in a new session.
- Before editing, read only what that step needs. Start editing within your
  first ~8 tool calls; if you are still reading after that, stop and say what
  is missing.
- When a step is done, end with "Hotovo: <step>" + what the next step needs to
  know (file:line of what you changed), so the next session can start cold.

## Workflow
1. Plan: todo list of 3–6 steps.
2. Find: `grep -n -i <term> REPO_INDEX.md`, then grep in the code.
3. Understand: read exact ranges; delegate big files per your tool's team rules.
4. Change: smallest edit that solves it, matching the file's style and comment
   density. Update KDoc/comments that the change makes untrue.
5. Test: run the relevant tests, then the whole suite of that platform.
6. Review: a reviewer on the diff (Claude Code: code-reviewer; OpenCode: review); fix confirmed findings.
7. Report in Czech: changed files (file:line), test results, review findings,
   what is unverified or needs a hardware test.

## Where things are
- Mac core + app: macos/Sources/BridgeyMac/*.swift,
  tests macos/Tests/BridgeyMacTests/
- Android core + app: android/app/src/main/java/dev/bridgey/android/*.kt,
  tests android/app/src/test/java/dev/bridgey/android/
- Features: features/<name>/{android,macos}, tests features/<name>/tests/…;
  names: calls clipboard files find handoff media notifications photos ping
  screen-share telemetry. KVM is still in the core dirs (Kvm*).
- core/<domain>/README.md design docs; platform/ adapters; diagnostics/.
- Docs: docs/protocol.md, docs/SECURITY_STATUS.md (findings like SV2-F8),
  docs/QR_PAIRING_V1.md, SECURITY.md; feature notes BRIDGEY_*_STATE.md.
- Ignore: design*, branding/, website/, my-doc/, logs/, experiments/,
  docs/md11/, docs/agent-*, build dirs, images, *.zip.
- REPO_INDEX.md: every file + its types/functions (regen: tools/gen-repo-index.sh).

Topic → files (same name on Mac .swift and Android .kt unless noted):
- handshake, crypto: ChannelSecurity, HandshakeGate, ProtocolCrypto (Mac only),
  RecordLayerV2, SecurityVersionPolicy
- identity, trust, pairing: IdentityKey, MacTrustRegistry (Mac), Pairing.swift,
  PairingCoordinator.kt, QrPairing*
- connection, reconnect, devices: DeviceCore, DeviceList, Discovery (Mac),
  ChannelLifecycle, Reliability, PeerDelivery, BridgeyConnectionService.kt
- BLE: BleTransport (both), BleCentral + BleLinkLifecycle (Mac),
  BlePeripheral + BleLinkLimits (Android: admission slots, tokens, timers)
- KVM: Kvm*, InputTransport, TCPInputTransport, BridgeyAccessibilityService.kt
- UI: BridgeyApp.swift, MenuBarPanelSurface.swift, *View.swift, MainActivity.kt
- settings: BridgeySettings

Code patterns to respect:
- BLE/connection callbacks carry a token (generation); stale tokens must never
  affect a newer connection. Shared state is guarded (@Synchronized / locks /
  serial queues) — keep it that way.
- Pure logic lives in small testable classes (e.g. BleAdmission); OS calls stay
  in the adapters (BlePeripheral). Put new logic in the pure class + unit test.
- record(...)/log events use snake_case names; never log keys, codes or payloads.

## Build and test
```sh
swift build && swift test                     # repo root; baseline 993 tests (2026-11-28)
JAVA_HOME=/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home \
  android/gradlew -p android :app:testDebugUnitTest  # repo root; baseline 939 tests (2026-11-28)
# one class: add --tests '*BleLinkLimits*'
```
A test count lower than the baseline means something broke or was deleted — say so.
