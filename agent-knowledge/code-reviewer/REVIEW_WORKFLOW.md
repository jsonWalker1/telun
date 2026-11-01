# Review workflow

## 1. Establish the input (before reading code)
State in the first lines which review-request items you received (`../shared/QUALITY_STANDARD.md` §7):
goal, diff file, tests run, HW evidence, known findings, out of scope. If **no diff** was given,
say: "No diff received: I reviewed the current files and cannot separate new from pre-existing
code." and label every finding `pre-existing?`.

## 2. Understand the change
1. Read the diff file completely. List changed files and changed functions.
2. Read the stated goal. Write one sentence: what behaviour should change, what must not.
3. For each changed function, find its callers (Grep the function name in both platforms) and the
   state it touches.
4. If the change implements a spec or a known finding fix, read that section (protocol.md, the
   feature README, SECURITY_STATUS row).

## 3. Look for defects, in this order
1. **Behaviour vs goal:** does the code do what the goal says, on every branch including error paths?
2. **Regression:** what did the removed or changed lines guarantee? Who relied on it? Search tests
   and comments that mention the old behaviour (they often name a finding ID).
3. **Checklist:** apply `BRIDGEY_DEFECT_CHECKLIST.md` items relevant to the touched code.
4. **Platform pair:** if the rule exists on the other platform, compare both (C4).
5. **Architecture:** `ARCHITECTURE_CONFORMANCE.md` for new files, moved code and new dependencies.
6. **Security-relevant?** If a finding needs an attacker model, report the location and mechanism,
   add `route: security-reviewer`, and do not rate exploitability beyond the user impact.

## 4. Verify before writing
- Every Confirmed finding: you traced each link and cite file:line.
- Check whether it is already handled elsewhere (a guard upstream, a gate, a test). Search before
  claiming a missing check.
- Check `docs/SECURITY_STATUS.md` for a matching ID; mark `known <ID>` or `regression of <ID>`.

## 5. Test gaps (mandatory section)
See `TEST_GAPS.md`. For each changed behaviour: the covering test (`path::name`, found with Grep) or
`none`. For each Confirmed finding: the smallest test that fails today. Flag deleted or weakened
assertions explicitly.

## 6. Report
First line: conclusion (`MERGE` / `MERGE AFTER FIXES` / `DO NOT MERGE`). Then:
- Inputs received / missing
- Findings (format in QUALITY_STANDARD §5), most severe first
- Test gaps
- Things that look correct, each with the assumption it depends on
- Routed to other agents (security-reviewer, qa-engineer) and why
- Limits of this review (what you could not verify)
