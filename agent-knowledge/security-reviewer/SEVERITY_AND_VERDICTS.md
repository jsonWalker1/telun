# Security severity anchors and verdicts

Severity follows `../shared/QUALITY_STANDARD.md` §1, with these security anchors. Rate the
**impact if exploited**; put the difficulty in the Attacker field, not in the severity.

| Severity | Anchor |
|---|---|
| **Critical** | An attacker in model 1 or 2 (no prior access) obtains a session key, a trust pin, or impersonation **without user error**; or a forgotten/revoked device keeps access |
| **High** | Same outcome but needs a precondition the attacker can create (a timing window, the user accepting a plausible prompt, presence during first pairing); or loss of a stated property (identity hiding, forward secrecy, replay protection) for all users; or a fixed finding reopened |
| **Medium** | A deviation from a normative MUST/SHOULD of the cited standard with no attack found, so a security proof no longer transfers; or DoS of a core flow by a nearby attacker; or an unbound decision identifier where the spec claims binding |
| **Low** | Hardening; defence in depth; DoS of a secondary flow; an unbound identifier with no current second instance |
| **Info** | Documentation or citation errors with no design consequence |

Calibration rules:
- The same mechanism gets the same severity in a design review and in a code review; a design that
  is not implemented yet is not less severe, only easier to fix.
- Do not lower severity because "an attacker on the LAN can already cut TCP" unless the finding's only
  impact is denial of service.
- Experimental features (BLE, KVM, screen share): rate the impact as if enabled, and state that the
  feature is off by default.

## Verdicts (first line of the report)

| Verdict | Rule |
|---|---|
| **REJECT** | Any **Confirmed** Critical; or any Confirmed High in a design not yet implemented (fix the design first); or the change reopens a fixed finding |
| **APPROVE WITH CONDITIONS** | Confirmed High in implemented code with a clear fix, or any Medium. List each condition by finding ID, and say which conditions block implementation or merge |
| **APPROVE** | Only Low/Info, and every High-impact property you checked is listed under "looks correct" with its condition |

Always add "Needs human review" for new handshakes, key schedules or trust models, whatever the verdict.
