# Regression scenario library

Pick the areas a change touches. Each scenario lists the expected result; adapt the steps. "Why" cites
the defect or rule that motivated it.

## R-PA Pairing
| ID | Scenario | Expected | Why |
|---|---|---|---|
| R-PA1 | Unknown peer sends `pairing.offer` on an already connected session | Rejected; session keeps its key; no prompt | SV2-F12 |
| R-PA2 | `pairing.confirm` before `answer` | Rejected; no crash | SV2-F13 |
| R-PA3 | Verification left open; peer sends traffic every few seconds | Times out at 120 s on both platforms | SV2-F15, C2 |
| R-PA4 | Plaintext `pairing.cancel` on a connected session | Ignored | SV2-F14 |
| R-PA5 | Second device starts pairing while one is verifying | Second is cancelled with a clear message; first unaffected | slot rule |
| R-PA6 | User cancels from the UI on each side | Both sides return to idle; no stale prompt | UX |

## R-RC Reconnect
| ID | Scenario | Expected | Why |
|---|---|---|---|
| R-RC1 | Wi-Fi off 30 s then on (phone) | Reconnects automatically; diagnostics show an outage, not a user close | HW 2026-10-29 |
| R-RC2 | Mac sleeps 10 min, wakes | Session restored without user action within the backoff window | lifecycle |
| R-RC3 | Simultaneous dial from both sides | One session kept (lower id initiator) | ARCHITECTURE |
| R-RC4 | Phone in Doze for 1 h | Reconnects in a maintenance window or on wake; no duplicate sessions | Doze |
| R-RC5 | IP change (roam) | Reconnects using fresh presence | presence |

## R-FG Forget and re-pair
| ID | Scenario | Expected | Why |
|---|---|---|---|
| R-FG1 | Forget on Mac while connected | Session ends without reconnect; device removed; others unaffected | MD11-F2 |
| R-FG2 | Forget on one side only, other side keeps dialing | No endless prompt loop; user understands state | MD11-F1/F2 |
| R-FG3 | Forget then re-pair with code | Ends connected with a fresh pin; BLE not locked out for 10 min | B1 lockout |
| R-FG4 | Forget during a file transfer / call / BLE-held media | Each torn down cleanly; no orphan UI | C6 |

## R-MD Multi-device
| ID | Scenario | Expected | Why |
|---|---|---|---|
| R-MD1 | Two Macs connected; send clipboard to the selected one | Only the selected Mac receives | selection rule |
| R-MD2 | Preferred Mac disconnects | Legacy features follow the routing seam; preferred not replaced silently | preferred rule |
| R-MD3 | Media target Mac loses TCP, BLE up | Target held; no takeover by the other Mac during grace | MD-10/P5 |

## R-BL BLE (debug)
| ID | Scenario | Expected | Why |
|---|---|---|---|
| R-BL1 | Only BLE up; media command | Executed once; ack via BLE | P5 |
| R-BL2 | Non-allowlisted kind sent while only BLE up | Not sent | allowlist |
| R-BL3 | Queue full on send | Link survives (no sequence burn) | C7 |
| R-BL4 | Phone toggles Bluetooth | Mac reconnects without stall | `81eac47` |

## R-NO Notifications · R-ME Media · R-FI Files/Clipboard · R-CA Calls
| ID | Scenario | Expected | Why |
|---|---|---|---|
| R-NO1 | Clear All on phone while Mac offline, then reconnect | Mac clears the same set | reconciliation |
| R-ME1 | Command with no response | UI shows "no answer", never "done" | truthful status |
| R-FI1 | Kill Mac mid-transfer | Phone shows failed with retry, not stuck | QA example |
| R-CA1 | Incoming call while Mac panel closed | Call card appears; answer works | calls |

## R-PE Permissions · R-DI Diagnostics · R-BU Build
| ID | Scenario | Expected | Why |
|---|---|---|---|
| R-PE1 | Revoke notification access mid-session | Feature shows unavailable; app keeps working | permissions |
| R-DI1 | Export diagnostics after a session with notifications and files | No content, file names or addresses in the export | privacy rule |
| R-BU1 | `swift build -c release` and Android release assemble | Both compile; no debug-only feature reachable | C5 |
