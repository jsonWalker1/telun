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
