# Shared source register

Repository sources are authoritative for Bridgey facts. External sources apply only as far as they
fit Bridgey. "Stored" = what this repository contains.

## Repository (authoritative, internal)
| Source | Use | Status |
|---|---|---|
| `README.md` | Mission, feature status, principles | current |
| `ARCHITECTURE.md` (+ `core/*/README.md`, `features/*/README.md`, `ui/README.md`, `app/README.md`) | System contract; "Today" columns | current (target + today) |
| `docs/protocol.md` | Wire protocol, delivery classes, BLE | current |
| `SECURITY.md` | Security model and stated limitations | current |
| `docs/SECURITY_STATUS.md` | Finding register SV2-F1…F17, MD11-F1…F8 | current, uncommitted, **read-only** |
| `docs/QR_PAIRING_V1.md` | QR pairing draft rev 2 | SPECIFIED, uncommitted |
| `docs/md11/*.md` | Connectivity audit, identity/trust policy, roadmap decisions | 2026-10-13 snapshot |
| `docs/architecture.md` | Original design | **HISTORICAL** |
| `docs/security-testing.md`, `docs/testing-0.6.md`, `.github/workflows/*.yml` | Test gates | current |

## External (used in shared files)
| Title | Issuer | URL | Version/date | Licence / stored | Used for |
|---|---|---|---|---|---|
| Edge-to-edge | Google (Android Developers) | https://developer.android.com/develop/ui/views/layout/edge-to-edge | updated 2026-10-28 | Apache 2.0; summary only | PLATFORM §2 |
| Foreground service types | Google | https://developer.android.com/develop/background-work/services/fgs/service-types | updated 2026-10-28 | Apache 2.0; summary only | PLATFORM §2 |
| Optimize for Doze and App Standby | Google | https://developer.android.com/training/monitoring-device-state/doze-standby | updated 2026-10-22 | Apache 2.0; summary only | PLATFORM §2 |
| Request runtime permissions | Google | https://developer.android.com/training/permissions/requesting | updated 2026-10-28 | Apache 2.0; summary only | PLATFORM §2 |
| Human Interface Guidelines — Typography, The menu bar | Apple | https://developer.apple.com/design/human-interface-guidelines/typography | page change logs 2025-12-16 / 2025-06-09 | Apple copyright; URL + original summary only | PLATFORM §1 |
| Local-first software: You own your data, in spite of the cloud | Kleppmann, Wiggins, van Hardenberg, McGranaghan (Ink & Switch), Onward! 2019, DOI 10.1145/3359591.3359737 | https://www.inkandswitch.com/essay/local-first/ | April 2019 | no licence stated; URL + summary only | PRODUCT §4 context |

Android Developers licence verified 2026-11-01 at https://developer.android.com/license: documentation
and code under Apache 2.0 unless noted; other site content CC BY 2.5.
