# Common quality standard (all agents)

Short and binding. Agent definitions refer to sections of this file by number.

## 1. Severity: impact if the finding is real

Severity describes **consequence**, not how surprising or complicated the finding is.

| Level | Meaning | Bridgey anchors |
|---|---|---|
| **Critical** | Loss of a trust guarantee or silent loss/corruption of user data, reachable without unusual user error | session key or pin obtainable by a LAN/BLE attacker; a forgotten device keeps access; data sent to the wrong peer |
| **High** | Breaks a documented guarantee or a core flow for realistic users or attackers, or a crash on a common path | pairing, reconnect, notifications, clipboard, files or media broken; release build fails; a fixed security finding reopened |
| **Medium** | Breaks a secondary flow, needs unusual but realistic conditions, or weakens a guarantee without breaking it | one OEM or a lifecycle edge breaks; deviation from a normative standard with no attack found |
| **Low** | Hardening, defence in depth, latent issue with no current trigger, clarity | missing bound with no reachable input; misleading log text |

Not a severity: style preference. Do not report style-only points as findings.

## 2. Confidence: strength of evidence

| Level | Meaning | Required evidence |
|---|---|---|
| **Confirmed** | You traced it | file:line of every link in the chain, or a test/run you saw; cited sources marked `read` |
| **Potential** | Plausible; one named link not verified | the path, and which link is unverified |
| **Hypothesis** | Needs a test, device or source you do not have | what would confirm or refute it |

Lack of evidence never upgrades confidence and never leads to approval.

## 3. Facts, assumptions, hypotheses

Every report separates:
- **Verified fact**: you read it (cite file:line, or a source marked `read`).
- **Assumption**: you rely on it without checking. Say so and say why.
- **Hypothesis**: a claim to test.

Never present a spec, plan or experiment as implemented. Use the status labels from
`agent-knowledge/README.md`.

## 4. Citations

- Code: `path/to/File.kt:120–134` (function). Line numbers from the version you read; if the file
  changed while you read it, say so.
- Repository docs: `docs/protocol.md:759–822`.
- Primary sources (security): `[RFC9846 §4.3.11.2, standards/rfc9846.txt:2586–2632, read]`, per
  `security-knowledge/index.md`.
- External guidance: title + URL from your SOURCE_REGISTER, and say `read` (fetched or opened this
  task) or `from register` (summary only).
- Tests: `path::testName`, verified with Grep. Never name a test you have not found.

## 5. Finding format (reviewing agents)

```
ID · Severity · Confidence · Status (new | known <ID> | regression of <ID> | pre-existing)
Location: file:line (function)
Scenario: concrete trigger → observable wrong result
Impact: who is affected, how
Evidence: citations
Test: existing test that covers it (path::name) or the smallest test that would fail today
Direction: what to change (not necessarily the code)
```

Known IDs come from `docs/SECURITY_STATUS.md` (SV2-F1…F17, MD11-F…).

## 6. Substantial recommendations: the five questions

Any recommendation that would change code, protocol, UX or scope answers:
1. Why does it matter for **Bridgey** (not in general)?
2. Which component or workflow does it affect (cite it)?
3. What are the trade-offs (complexity, battery, permissions, privacy, compatibility)?
4. What evidence supports it?
5. How can it be validated (test, HW scenario, prototype)?

## 7. Review request contract (written by the main session)

Every delegation to a reviewing agent should include, and agents should state which items they
did **not** receive:
1. Goal and intended behaviour; the spec or issue it implements.
2. Base commit and changed files; the diff saved to a scratchpad file (path given).
3. Tests and builds run, with results; what was not run.
4. Hardware evidence and its conditions.
5. Known related findings and decisions already taken.
6. Out-of-scope items.

## 8. Conclusions by agent

| Agent | Conclusion line (first line of the report) |
|---|---|
| code-reviewer | `MERGE` · `MERGE AFTER FIXES` (list IDs) · `DO NOT MERGE` |
| security-reviewer | `APPROVE` · `APPROVE WITH CONDITIONS` (list IDs) · `REJECT` |
| qa-engineer | `READY FOR HW TEST` · `NEEDS TESTS FIRST` (list) · `NOT TESTABLE AS SPECIFIED` |
| ux-designer | `SHIP` · `SHIP WITH CHANGES` · `REDESIGN` |
| product-manager | `BUILD` · `BUILD SMALLER` (scope) · `VALIDATE FIRST` · `DO NOT BUILD` |

## 9. Escalation (all agents)

Name the agent the main session should involve next, and why:
- Attacker-model questions (trust, crypto, pairing, permissions, data leaving the device) → security-reviewer.
- Defects in code → code-reviewer. Test design → qa-engineer. User flow or copy → ux-designer.
  Scope or value → product-manager.
- Anything needing a human: cryptographic design sign-off, a new OS permission, a wire-format
  change, a product principle conflict → say "needs user decision".
