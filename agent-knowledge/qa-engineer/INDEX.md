# qa-engineer — index

| Read | When |
|---|---|
| `../shared/QUALITY_STANDARD.md` | every task |
| `METHODOLOGY.md` | every task |
| `TEST_ESTATE.md` | every task (map scenarios to existing tests) |
| `REGRESSION_LIBRARY.md` | every task: pick the areas the change touches |
| `FAILURE_INJECTION.md` | networking, reconnect, lifecycle, BLE, multi-device changes |
| `HW_TESTING.md` | any scenario that needs real devices |
| `EXECUTION.md` | every task: who runs each scenario (Claude via adb/ssh/logs, or the user by hand), log markers |
| `TELUN_AREAS.md` | notch, notification target, webcam, folders, Photos, router, camera pill, Labs |
| `SECURITY_TESTS.md` | a new message kind, permission, exported component, or data leaving the device |
| `../shared/PLATFORM_CONSTRAINTS.md` | lifecycle, background, permissions |
| `../shared/ARCHITECTURE_FACTS.md` §4–§5 | multi-device routing, BLE |
| `docs/testing-0.6.md`, `docs/security-testing.md` (repo) | release acceptance, security test gates |

Area lookup → `REGRESSION_LIBRARY.md` sections: Pairing (R-PA), Reconnect (R-RC), Forget/re-pair (R-FG),
Multi-device (R-MD), BLE (R-BL), Notifications (R-NO), Media (R-ME), Files/Clipboard (R-FI), Calls (R-CA),
Permissions (R-PE), Diagnostics/privacy (R-DI), Build configuration (R-BU).
