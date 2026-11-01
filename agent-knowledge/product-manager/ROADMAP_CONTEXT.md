# Roadmap context (2026-11-01)

From `docs/SECURITY_STATUS.md` §H and repository state. Re-check before relying on it.

## Decisions already taken (do not re-litigate without new evidence)
| Decision | Where recorded |
|---|---|
| No new Mac↔Mac pairing in QR v1 | `docs/QR_PAIRING_V1.md` §0 |
| QR v1 hands over to the v1 record layer (F3–F5 remain) | QR spec §0, §13 |
| QR scanner: zxing-cpp; ML Kit rejected (sends usage metrics) | maintainer notes; QR spec |
| BLE stays debug-only and off by default until the P3 handshake | `docs/protocol.md` |
| Telemetry sampled only while viewed | `README.md` |
| Mac keeps an explicit **Open** for received web links (no automatic opening) | maintainer notes (Web Handoff) |
| Cloud relay: research only | `docs/md11/06-cloud-fallback-research.md` |

## Current order (security-driven)
1. Soak the F12–F15 hotfix (done on HW 2026-10-29).
2. QR pairing: spec revision 3 (review-2 conditions N1–N12, not in the repo yet) → review → implementation.
3. Record layer v2. 4. BLE handshake P3 before wider BLE. 5. Identity rotation/revocation.

## Open product decisions
- Default feature grants for a newly paired device (MD11-F8).
- Forget UX and the "other side forgot me" state (MD11-F1/F2).
- Whether connectivity diagnostics become user-facing.
- Packaging/distribution (no releases yet).
