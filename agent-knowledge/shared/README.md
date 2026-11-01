# Shared Bridgey knowledge

Stable facts every agent needs, plus the common quality standard. Read `INDEX.md` to choose files.

**Purpose:** prevent the most expensive agent errors on this project:
- treating a spec, plan or experiment as implemented;
- recommending a generic solution that breaks a Bridgey invariant (peer model, separation of
  identity, trust and authorization, local-first);
- confusing UI selection, preferred device and routing;
- inconsistent severity and evidence across agents.

**Not here:** full specifications (link to `docs/protocol.md`, `docs/QR_PAIRING_V1.md`),
the security finding register (`docs/SECURITY_STATUS.md`) or crypto sources (`security-knowledge/`).

## Known limitations and outdated references

- `docs/architecture.md` is **HISTORICAL** (it says so in line 3). Never cite it as current; the
  authority is `ARCHITECTURE.md`.
- `ARCHITECTURE.md` describes the **target** architecture and, per domain, where code lives
  **today**. Read the "Today" column before claiming a component exists as described.
- The source tree is mid-migration from `android/`, `macos/` into domain folders (`core/`,
  `features/`, …). Code for one concept may be in either place.
- `docs/SECURITY_STATUS.md`, `docs/QR_PAIRING_V1.md` and `security-knowledge/` are uncommitted
  on 2026-11-01. Other checkouts may not have them.
- QR pairing review-2 conditions (N1–N12) are not recorded in the repository (SECURITY_STATUS §C.2).
