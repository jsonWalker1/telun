# Security test cases (abuse paths to cover)

You design these as tests. You do not judge cryptography: that belongs to the security-reviewer and a
human crypto review. Attacker model: `../security-reviewer/THREAT_MODEL.md`. Read only the sections
the brief names.

| ID | Abuse case | Expected | Cheapest level |
|---|---|---|---|
| S-RT1 | A paired but not routed Mac sends a routed-only kind (`webcam.request`, `input.*`, `video.*`) | Dropped; no state change | unit (FeatureRouter fake session) |
| S-RT2 | The same message id is sent twice; a message carries another session's id | The second is dropped; the other session's message is dropped | unit |
| S-RT3 | A tampered ciphertext, a payload over the size limit, `version` ≠ 1 | Dropped (END_SESSION only for `screenshare.remote*`) | unit |
| S-WC1 | Mac A requests the webcam, the phone switches to Mac B, then the user taps Start | Refused with "no longer valid"; no camera | unit + HW |
| S-WC2 | The Mac sends `resume` after a pause by the user or by a call | Stays paused | unit |
| S-WC3 | An unsolicited `video.offer` with `source:"camera"` reaches a Mac with Labs off | Stopped; no window | unit (Mac) |
| S-EX1 | Another app starts a Telun activity or service by intent | Only components that are meant to be exported start (check the manifest `exported` flags; SMB POC = false) | manifest test + `adb shell am start` |
| S-FI1 | A drop or share of `file://`, or of Telun's own provider URI | Refused | unit |
| S-FI2 | A folder offer bigger than the limit; a hostile path (`../`, absolute, empty segment) | Stops at the limit; the path is refused by `FolderPaths.safe` | unit |
| S-FI3 | Photos import of `.svg`, `.psd`, `.tiff` or an extension that does not match the file | Not added to Photos | unit |
| S-PR1 | Logs and diagnostics export after notifications, files and the webcam | No message text, file name, sender or URI label | grep the logcat and the export |
| S-PA1 | A paired but not routed Mac sends `phone.request` / `sms.send`; the phone's Labs switch is off; a permission is revoked | Dropped (router) / `error: off` / `error: permission`; nothing read, no SMS | unit + HW |
| S-PA2 | `sms.send` to `*#06#`, a premium short code, a 2,001-char body, a repeated clientId | Refused / refused / refused / one SMS per message id (router replay check). Short codes of 3+ digits pass: note for the security review | unit |
| S-PA3 | `phone.page` from a non-routed phone, after a phone switch, oversized, version 2 | Ignored; the Mac's copy belongs to one phone and is emptied on a switch | unit (Mac) |
| S-PA4 | Logs after reading contacts and texts | Counts only (`PHONE_APPS answered what= items=`), never a number, name or body | grep logcat |
| S-FG1 | Forget during a transfer, a webcam stream or a queued outbox file | All stopped; the outbox is cleared; nothing goes to the forgotten Mac | unit + HW |

A new message kind, permission, exported component or data that leaves the device needs a matching
S-row. Say so when the brief adds one and there is none.
