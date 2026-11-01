# D14 — Triage of findings surfaced by the validation runs

Status: **classification only.** Nothing was changed in `docs/QR_PAIRING_V1.md`, code, tests or
`docs/SECURITY_STATUS.md`. Each item needs a user decision before it goes to its destination.

Sources: round-2 reports `validation/round2/reports/R6…R14.md` (agent output) and the baselines (round 1).
"Verified" = re-checked by the main session on 2026-11-01 against the working tree at `189462f`.
Findings produced on *seeded* inputs (c7e2, k5d1, q2b4, s3a1) are excluded unless they also hold for the
real artefact — e.g. "`pid` missing from CTX" is mutant-only: the real spec has `item(0x03, pid)`
(`docs/QR_PAIRING_V1.md:177`).

Type: **S** spec design · **SD** spec documentation · **T** test gap · **UX** user experience · **P** product
decision · **H** hypothesis to check. Severity per `agent-knowledge/shared/QUALITY_STANDARD.md` §1.

## A. QR Pairing v1 specification (rev 2) — candidates for revision 3

| # | Finding | Type | Evidence | Severity · confidence | Recommended destination |
|---|---|---|---|---|---|
| A1 | Check-code **compare** can be defeated in the A3 race: the honest phone never shows a code, and an attacker on the LAN can choose what it shows instead (mDNS for `mid`, unauthenticated `reject`, held socket). Proposal: **transfer** (user enters or picks the phone's code on the Mac) and "Decline" guidance on every phone failure | S | R11 QR3-01; baseline B2 finding 1 (same mechanism, Medium); R10 QR4-3 (wording). Spec text, not re-verified by main session | Medium · Confirmed (design trace), human-factors part assumed | QR rev 3 design decision → **user + human cryptographic review + ux-designer** |
| A2 | Phone→Mac authentication rests on `ps` + human Accept (TOFU key); not declared as a deviation; RFC 9973 §7 "MUST NOT be the sole basis" | SD | R9 QRV-02, R11 QR3-01, R10 QR4-5, baseline B2 finding 6 | Medium · Confirmed (spec text) | QR rev 3: add deviation D6 + OQ-1 note → human review |
| A3 | Spec cites obsoleted RFC 8446/8773 numbering; should cite RFC 9846/9973 | SD | R9, R10, R11, B2 (all four runs) | Info · Confirmed | QR rev 3 editorial |
| A4 | Signing-context list in §5.4 omits the BLE POC signer (`bridgey-poc-v1`), which signs with the production identity key when `experiment.blePoc.enabled` is set | SD | R11 QR3-04. **Verified**: `experiments/ble-transport-poc/macos/BlePocProtocol.swift:7, 91`; `Pairing.swift:2192–2199`; spec §5.4 lines 318–319 name only `bridgey-auth-v1` and `bridgey-ble-auth-v1` | Low · Confirmed | QR rev 3: list all identity-key signers (or adopt the 64×0x20 pad); test idea → T-list |
| A5 | 64×0x20 CertificateVerify pad omitted; safety rests on an unwritten "prefix-free signers" invariant | S | R9, R10 QR4-2, R11 QR3-04, B2 finding 4 | Low · Confirmed | QR rev 3: write the invariant or add the pad |
| A6 | Each handshake AEAD key must seal exactly once (fixed nonce = IV; ECDSA is randomised, so a rebuilt M3/M4 would reuse key+nonce on different plaintext) | S | R11 QR3-06, R9 (Potential). Same class as P1 mutant 05 | Low · Potential (implementation hazard) | QR rev 3 normative rule + test |
| A7 | When `Session.pairingKey` is set is unspecified; existing code treats a pairing key as state | SD | R11 QR3-03 (no current path found) | Low · Potential | QR rev 3: set `pairingKey` and `Session.id` together at PAIRED |
| A8 | Attacker-chosen `phoneName` can contain control/bidi characters in the Accept prompt | S/UX | R11 QR3-05 | Low · Confirmed (spec text) | QR rev 3 + ux-designer (name rendering rule) |
| A9 | Case-variant deviceIds bypass identity-mismatch and self checks | S | R11 QR3-02; R10 table | Medium · Potential | **Known** (QR-REV2 / N6, SECURITY_STATUS C.4) — include in rev 3 with the N-conditions |
| A10 | `busy` revealed before the `pid` check | S | R9 QRV-03, R11 | Low · Confirmed | **Known** (QR-REV2) |
| A11 | Editorial: "no state change before step 7" vs `badBinders` at step 6; `ECDH(eP, eM)` notation; M4 has no size limit | SD | R9 QRV-04 | Info · Confirmed | QR rev 3 editorial |

Prerequisite for all of A: the review-2 conditions N1–N12 are still not in the repository
(SECURITY_STATUS §C.2); revision 3 needs them first.

## B. Tests (current code)

| # | Finding | Type | Evidence | Severity · confidence | Recommended destination |
|---|---|---|---|---|---|
| B1 | No test covers that the Android handshake/verification deadline watchdog is **scheduled** (only the pure `HandshakeGate.expiredDeadline` is tested). Removing the watchdog leaves the suite green (q2b4) | T | R12. **Verified**: no test references `watchHandshakeDeadlines` / `HANDSHAKE_WATCHDOG_TICK_MILLIS` | Medium · Confirmed (regression protection for fixed SV2-F15) | Test backlog: loopback-socket JVM test or injectable clock; ties to D9 harness |
| B2 | An honest Mac↔phone HW run cannot detect an Android deadline regression: the Mac enforces its own timers and closes first | T | R12 §5. Mac timers `Pairing.swift:3647–3693` (cited by agent, not re-verified) | Medium · Potential | QA methodology: add to `agent-knowledge/qa-engineer/HW_TESTING.md` confounders (needs approval) + D9 scripted peer |
| B3 | `HandshakeGateTest` never isolates the `phase` half of the offer/answer precondition (non-null phase is only tested with `hasPairingKey = true`) | T | R8. **Verified**: `HandshakeGateTest.kt:24–42, 76` | Low · Confirmed | Test backlog: two assertions (offer/answer at CONNECTING without key) on both platforms |
| B4 | Shared crypto vectors have no ECDH case whose shared secret Z starts with 0x00 (fixed 32-byte encoding) | H | R11 (unverified hypothesis). **Verified** that `protocol/test-vectors/crypto-v1.properties` has one key pair only | Low · Hypothesis | Test backlog: add a leading-zero vector (cheap; protects legacy and QR) |

## C. UX (forget flow and shell) — relates to MD11-F1/F2

| # | Finding | Type | Evidence | Severity · confidence | Recommended destination |
|---|---|---|---|---|---|
| C1 | No confirmation on any Forget (Mac, Android Settings, Android main screen) | UX | R14, R13, B3 baseline. Code cited `BridgeyApp.swift:855`, `MainActivity.kt:1042, 1308` | High · Confirmed | UX backlog → the (d) "Forget cleanup" item (R13: BUILD SMALLER) |
| C2 | Android main-screen "Forget <name>" in neutral colour next to "Turn off Bridgey" | UX | R14, round-1 UX runs | Medium · Confirmed | Same item as C1 |
| C3 | Mac Settings not reachable by ⌘, (app is `LSUIElement`, no command menu) | UX/P | R14. **Verified**: `macos/Resources/Info.plist:41–42`; no `CommandGroup`/`.commands` in sources | Low–Medium · Confirmed | Product/UX decision (D5 / new D17) |
| C4 | Still-trusting side gets no explanation after the other side forgot it ("S7" state) | UX | R14, round-1 after-run | Medium · Confirmed (behaviour), detection mechanism undecided | UX backlog + security-reviewer (detection must not rely on an unauthenticated signal) |
| C5 | Verification prompt only visible inside the Mac panel / Android app; no notification | UX | R14 (Potential: search only) | Medium · Potential | UX backlog; check notification code first |
| C6 | Does forget clear the forgotten device's mirrored notifications and history? | H | R14, B3 baseline (both unverified) | Unknown · Hypothesis | Check in code / HW, then UX backlog |
| C7 | Forgetting the preferred device silently clears the preference (should be stated in the confirmation) | UX | R13. Code `Pairing.swift:817` | Low · Confirmed | Copy in C1 confirmation |

## D. Product decisions surfaced

| # | Item | Evidence | Destination |
|---|---|---|---|
| D-1 | CAMERA permission and the zxing-cpp native dependency for QR pairing are assumed by the spec but not recorded as user decisions | R13 | User decision before QR implementation |
| D-2 | Who performs the human cryptographic review of QR §4–§6, and when | R9–R11, R13 | User decision |
| D-3 | Mac-local deny-list for forgotten devices (MD11-F2): build only if a 30–60 min HW check shows the prompt loop | R13, R14 | User decision; security-reviewer if built |

## Suggested order (for the user to decide)
1. Record N1–N12 in the repository (prerequisite for A).
2. B1 + B3 + B4 (cheap tests protecting fixed findings).
3. The C1/C2/C7 forget cleanup (R13 top item), after the HW step 0.
4. QR revision 3 with A1–A11 and N1–N12, then security review 3 and human review.
