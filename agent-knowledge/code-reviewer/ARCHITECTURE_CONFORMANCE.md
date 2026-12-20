# Architecture conformance rules

Checkable rules from `ARCHITECTURE.md` and `ui/README.md`. Report violations as findings with
category `architecture`. Trade-off decisions belong to the technical lead; you report conformance.

| ID | Rule | How to check |
|---|---|---|
| A1 | Dependencies point down: UI → App → Features → Core → Platform | New imports/calls from Core into a feature, from Core into UI, from platform into features |
| A2 | Core never knows feature names or payloads | Core files mentioning notifications, clipboard, media, KVM, WhatsApp, … |
| A3 | UI never talks to sessions, transport or messaging | UI code calling `send(...)`, session objects, sockets directly |
| A4 | Feature actions target a `deviceId` via `DeviceList.target(selected, eligible)`, never the routed device | Uses of `activePeer`/`activeSession` in new feature code |
| A5 | Capability ≠ authorization; Mode only restricts; Context never widens | Code granting a feature because the peer advertises it; Mode/Context enabling something |
| A6 | Availability is derived, never stored | New stored "available" booleans |
| A7 | Peer State keyed by `deviceId`, invalidated on Lifecycle events | Feature state not keyed by device; not cleared on session end/forget |
| A8 | New code goes where the "Where new code belongs" table says | New feature code added to `android/app/...` or `Pairing.swift` instead of `features/<x>/` (Low unless it adds coupling) |
| A9 | Wire format changes need an approved protocol change (`protocol/` first, `docs/protocol.md`) | New message kinds or fields without a protocol doc change → "needs user decision" |
| A10 | Only allowlisted kinds leave the TCP session | Any new BLE/smallControl use without a feature requirement (route to security-reviewer) |
| A11 | Experiments never in production builds | Imports from `experiments/` into main source sets |
| A12 | **One file, one responsibility.** A file does what its name and its folder say, and nothing else: notifications are not mixed with file transfer, UI with transport, trust with discovery, a feature with Core. | For each changed or added file: (1) say its responsibility in one sentence without "and"; (2) does the name say it? (3) does the folder (`core/<domain>`, `features/<x>`, `platform/<adapter>`, `ui/<part>`) match? (4) do the added lines belong to that sentence? |
| A13 | A change does not make a file less coherent: no new type, handler or `case` from another responsibility in an existing file, and no growth of the known oversized files (`Pairing.swift`, `PairingCoordinator.kt`, `MainActivity.kt`, `BridgeyApp.swift`, `DeviceCore.*`) with code that has a home | Added lines in those files that belong to a feature or core folder; a file that gained a second reason to change; a name that no longer fits the content (rename or split, never a comment) |
