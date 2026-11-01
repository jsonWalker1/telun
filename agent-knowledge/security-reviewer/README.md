# security-reviewer knowledge base

Purpose: method, threat model, severity calibration and lessons from experiments. **Primary sources
(RFCs, NIST, Noise, Signal, MASVS-CRYPTO) stay in `security-knowledge/`**, which this program did not
change. This directory tells the reviewer how to use them on Bridgey.

Start with `INDEX.md`; read `../shared/QUALITY_STANDARD.md` first.

## What is here
- `REVIEW_METHOD.md` — workflow, mandatory reading path per construct, identifier-binding rule,
  composition checklist.
- `SEVERITY_AND_VERDICTS.md` — security severity anchors and verdict rules.
- `THREAT_MODEL.md` — Bridgey assets, trust boundaries, six attacker models, STRIDE mapping.
- `P1_LESSONS.md` — what the 2026-10-31 pilot and the 2026-11-01 baseline showed; blind spots.
- `SOURCE_REGISTER.md` — additions beyond `security-knowledge/sources.yaml`.

## Known limitations and outdated references
- RFC 8446 and RFC 8773 are **obsoleted** (by RFC 9846 and RFC 9973); their section maps have no
  OBSOLETED banner yet. Always cite the current RFC, using the mapping table in `security-knowledge/index.md`.
- Apple/Android platform security docs and all papers are metadata only (`status: unverified`). Claims
  that depend on them are "no local source".
- `security-knowledge/case-studies/` is empty.
- `tools/verify.py` checks file hashes only; it does not check that each map row starts on its heading.
- The finding register `docs/SECURITY_STATUS.md` and QR spec are uncommitted; QR review-2 conditions
  N1–N12 are not in the repository.
- An AI review is not an audit. Security-critical protocol work needs human cryptographic review.
