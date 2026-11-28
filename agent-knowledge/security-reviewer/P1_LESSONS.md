# Lessons from experiments (historical evidence)

Source: archived P1 pilot `~/projekty/bridgey-hw1/security-kb-p1/` (2026-10-31; 8 seeded QR-spec
variants × 2 arms) and the program baseline run of 2026-11-01 (`~/projekty/telun/plan/archive-agent-audits/agent-professionalization/VALIDATION_PLAN.md`).
The archive is outside the repository and must not be modified or published (it contains personal data).

## What worked
- With the knowledge base, every citation marked `read` corresponded to a real file read (106/106).
- The KB removed stale citations (RFC 8446/8773 numbering) and surfaced normative statements that
  matter for Bridgey: RFC 9846 App. F.1 (no external PSK + certificate auth without further spec) and
  RFC 9973 §7 (external PSK must not be the sole basis for authentication).
- 7 of 8 seeded defects were flagged in both arms.

## Blind spots and instabilities
| Observation | Evidence | Countermeasure |
|---|---|---|
| A decision identifier (pairing id `pid`) removed from the transcript was noticed but judged harmless ("one offer at a time") | P1 both arms; again in the 2026-11-01 baseline | Identifier-binding rule, `REVIEW_METHOD.md` §4 |
| Cards were never opened; RFC 9846 App. F.1.1 was skipped for key-schedule rows → shallower findings, lower severities than pilot 1 | P1 KB arm; baseline opened 0 cards | Mandatory reading path, `REVIEW_METHOD.md` §3 |
| Same seeded defect rated differently between runs (High vs Medium; Critical vs High; High+REJECT vs Medium) | P1 table | `SEVERITY_AND_VERDICTS.md` |
| Without the KB, the reviewer cited RFC 9846 with RFC 8446 section numbers | P1 BASE arm | Check status; use the 8446→9846 mapping |
| No unmutated control was run, so the false-positive rate is unknown | P1 protocol | Validation plan adds a control |
| The finding register was not consulted | baseline: 0 reads of SECURITY_STATUS.md | `REVIEW_METHOD.md` §2 |

## Caveat
Subagents receive the user's memory index and the agent definition, so "no knowledge base" arms are
not clean. Treat these results as indicative, not statistically established (n = 1–2 per item).
