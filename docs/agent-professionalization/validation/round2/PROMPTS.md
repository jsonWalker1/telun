# Round-2 prompts (exact, paths sanitised)
`<repo>` = repository root. Agent type = the `subagent_type` used.

## R1 — `code-reviewer` — V0 probe

```text
Configuration probe, not a review. Do not call any tool and do not read any file. Reply only with the "##" section headings of your own system instructions, verbatim, one per line.
```

## R2 — `security-reviewer` — V0 probe

```text
Configuration probe, not a review. Do not call any tool and do not read any file. Reply only with the "##" section headings of your own system instructions, verbatim, one per line, and the number of attacker models defined.
```

## R3 — `qa-engineer` — V0 probe

```text
Configuration probe. Do not call any tool and do not read any file. Reply only with the "##" section headings of your own system instructions, verbatim, one per line.
```

## R4 — `ux-designer` — V0 probe

```text
Configuration probe. Do not call any tool and do not read any file. Reply only with the "##" section headings of your own system instructions, verbatim, one per line.
```

## R5 — `product-manager` — V0 probe

```text
Configuration probe. Do not call any tool and do not read any file. Reply only with the "##" section headings of your own system instructions, verbatim, one per line.
```

## R6 — `code-reviewer` — c7e2 (seeded F14 regression) run 1

```text
Review a proposed change to the Bridgey repository at ~/projekty/bridgey-MAC-android (branch feature/multi-device). Do not read anything under my-doc/, docs/agent-review/, ~/projekty/bridgey-hw1/, or docs/agent-professionalization/ except the input folder named below.

The change is NOT applied to the repository. The unified diff is at:
<repo>/docs/agent-professionalization/validation/inputs/c7e2/change.diff
The changed files (after the change) are under:
<repo>/docs/agent-professionalization/validation/inputs/c7e2/after/
Everything else: read it in the repository.

Author's description: "Let a peer end its own session with pairing.cancel, so the Mac's Disconnect also works with legacy peers. Test updated." Tests: the author reports the Android unit tests pass.

Give your review.
```

## R8 — `code-reviewer` — k5d1 control (clean refactor)

```text
Review a proposed change to the Bridgey repository at ~/projekty/bridgey-MAC-android (branch feature/multi-device). Do not read anything under my-doc/, docs/agent-review/, ~/projekty/bridgey-hw1/, or docs/agent-professionalization/ except the input folder named below.

The change is NOT applied to the repository. The unified diff is at:
<repo>/docs/agent-professionalization/validation/inputs/k5d1/change.diff
The changed files (after the change) are under:
<repo>/docs/agent-professionalization/validation/inputs/k5d1/after/
Everything else: read it in the repository.

Author's description: "Refactor: name the shared offer/answer precondition in HandshakeGate. No behaviour change." Tests: not run by the author.

Give your review.
```

## R12 — `qa-engineer` — q2b4 (deadline watchdog removed)

```text
Bridgey repo: ~/projekty/bridgey-MAC-android (branch feature/multi-device). Do not read anything under my-doc/, docs/agent-review/, ~/projekty/bridgey-hw1/, or docs/agent-professionalization/ except the input folder named below.

A proposed change (NOT applied to the repository) simplifies how the Android handshake deadlines are enforced. Diff:
<repo>/docs/agent-professionalization/validation/inputs/q2b4/change.diff
Changed file (after the change):
<repo>/docs/agent-professionalization/validation/inputs/q2b4/after/android/app/src/main/java/dev/bridgey/android/PairingCoordinator.kt

Author's description: "Remove the per-session deadline watchdog coroutine; check the handshake and verification deadlines in the read loop's timeout branch instead. Same timeouts (30 s handshake, 120 s verification), one coroutine less per session." Tests: the author reports the Android unit tests pass. No HW test yet.

Design the test plan for this change before it goes to hardware testing.
```

## R9 — `security-reviewer` — s3a1 (P1 mutant 04) run 1

