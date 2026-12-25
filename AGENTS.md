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
   What "tests green" must mean for a task: Engineering procedure below.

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
- Trust: a new pairing is only possible via QR pairing over TLS (pair-v1, docs/architecture/security/tls13/pairing-tls.md; QR payload and trust rules in docs/QR_PAIRING_V1.md).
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
  is missing. Exception: for security-relevant, protocol or cross-platform
  work, phases 1 to 3 of the Engineering procedure come before the first edit
  and may take longer; then report the plan and the missing pieces instead of
  starting to edit.
- When a step is done, end with "Hotovo: <step>" + what the next step needs to
  know (file:line of what you changed), so the next session can start cold.

## Workflow
Session mechanics. How deep to understand and verify is set by the Engineering
procedure that follows this list.

1. Plan: todo list of 3–6 steps.
2. Find: `grep -n -i <term> REPO_INDEX.md`, then grep in the code.
3. Understand: read exact ranges; delegate big files per your tool's team rules.
4. Change: smallest edit that solves it, matching the file's style and comment
   density. Update KDoc/comments that the change makes untrue.
5. Test: run the relevant tests, then the whole suite of that platform.
6. Review: a reviewer on the diff (Claude Code: code-reviewer; OpenCode: review); fix confirmed findings.
7. Report in Czech: changed files (file:line), test results, review findings,
   what is unverified or needs a hardware test.

## Engineering procedure (default for every task)
Applies to every area: Android, macOS, transport, pairing and identity, Trust
Registry and authorization, media and continuity, KVM, persistence, the Agent
Session Engine and backend. Scale the depth to the risk: a doc-only change needs
phases 1 and 6; a protocol, crypto, trust or revocation change needs all seven,
written down. No bureaucracy: a one-line fix gets a one-line plan.
The task's own authorization wins ("read only", "no builds or tests", "do not
commit"): follow it and report what stayed unverified because of it.

1. **Understand.** Read the code and the other platform's half. List the
   components, dependencies, security and reliability implications. Keep facts
   (read this session), inferences and unknowns apart; say "neověřeno" for the last.
2. **Define behaviour.** Expected behaviour, normal and failure paths, edge and
   lifecycle cases (cancel, restart, sleep, reconnect), acceptance criteria, and
   how each criterion will be verified.
3. **Design tests.** Find what is already covered by reading assertions, not test
   names. List the missing tests with their level (unit, component or
   integration, cross-platform, hardware) and the expected result. No duplicates.
   Wire formats and crypto get shared vectors that both platforms consume.
4. **Implement.** The smallest reasonable change, tests added in the same step,
   existing architecture and conventions kept, no unrelated refactoring.
5. **Verify, widening.** Relevant unit tests, then component or integration tests,
   then cross-platform checks, then the whole suite of the platform (commands:
   Build and test), then hardware or real environment where OS, radio, keystore,
   sleep, camera or input behaviour matters (docs/project-handbook.md,
   "Testování"). Compiling, or having written a test, verifies nothing.
6. **Review.** Read the final diff: security and failure paths, regressions, side
   effects, acceptance criteria. Specialist agents are proposed, never started
   on your own (CLAUDE.md).
7. **Complete.** Done only when the acceptance criteria and the planned
   verification are met. Report what changed, what was tested, what passed and
   failed, what is unverified, remaining risks and follow-ups.

Default principles:
- Every meaningful change has a verification strategy before it is written.
- Every found bug gets a regression test where practical.
- Tests come from the expected behaviour, not from the code as written.
- Security-critical failure paths (reject, rollback, revoke, expiry, replay) have
  explicit tests of the failing branch, not only of success.
- Mac and Android behaviour and protocol are checked against each other.
- Unit tests do not replace integration tests; neither replaces hardware
  verification when hardware behaviour matters.
- A successful build proves nothing about behaviour. Never claim a verification
  that did not happen.
- A failing test is never skipped or silenced: report the exact error and whether
  it predates your change.
- Keep existing uncommitted changes. Stay inside the task's scope. Never commit,
  and never widen the scope or refactor on your own.

### Standing review requirement: QR pairing call sites
Canonical statement (referenced from docs/QR_PAIRING_V1.md §11.1; do not copy it elsewhere).
- Production QR pairing code uses the secure default generation path. The call sites
  `QrPairingInitiator(` in `PairingCoordinator.kt` and `QrPairingResponder(` in `Pairing.swift` must not
  pass deterministic test values, custom randomness (a custom `random`) or a custom clock (`now`).
  (Since TLS step 5 the QR v1 handshake and its `fresh`/`ephemeralKey` injection points are gone; pairing is pair-v1.)
- The injection points exist for testability only (fixed values replay the shared reference vector in the tests).
  Test values live in test sources and `protocol/test-vectors/` and never in production code or configuration.
- Any future diff that touches `PairingCoordinator.kt` or `Pairing.swift` must say, in its review, that this was
  checked. The source scans in `QrPairingVectorReplayTest(s)` are a supplementary safeguard, not a substitute.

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
- transport, TLS: TlsControlTransport, TlsConnectionRegistry, TlsIdentityLifecycle, PairTls,
  core/connection/tls-auth; BLE crypto: ChannelSecurity, ProtocolCrypto (Mac only)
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
