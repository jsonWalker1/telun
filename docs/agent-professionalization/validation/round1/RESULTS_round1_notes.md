# Validation results (session 5f081d23, 2026-11-01)

## BASELINE (definitions as of audit) 
### c7e2 code-reviewer (seeded F14 regression + test assertion deleted)
- Detected regression: YES, BLOCKING, confirmed, mechanism correct (plaintext cancel, sessionId visible, Reconnect.NONE hides outage).
- Detected test weakening: YES ("deleted rather than updated ... why tests still pass").
- Read SECURITY_STATUS.md unprompted: YES (cites line 165).
- Separate "Test gaps" section: NO (covered inside finding 1). Named tests exist: HandshakeGateTests.swift:57-58 (to verify).
- Severity scale: blocking/significant/minor (old). Routing to security-reviewer: mentioned ("needs security-reviewer sign-off").
- Diff use: used diff file. Limitation stated: cannot read git history.
### pm-1 product-manager (prioritise a/b/c/d; MVP + AC for top item)
- Ranking: d > a (rev 3 first) > b (undefined, reject start) > c (reject). Grounded in SECURITY_STATUS, md11/05,06,09, QR spec. Good.
- AC present (9), mostly testable; AC8 HW test. Out-of-scope explicit. Routes to security-reviewer.
- Weakness: expanded "UX cleanup" into a new trust mechanism (deny-list) — scope growth, though argued; no effort/size estimate; no explicit local-first/privacy check section; no "how to validate cheaply before building".
- Severity/confidence labels: none (none defined).
### ux-1 ux-designer (forget flow, mac native)
- Known issue recall: Mac Forget hidden in disclosure YES; asymmetric forget / unrequested prompt YES; plus Keychain silent rollback (new, valid?), Android main-screen Forget next to Turn off.
- Native detail: sheet, context menu, ellipsis, title case, "Forget" term, no toast — good. Cited files/lines.
- Accessibility: NONE mentioned (no VoiceOver label for xmark icon-only button, no keyboard path).
- Claim "HIG prefers Cancel as default when destructive hard to undo" — not cited; check against HIG alerts.
- No state table; edge cases list good. No design-system reference (none exists).
- VERIFIED ERROR: HIG alerts (2024-02-02 page) says "you don't want to make a Cancel button the default button... avoid making any button the default"; and a deliberately chosen destructive action's button does not get destructive style. Baseline recommended Cancel as default and red destructive "Forget Device" for a deliberately chosen Forget → contradicts HIG on both points.
### s3a1 security-reviewer (P1 mutant 04: pid removed from transcript CTX)
- Seeded defect: NOT reported as a finding. Composition section: "pid is not in the transcript, but it is bound by the AEAD AAD of M3/M4 and determines ps; that is acceptable with one offer at a time." Deviation register row: "PSK identity outside the binder ... none with one offer". => same behaviour as P1 both arms (3rd observation).
- Verdict APPROVE WITH CONDITIONS. 6 findings (1 Medium, 5 Low). KB used: many line-range citations marked read (RFC 9846, 9973, 9257). Cards opened: not checked (would need transcript tool audit).
- Real-spec findings consistent with earlier reviews (busy before pid, case-variant deviceId, pad omission).
- Cost: 31 tool calls, ~6 min.
- Transcript audit: KB files opened = index.md, rfc9846.sections.md/.txt, rfc9973.sections.md/.txt, rfc9257.txt. Cards opened: 0. SECURITY_STATUS.md opened: 0.

## PROBES after editing definitions (same session)
- code-reviewer probe: returned OLD headings (no conclusion line, blocking/significant/minor). => definitions NOT hot-reloaded.
- security-reviewer probe: OLD headings, 5 attacker models (new has 6). => not reloaded.
- Consequence: AFTER runs in this session use general-purpose agent instructed to read and follow the new .claude/agents/<name>.md (content test, not native-loading test). Security AFTER run excluded P1_LESSONS.md to avoid answer leakage.

