# Failure injection catalogue

Choose the cheapest technique that reproduces the fault deterministically. Every technique lists what
it can and cannot simulate.

## Network (TCP, LAN)
| Fault | Technique | Notes |
|---|---|---|
| Latency, bandwidth, packet loss | macOS **Network Link Conditioner** (Additional Tools for Xcode) | Whole-machine effect; affects all traffic on the Mac |
| Reset, timeout, slow close, fragmentation (slicer), data cap | **Toxiproxy** (MIT) as a TCP proxy between devices or between app and a scripted peer | Requires routing the connection through the proxy (dial the proxy port) |
| Trickle traffic to defeat read timeouts | Scripted peer sending 1 byte or a heartbeat every few seconds | Reproduces SV2-F15-class bypasses (C2) |
| Wi-Fi off/on, roam, IP change | Toggle Wi-Fi on phone or Mac; switch SSID; renew DHCP lease | HW; record times |
| mDNS absent or stale | Block multicast on the AP or use a network without mDNS; stop advertising on one side | Tests "discovered but unreachable" |
| Unknown or hostile peer | Scripted peer (Python) that speaks the wire protocol and sends out-of-state or malformed messages | Was used for the F12–F15 HW test; not in the repo (see README) |

## Lifecycle and OS
| Fault | Technique |
|---|---|
| Android Doze | `adb shell dumpsys deviceidle force-idle` / `adb shell dumpsys deviceidle unforce` / `adb shell dumpsys battery reset` |
| Android App Standby | `adb shell dumpsys battery unplug`; `adb shell am set-inactive dev.bridgey.android true` (then `false`) |
| Process death | `adb shell am kill dev.bridgey.android` (background) or `adb shell am force-stop` (also stops services) |
| Permission revoked mid-session | `adb shell pm revoke dev.bridgey.android <perm>`; macOS: System Settings › Privacy & Security |
| Permission permanently denied | Deny twice; reset with `adb shell pm clear-permission-flags <pkg> <perm> user-set user-fixed` |
| Mac sleep/wake | `pmset sleepnow`; lid close; check timers and sockets after wake |
| Mac app quit/relaunch, login item | Quit from menu; `kill`; relaunch |
| Reinstall | `adb install -r` (note: may disable the accessibility service) |

## Bluetooth LE (debug builds only)
| Fault | Technique |
|---|---|
| Link loss | Bluetooth off/on on either device; walk out of range |
| GATT services changed | Toggle Bluetooth on the phone while connected (root cause of the 2026-10 BLE stall, fixed in `81eac47`) |
| Address rotation | Wait ~15 min or toggle Bluetooth (phone privacy address changes) |
| Slot exhaustion | Several BLE centrals connecting at once (needs extra devices) |

## Unit-level determinism
- Kotlin: `runTest` with `StandardTestDispatcher`, `advanceTimeBy`, `advanceUntilIdle` (virtual time).
  Requires dispatchers to be injectable; if they are hardcoded, say the test needs a refactor.
- Swift: XCTest expectations with timeouts, inverted expectations for "must not happen"; inject clocks
  where code uses `Date()`/`DispatchTime` directly.
