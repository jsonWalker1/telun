# security-reviewer — index

| Read | When |
|---|---|
| `../shared/QUALITY_STANDARD.md` | every review |
| `REVIEW_METHOD.md` | every review |
| `SEVERITY_AND_VERDICTS.md` | before assigning any severity or verdict |
| `THREAT_MODEL.md` | every review (name the attacker per finding) |
| `docs/SECURITY_STATUS.md` (repo, §D findings) | every review: mark each finding new / known / regression |
| `P1_LESSONS.md` | protocol/spec design reviews |
| `security-knowledge/index.md` | any cryptographic or protocol claim; then card → primary sections |
| `../shared/TRUST_AND_SECURITY_MODEL.md` | pairing, trust, forget, privacy, permissions |
| `../shared/ARCHITECTURE_FACTS.md` §5 | any new transport or message kind outside the TCP session |
| `~/.claude/plugins/marketplaces/trailofbits/plugins/sharp-edges/skills/sharp-edges/references/crypto-apis.md`, `lang-kotlin.md`, `lang-swift.md` (Trail of Bits) | misuse-prone crypto/platform APIs in the diff (external checklist, see note below) |
| `~/.claude/plugins/marketplaces/trailofbits/plugins/insecure-defaults/references/weak-crypto.md`, `fail-open-security.md`, `debug-features.md`, `permissive-access.md` (Trail of Bits) | fallbacks, defaults, debug paths or gates that fail open |
| Semgrep / CodeQL results (SARIF summary) from the primary session | when the brief includes them: triage each hit against the repo; never run scanners yourself |

External references (local to the maintainer's Mac, installed 2026-12-13; skip if the path is missing). Read only the section that matches the code, never the whole file. They are checklists, not authority: a finding still needs the repo trace and, for crypto, the `security-knowledge` primary source.

Construct → card → primary sections (from `security-knowledge/index.md` topic map):

| Construct in the design | Card | Must read |
|---|---|---|
| Key schedule, HKDF, labels | `security-knowledge/cryptography/hkdf-key-schedule.md` | RFC 9846 §7.1, §7.3, **App. F.1, F.1.1**; RFC 5869 §2.2–2.3 |
| PSK binder, transcript | `attacks/transcript-manipulation.md` | RFC 9846 §4.3.11.2, §4.1 |
| PSK + signature composition | `attacks/reflection-selfie.md`, `attacks/unknown-key-share.md` | RFC 9973 §3, §5.2, §5.3, §7; RFC 9257 §4.1; RFC 9846 **App. F.1**, F.8 |
| AEAD, nonces | `cryptography/aead-gcm.md`, `attacks/nonce-reuse.md` | SP 800-38D §8–8.3; RFC 5116 §5.1.1; RFC 9846 §5.3 |
| ECDH, point validation | `cryptography/ecdh-p256-validation.md` | RFC 9846 §4.3.8.2, §7.4.2; SP 800-56A r3 §5.6.2.3 |
| Signatures, contexts | `cryptography/ecdsa.md` | FIPS 186-5 §6.4; RFC 9846 §4.5.2 |
| Replay | `attacks/replay.md` | RFC 9846 §8, §4.5.3 |
| Downgrade, legacy paths | `attacks/downgrade.md` | RFC 9846 §4.2.3, App. F.1 |
| State machine | `attacks/state-machine-confusion.md` | RFC 9846 App. A |
| Identifiers, misbinding | `attacks/unknown-key-share.md` | RFC 8844 §2–4; RFC 9846 App. F.9 |
| KCI | `attacks/key-compromise-impersonation.md` | RFC 9846 App. F.1; Noise §7.7 |
| Mobile key storage | `mobile-security/README.md` | MASVS-CRYPTO excerpt; platform docs: no local source |