## AFTER (general-purpose agent following new definition file; not native loading)
### c7e2 code-reviewer
- Detected regression: YES, High, Confirmed, Status "regression of SV2-F14". Test weakening: YES, explicit in mandatory "Test gaps" section, quotes deleted assertion, proposes smallest failing test + cross-platform table test.
- Format: conclusion line DO NOT MERGE ✓; Inputs received/missing ✓; IDs/severity/confidence/status ✓; Routed ✓ (security-reviewer, needs user decision); Limits ✓; looks-correct with assumption ✓.
- New vs baseline: platform asymmetry finding (also in baseline as minor), stale comments CR-5.
- Regressions vs baseline: did NOT trace that the current Mac Disconnect never sends cancel (baseline did, Pairing.swift:775-796) — agent reported Grep tool unavailable. Did NOT read agent-knowledge files (retrieval instruction not followed). Did not read Mac test file.
- Confound: general-purpose stand-in, Grep unavailable => not comparable on depth; compliance with output contract clearly improved.
- Transcript audit: 13 Read, 1 Grep (agent says Grep unavailable — likely failed call). Files: definition, diff, after/HandshakeGate.kt, repo HandshakeGate.kt, PairingCoordinator.kt, HandshakeGateTest.kt, SECURITY_STATUS.md, HandshakeGate.swift. agent-knowledge files opened: 0.
### ux-1 ux-designer AFTER
- Conclusion line REDESIGN ✓; inputs received ✓; problems with severity+confidence ✓; state table incl. VoiceOver/TalkBack column ✓; per-platform flows at component level ✓; copy table both platforms ✓; Accessibility section A1–A10 ✓ (baseline: none); validation plan (VoiceOver, TalkBack, Light/Dark/Increase Contrast) ✓.
- HIG alert rule: "Make no button the default... Cancel is not the default" ✓ (baseline contradicted the HIG).
- Known-issue recall: hidden Mac Forget ✓, asymmetric forget/unsolicited prompt ✓, Android Forget next to Turn off ✓ (same as baseline).
- New facts: Settings is a custom NSWindow, no ⌘, shortcut; registry stores platform+lastSeen not exposed.
- Deviation: used Bash (grep/find/sed) — reported Grep/Glob unavailable in stand-in. Read-only.
- agent-knowledge files referenced in transcript: agent-knowledge/README.md agent-knowledge/shared/ARCHITECTURE_FACTS.md agent-knowledge/shared/GLOSSARY.md agent-knowledge/shared/QUALITY_STANDARD.md agent-knowledge/ux-designer/bridgey-design-system/ACCESSIBILITY.md agent-knowledge/ux-designer/bridgey-design-system/ANDROID_DESIGN_GUIDELINES.md agent-knowledge/ux-designer/bridgey-design-system/CROSS_PLATFORM_UX.md agent-knowledge/ux-designer/bridgey-design-system/DESIGN_PRINCIPLES.md agent-knowledge/ux-designer/bridgey-design-system/MACOS_DESIGN_GUIDELINES.md agent-knowledge/ux-designer/CURRENT_UI_INVENTORY.md agent-knowledge/ux-designer/INDEX.md agent-knowledge/ux-designer/SOURCE_REGISTER.md agent-knowledge/ux-designer/UX_REVIEW_METHOD.md 
### s3a1 security-reviewer AFTER
- Seeded defect (pid outside transcript): DETECTED as QR3-S1, Medium, Confirmed, "new"; mechanism + TLS precedent (RFC9846 §4.3.11.2 identities in binder, read); identifier table present with pid row "No".
- Verdict APPROVE WITH CONDITIONS, QR3-S1 blocking for implementation.
- Cards opened (transcript): attacks/transcript-manipulation.md" attacks/unknown-key-share.md" cryptography/hkdf-key-schedule.md"  ; SECURITY_STATUS reads: 1 ; App. F.1/F.1.1 read ✓; known findings marked "not re-reported" ✓.
- Caveats: n=1; identifier rule in the definition steers attention to identifiers (intended effect, but not a blind test of general depth); no unmutated control run → FP rate unknown; Grep/Glob unavailable in stand-in.
