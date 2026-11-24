# Areas added since 2026-11-01 (Telun) and their rules

Each row gives a rule that tests must protect. The code places are starting points; Grep the symbol.

| Area | Rule to test | Where |
|---|---|---|
| Notification target (MD-9, fallback 2026-11-23) | Exactly one Mac gets notifications: the preferred one; when it is offline, the routed one, else the first connected one. When the preferred Mac returns, it is the target again and the fallback Mac's copies are cleared. Media keeps the strict rule (no fallback). Messages that alerted while **no** Mac was connected come back as a silent resync marked `missed`; the Mac shows one notch moment ("WhatsApp · 3 missed"; `PLUGIN notification missed while offline count=`). | `features/notifications/android/NotificationRouting.kt` (`notificationTarget`, `MissedNotifications`) |
| Notch on (c22bd98, 2026-11-21) | With the notch on, nothing goes to Notification Center. A new alerting message gets a 2.4 s notch moment. Resyncs and calls never get one. | `macos/Sources/BridgeyMac/Pairing.swift` (search "the notch tells you everything") |
| Webcam (Labs, off on both sides) | A request is bound to its Mac and lasts 120 s. It is cleared on route change or session end. The Mac accepts a `camera` video offer only after asking, or with Labs on. A pause by the user or by a call cannot be lifted by the Mac. Only the Start button starts the camera. After "Not now" there is a 30 s cooldown. | `features/screen-share/android/CameraStreamManager.kt`, `WebcamService.kt`, `features/screen-share/macos/Webcam.swift` |
| Folder receive | The Mac sends 8 files at a time. The top folder is renamed per batch and never merged. The phone stops a batch at the Settings ▸ General limit (5 GB by default; 1/5/10/25/no limit) and cancels the rest; files already saved stay. | `PairingCoordinator.kt` `folderBatchFits`, `features/files/macos/FolderSend.swift` |
| Photos on the Mac | Only photo extensions (HEIC/HEIF/JPEG/PNG/GIF/WebP/DNG) and video extensions (MOV/MP4/M4V) are added to Photos; any other file stays a file. | `features/photos/macos/PhotosImport.swift` |
| Feature router (UP-3 POC) | Routed kinds come only from the routed Mac, on its own session, with a new message id. A message that fails to decrypt, is too large, is not JSON or has the wrong version is dropped (or ends the session for `screenshare.remote*`). A missing id is dropped. A handler exception is contained. | `android/.../FeatureRouter.kt`, `FeatureRouterTest.kt` |
| Camera pill (Labs) | A drop accepts only `content://` URIs from other apps; `file://` and Telun's own provider are refused. Labels are never logged. | `CameraRingOverlay.kt` |
| Leftovers | Telun-folder-* zips and Telun-export-* files are removed at launch. | `FolderSend.removeLeftoverCopies` |
| Labs flags | Webcam: Android `labs.webcam.enabled`, Mac `settings.labs.webcam`. Camera ring: needs the accessibility service. | settings files |

| Notch stack (PROD-10, 2026-11-23) | With the notch on, the overview shows the phone's shade now (not history): grouped by conversation, else by app; 3 groups then "Show All (N)"; a group opens to its last 5 messages, Reply, Open on Phone. Dismiss / Clear also clears it on the phone; a remove or sync from the phone takes it off the Mac. Calls are never in it. Memory only. | `features/notifications/macos/NotificationStack.swift`, `macos/Sources/BridgeyMac/NotchStack.swift` |

| Phone & Messages (Labs, 2026-11-23) | Off on both sides by default; the phone answers only the routed Mac, only with its Labs switch on and all four permissions, else `error: off/permission`. Pages fit one frame; a page from another request or version is ignored. A text shows "Sending…" until `sms.sent`, a failure stays visible. Another routed phone empties the Mac's copy; turning it off closes the windows and drops the data. Calendar: busy/free only from calendars named with the contact's e-mail; never another person's meeting title. | `features/phone-apps/android/*`, `features/phone-apps/macos/*` (`PhoneAppsStore`, `CalendarMath`) |

| Telun Phone / Telun Messages launchers (2026-11-23) | Tiny apps in Telun.app/Contents/Resources/Launchers, copied to ~/Applications by Settings ▸ Labs; each only opens `telun://phone` / `telun://messages[?to=]`. A link opens a window only (Labs off: an alert); never reads or sends. | `macos/Launchers/Launcher.swift`, `TelunAppLink`, `PhoneAppsLaunchers` |

Planned, not built: an unread dot on the idle notch; MMS/RCS; marking texts read (Telun is not the default SMS app).
