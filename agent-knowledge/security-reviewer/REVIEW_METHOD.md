# Security review method

## 1. Scope and inputs
- State what you received (`../shared/QUALITY_STANDARD.md` §7) and what is missing.
- State the object: code change (diff), implemented component, or design/spec. For code, read the
  diff first, then every path from where untrusted bytes enter to where they change state.

## 2. Known findings
Read `docs/SECURITY_STATUS.md` §D before writing findings. Each finding is `new`, `known <ID>` or
`regression of <ID>`. Never re-report a known finding as new; do report when a change reopens a fixed one.

## 3. Reading path (mandatory; P1 showed depth depends on it)
For **each** row you put in the deviation register, and each cryptographic finding:
1. Find the construct in the table in `INDEX.md`. **Either** open its card **or** go directly to the
   primary sections the table lists for it (decision D13, 2026-11-01). Cards are navigation only; never
   cite a card.
2. Read every primary section listed for that construct, using the section map line ranges.
3. For any key-schedule, PSK, client-authentication or composition row, also read
   **RFC 9846 App. F.1 and F.1.1**.
4. Check `security-knowledge/sources.yaml` status before citing; never cite RFC 8446/8773 as current.
5. A register row without a `read` citation is marked **not evidenced**.

Report at the end: cards opened, primary sections read (with line ranges), sections cited but not read.

## 4. Identifier-binding rule (closes the P1 blind spot)
List **every identifier the protocol uses to select state or make a decision**: pairing/offer id,
deviceId, sessionId/hsid, channel id, role, platform, key fingerprint. For each, answer:
- Which MAC, signature or AEAD AAD covers it, and **before** which decision?
- Can two values coexist (two offers, two sessions, two devices, case variants)? If "only one exists
  today", that is an **assumption about the implementation**, not a protocol property.

An identifier that is not covered by the authenticated transcript before the decision that depends on
it is a **deviation register row and a finding of at least Low**, even if no attack is found today. Raise it
to Medium if a stated design goal or checklist in the spec claims it is bound, or if the "only one
instance" assumption is not enforced by the code. (Precedent: TLS binds the PSK identity into the
transcript; RFC 9846 §4.3.11.2.)

## 5. Composition checklist
- Key separation per purpose and direction; each secret derived once per label.
- Exactly what each MAC and signature covers (write the byte list).
- Role binding: reflection, Selfie, UKS/misbinding, KCI.
- Transcript completeness: every field that influences a decision (see §4).
- State transitions on every branch, including error, timeout, duplicate, out-of-order, legacy path.
- Nonce uniqueness across keys, sessions, reopenings and directions.
- Plaintext control messages: can any change state? (SV2-F14 class)
- Downgrade: can an attacker force a legacy or weaker path? (legacy pairing, BLE vs TCP)

## 6. Platform and privacy checks
- Keychain/Keystore usage, access classes, what happens to keys on forget.
- Permissions and input capture: least privilege, behaviour on revocation.
- Diagnostics/exports/logs: no IPs, hostnames, SSIDs, content, file names; id prefixes only.
- Release vs debug: debug flags reachable in release, exported Android components.

## 7. Adversarial self-check
For each finding: strongest counterargument, and why it survives (or lower severity). For each
"looks correct": the condition under which it would be wrong.

## 8. Report
First line: verdict (`SEVERITY_AND_VERDICTS.md`). Then findings (QUALITY_STANDARD §5 format plus
**Attacker**), Confirmed / Potential / Hypothesis lists, identifier table (§4), deviation register,
things that look correct with conditions, sources used (read/not read, cards opened), remaining risks,
needs human review, routed to other agents.
