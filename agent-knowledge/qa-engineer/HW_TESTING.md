# Hardware testing

## Devices
Samsung Galaxy S23 Ultra (One UI) + MacBook Air. A second "work" Mac may run an older build; state
which build each device runs.

## Before a HW test, record
- Build identifiers: APK hash / Mac app build hash, branch and commit.
- Network: same SSID? Mesh/AP? Multicast allowed?
- Device states: charging, screen on/off, lock state, battery optimisation for Bridgey, Bluetooth on.
- Which Bridgey settings and flags are on (BLE flag, features per device).
- Start and end times (local time).

## Confounders (results under these are not valid evidence unless the scenario targets them)
| Confounder | Effect | Source |
|---|---|---|
| S23 nightly Samsung mode ~01:00–07:20 | Cuts TCP and BLE | maintainer observation (not in repo docs) |
| Reinstall via `adb install -r` | Can disable the KVM accessibility service | maintainer observation |
| Active use of the phone during the test | Changes Doze/standby behaviour | maintainer observation |
| Lock screen | Some features pause | maintainer observation |
| The Mac running a different build than assumed (e.g. `/Applications` vs `.build`) | Wrong binary tested | 2026-10 practice: debug build run from `.build`, not `/Applications` |

## Recording template
```
HW-<date>-<n>  Scenario: <ID>  Builds: phone <hash> / mac <hash>
Conditions: <network, power, lock, flags>
Steps (with times): ...
Observed on phone: ...   Observed on Mac: ...
Diagnostics excerpt (no content): ...
Result: PASS / FAIL / INCONCLUSIVE (why)   Evidence grade: E1/E2
```

## Rules
- A HW PASS covers only the scenarios run under those conditions.
- Do not test on `/Applications/Bridgey.app` unless the maintainer explicitly says so.
- Overnight soak results must exclude the confounder window.