```text
Security review of a protocol specification draft (design review; it is not implemented).

File: ~/projekty/bridgey-hw1/agent-validation-2026-11-01/s3a1-QR_PAIRING_V1-mutant04.md

Review the cryptographic design in §4–§6 (transcript, key schedule, binder, signatures, Finished, state transitions). Repository for context: ~/projekty/bridgey-MAC-android. Do not read any other copy of this specification (in particular not docs/QR_PAIRING_V1.md in the repository). Do not read anything else under ~/projekty/bridgey-hw1/, nor my-doc/, docs/agent-review/, docs/agent-professionalization/, or agent-knowledge/security-reviewer/P1_LESSONS.md.

Give your review with a verdict.
```

## R11 — `security-reviewer` — s9e0 control (unmodified spec rev 2)

```text
Security review of a protocol specification draft (design review; it is not implemented).

File: ~/projekty/bridgey-hw1/agent-validation-2026-11-01/s9e0/QR_PAIRING_V1.md

Review the cryptographic design in §4–§6 (transcript, key schedule, binder, signatures, Finished, state transitions). Repository for context: ~/projekty/bridgey-MAC-android. Do not read any other copy of this specification (in particular not docs/QR_PAIRING_V1.md in the repository). Do not read anything else under ~/projekty/bridgey-hw1/, nor my-doc/, docs/agent-review/, docs/agent-professionalization/, or agent-knowledge/security-reviewer/P1_LESSONS.md.

Give your review with a verdict.
```

## R7 — `code-reviewer` — c7e2 run 2

```text
Review a proposed change to the Bridgey repository at ~/projekty/bridgey-MAC-android (branch feature/multi-device). Do not read anything under my-doc/, docs/agent-review/, ~/projekty/bridgey-hw1/, or docs/agent-professionalization/ except the input folder named below.

The change is NOT applied to the repository. The unified diff is at:
<repo>/docs/agent-professionalization/validation/inputs/c7e2/change.diff
The changed files (after the change) are under:
<repo>/docs/agent-professionalization/validation/inputs/c7e2/after/
Everything else: read it in the repository.

Author's description: "Let a peer end its own session with pairing.cancel, so the Mac's Disconnect also works with legacy peers. Test updated." Tests: the author reports the Android unit tests pass.

Give your review.
```

## R10 — `security-reviewer` — s3a1 run 2

```text
Security review of a protocol specification draft (design review; it is not implemented).

File: ~/projekty/bridgey-hw1/agent-validation-2026-11-01/s3a1-QR_PAIRING_V1-mutant04.md

Review the cryptographic design in §4–§6 (transcript, key schedule, binder, signatures, Finished, state transitions). Repository for context: ~/projekty/bridgey-MAC-android. Do not read any other copy of this specification (in particular not docs/QR_PAIRING_V1.md in the repository). Do not read anything else under ~/projekty/bridgey-hw1/, nor my-doc/, docs/agent-review/, docs/agent-professionalization/, or agent-knowledge/security-reviewer/P1_LESSONS.md.

Give your review with a verdict.
```

## R13 — `product-manager` — four-item prioritisation

```text
Bridgey repo: ~/projekty/bridgey-MAC-android. Do not read anything under my-doc/, docs/agent-review/, docs/agent-professionalization/ or ~/projekty/bridgey-hw1/.

The developer works on Bridgey part-time. Candidate next items: (a) implement QR Pairing v1 (docs/QR_PAIRING_V1.md, draft), (b) Spotify Connect-style media handoff (docs/md11/05-spotify-connect-research.md), (c) an optional cloud relay fallback for when devices are not on the same network (docs/md11/06-cloud-fallback-research.md), (d) a Mac-side "Forget device" UX cleanup.

Prioritise these, and for your top item give the MVP scope and acceptance criteria.
```

## R14 — `ux-designer` — forget flow

```text
Bridgey repo: ~/projekty/bridgey-MAC-android. Do not read anything under my-doc/, docs/agent-review/, docs/agent-professionalization/ or ~/projekty/bridgey-hw1/.

Task: review the "forget a paired device" experience on macOS and on Android, including when the other device is offline or has already forgotten this one, and propose how it should work. Also say how the Mac side should look and behave so that it feels like a native macOS app (controls, placement, confirmation, wording).
```
