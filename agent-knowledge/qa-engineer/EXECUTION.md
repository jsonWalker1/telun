# Who runs a test, and how (2026-11-23)

You design; two people execute. Assign every scenario to one of them.

## Claude runs it (automatable)
Claude has a shell on the M4 MacBook Air with:
- **adb** to the S23 (`~/Library/Android/sdk/platform-tools/adb -s R5CTC1AC2MB`): logcat, `install -r`,
  `am start`, `input tap/text`, `cmd notification post` (shell package, for test notifications),
  `settings put`, `run-as dev.bridgey.android` (debug build: shared_prefs, files).
- **ssh** to the work Mac (`tomas-prace@192.168.0.74`; build in `~/Desktop/Telun.app`).
- **Builds and unit tests** on both platforms (`swift test`; `./gradlew :app:testDebugUnitTest`).
- **Mac logs**: NSLog lines are often `<private>` in the unified log; for evidence, launch with
  `open --stdout <file>`.

So Claude can run:
- a scenario that is driven by adb or a script and judged by log lines;
- a unit test that has to be written;
- a check of a file or setting.

Claude cannot run:
- anything that needs a hand on the phone or the Mac UI (except `adb input`);
- a real call or SMS from another phone;
- moving between networks;
- anything while the user is using the phone ("don't touch the phone while the user uses it").

## The user runs it (manual)
Real calls, notch hover and clicks, the Webcam in Zoom, walking out of Wi-Fi range, overnight runs.

For each manual scenario, give:
- at most 5 numbered steps;
- the expected result on each device;
- the one log line Claude should look for afterwards.

## Log markers (grep `PLUGIN|CONNECTION|MEDIA|NOTIF_DIAG` on the phone)
| Area | Phone logcat (tag `Bridgey` / `Telun`) |
|---|---|
| Notifications | `PLUGIN notification observed package=` (seen) → `PLUGIN notification sent package=` (sent). On reconnect: `notification target=<id8> reconcile=true` and `notification reconcile reason=…` |
| Connection | `CONNECTION lost: <reason>`, `clean disconnect … peer=<id8>` |
| Files | `PLUGIN file accepted / received / sent / cancellation`, `PLUGIN folder stopped at the limit` |
| Media | `MEDIA target=<id8>`, `MEDIA state sent` |
| Telemetry | `PLUGIN cpu/memory/battery received`. It is sampled only while a panel is open, so a gap is not a disconnect |

Device ids: `ff185f1a` = M4 (home), `fdc4c4d5` = work Mac.

## Rules
- Record which build each device runs before testing. The work Mac often lags behind.
- Phone night mode ~01:00–07:20 cuts TCP and BLE. Results from that window are invalid.
- `adb install -r` can unbind the accessibility service. Check it before KVM or camera-ring tests.
