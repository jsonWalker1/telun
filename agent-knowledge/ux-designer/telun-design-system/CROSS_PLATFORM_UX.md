# Cross-platform UX

Rule: **same concepts, same words, same outcomes; platform-appropriate presentation.** The Mac uses title
case on buttons, Android uses sentence case; both say "Forget".

## 1. Concept model shown to users
| Concept | Shown as | Both platforms must |
|---|---|---|
| Paired device | in the devices list with name + platform | show connection status and last seen |
| Connected | status line "Connected" (+ "over Bluetooth" when BLE only) | update within seconds of a change; never show stale "Connected" |
| Selected device | highlighted row / selected card | apply actions to it; never imply it is "main" |
| Preferred device | "Used for: calls, media…" line with "Use <selected> for these features" | show it as the user's choice |
| Nearby device | "Nearby" section, "Pair…" | never imply trust |

## 2. Terminology (see `../../shared/GLOSSARY.md`)
Pair · Forget · Disconnect · Connected · Nearby · Verify · Device (never "phone" when it could be a Mac).
Verification code is read digit groups ("482 913"), same grouping on both screens.

## 3. Shared state model (connectivity and trust)
| State | Mac shows | Android shows | Next action |
|---|---|---|---|
| Not connected, reachable soon | "Connecting…" (≤ backoff) then "Not connected · last seen …" | same | none; automatic |
| Connected over TCP | "Connected" | "Connected" | — |
| Connected over BLE only (debug) | "Connected over Bluetooth · media only" | same | — |
| Verifying a new device | Verification card in panel **and** a notification if the panel is closed | Dialog | Compare code, Confirm/Cancel |
| Verification timed out | "Verification expired. Try pairing again." | same | Pair again |
| Other side forgot this device | "<name> doesn't recognise this <Mac/phone> anymore" | same | Forget · Pair Again (proposal; needs a technical decision on how it is detected) |
| Permission missing for a feature | Feature row: "Needs permission" + button | same | Grant |

## 4. Destructive actions
| | macOS | Android |
|---|---|---|
| Where | Settings › Devices (row, details sheet, context menu) | Settings › Paired devices (card overflow or bottom text button) |
| Confirm | Alert: "Forget “<name>”?" · consequence · Forget / Cancel; Cancel not default | AlertDialog: "Forget <name>?" · same consequence · Forget (error colour) / Cancel |
| After | Row disappears (system animation) | Row disappears + Snackbar, no Undo |
| Consequence text (same meaning) | "This <device> stops connecting to <name> and removes its settings. To use it again, pair both devices again. <name> keeps listing this <device> until you forget it there too." |

## 5. Permissions
Same pattern on both: start the feature → explain what it needs and what leaves the device → system
prompt → result state on the feature row. Denial disables only that feature.

## 6. Multi-device
- Lists show every connected peer first, then others (`ui/README.md`).
- Actions name the target ("Send to MacBook Air"); notifications and transfers name the source/target peer.
- With one device, the UI stays simple (no selection UI).

## 7. Consistency checklist for any flow on both platforms
1. Same states exist on both (state table).
2. Same words for the same thing.
3. Same consequence and recovery.
4. Each side tells the user what the other side will see.
5. Accessibility labels say the same thing.
