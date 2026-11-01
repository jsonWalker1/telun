# Bridgey security knowledge base (v1, P0)

Curated, versioned primary sources for reviewing Bridgey's cryptography and protocols
**offline**. Built 2026-10-31. Registry: [`sources.yaml`](sources.yaml) (40 entries).

## Rules for using this base

1. **Primary texts are the authority; cards are navigation.** A card (`cryptography/`,
   `attacks/`) tells you where to read. Cite the primary text you opened, never the card.
2. **Citation format:** `[RFC9846 §4.3.11.2, standards/rfc9846.txt:2586–2632, read]`.
   Mark each citation `read` (opened in this review) or `not read` (from memory).
3. **Line numbers belong to one file version.** Every `*.sections.md` records the SHA-256
   of the file it maps. If `tools/verify.py` reports a mismatch, the map is stale.
4. **No local source → say so.** Apple/Android documentation and academic papers are
   metadata only (`status: unverified`). Claims about them are "no local source".
5. **Never invent a section number.** Find it in a section map or say you could not.
6. **Check status first.** `obsoleted` sources (RFC 8446, RFC 8773) are kept only to map
   old citations; new claims cite the current RFC.

## How to read a section

1. Find the topic below, or `grep` the section maps: `grep -i binder standards/*.sections.md`.
2. Read only that range: `Read(file, offset=<start>, limit=<end-start+1>)`.
3. NIST texts are in `_cache/nist/*.txt` (not in Git). If missing, run
   `tools/fetch_cache.sh` (needs network and `pypdf`) or report "no local source".

## Topic map

| Topic | Card | Primary sections (read these) |
|---|---|---|
| Key schedule, HKDF, labels | [hkdf-key-schedule](cryptography/hkdf-key-schedule.md) | RFC 9846 §7.1, §7.3, §4.5, App. F.1.1 · RFC 5869 §2.2–§2.3 · SP 800-56C r2 §5 |
| PSK binder | [transcript-manipulation](attacks/transcript-manipulation.md) | RFC 9846 §4.3.11.2 (8446: §4.2.11.2) · RFC 9258 §5.2 |
| Transcript, CertificateVerify, Finished | [transcript-manipulation](attacks/transcript-manipulation.md) | RFC 9846 §4.1, §4.5.2, §4.5.3 |
| PSK + signature composition | [reflection-selfie](attacks/reflection-selfie.md), [unknown-key-share](attacks/unknown-key-share.md) | RFC 9973 §3, §5.2, §5.3, §7 · RFC 9257 §4, §4.1 · RFC 9846 App. F.1, F.8 |
| AES-GCM, nonces | [aead-gcm](cryptography/aead-gcm.md), [nonce-reuse](attacks/nonce-reuse.md) | SP 800-38D §5.2.1.2, §8–§8.3, App. A · RFC 5116 §5.1.1 · RFC 9846 §5.3 |
| ECDH, point validation | [ecdh-p256-validation](cryptography/ecdh-p256-validation.md) | RFC 9846 §4.3.8.2, §7.4.2 · SP 800-56A r3 §5.6.2.3.3/.4, §5.7.1.2 |
| ECDSA, signature contexts | [ecdsa](cryptography/ecdsa.md) | FIPS 186-5 §6.4.1–§6.4.2 · RFC 9846 §4.5.2 · SP 800-57 Pt1 §5.2 · Noise §14 |
| Replay | [replay](attacks/replay.md) | RFC 9846 §8, §4.5.3 · SP 800-38D App. D · X3DH §4.2–§4.3 |
| Reflection, Selfie, rerouting | [reflection-selfie](attacks/reflection-selfie.md) | RFC 9257 §4.1 · RFC 9846 App. F.8 |
| Unknown key-share, misbinding | [unknown-key-share](attacks/unknown-key-share.md) | RFC 8844 §2–§4 · RFC 9846 App. F.1, F.9 |
| Key-compromise impersonation | [key-compromise-impersonation](attacks/key-compromise-impersonation.md) | RFC 9846 App. F.1 · Noise §7.7 · X3DH §4.6 |
| Downgrade | [downgrade](attacks/downgrade.md) | RFC 9846 §4.2.3, App. F.1, App. E.5 · Noise §14 |
| State machines | [state-machine-confusion](attacks/state-machine-confusion.md) | RFC 9846 App. A, App. C.3, §4.5.3 |
| Side channels | — (P1) | RFC 9846 App. F.4 |
| Mobile platform keys | [mobile-security/README](mobile-security/README.md) | MASVS-CRYPTO (stored); Apple/Android docs: no local source |

## RFC 8446 → RFC 9846 section mapping (verified from headings, 2026-10-31)

RFC 9846 (July 2026) obsoletes RFC 8446 and **renumbers** sections. Older Bridgey
documents cite RFC 8446.

| Topic | RFC 8446 | RFC 9846 |
|---|---|---|
| Transcript Hash | §4.4.1 | §4.1 |
| ECDHE parameters (validation) | §4.2.8.2 | §4.3.8.2 |
| Pre-Shared Key extension / PSK binder | §4.2.11 / §4.2.11.2 | §4.3.11 / §4.3.11.2 |
| Authentication messages | §4.4 | §4.5 |
| Certificate Verify | §4.4.3 | §4.5.2 |
| Finished | §4.4.4 | §4.5.3 |
| Per-record nonce | §5.3 | §5.3 |
| Key schedule / traffic keys / ECDH | §7.1 / §7.3 / §7.4.2 | §7.1 / §7.3 / §7.4.2 |
| Security properties (handshake) | App. E.1 | App. F.1 |

Caution: RFC 9973 refers to RFC 9846 with RFC 8446-era numbers (e.g. "Sections 4.4.2 and
4.4.3 of [RFC9846]" for Certificate/CertificateVerify, which are §4.5.1/§4.5.2 in RFC 9846).
Always confirm by heading.

## Layout

```
standards/         RFC texts (verbatim) + *.sections.md line maps; NIST maps (texts in _cache/)
protocols/         Noise rev 34 (Markdown), Signal X3DH / Double Ratchet / PQXDH (plain text) + maps
cryptography/      cards: HKDF/key schedule, AEAD-GCM, ECDH validation, ECDSA
attacks/           cards: replay, reflection/Selfie, UKS, KCI, downgrade, transcript, nonce reuse, state machine
mobile-security/   OWASP MASVS-CRYPTO (CC BY-SA 4.0 excerpt) + platform pointers
case-studies/      empty in P0 (see README)
tools/             map generators, PDF text extraction, fetch_cache.sh, verify.py
_cache/            NOT in Git: NIST PDFs + extracted text, RFC metadata/errata pages
```

## Licences

| Material | Licence | Stored |
|---|---|---|
| RFCs | IETF Trust Legal Provisions: unmodified copies with notices | verbatim `.txt` in Git |
| NIST SP/FIPS | U.S. Government work, not subject to copyright in the U.S. | PDF + text in `_cache/` only (size) |
| Noise rev 34 | Public domain (its §16 IPR) | `protocols/noise.md` in Git |
| Signal X3DH, Double Ratchet, PQXDH | Public domain (each IPR section) | plain-text conversion in Git |
| OWASP MASVS | CC BY-SA 4.0 | crypto excerpt with attribution header; that file stays CC BY-SA |
| Apple documentation | Apple copyright | metadata + URL only |
| Android documentation | stated CC BY 4.0 (not re-verified) | metadata + URL only (P1 decision) |
| Papers | publisher/author copyright | metadata + URL only |

## Maintenance

- `python3 tools/verify.py` — integrity of every pinned file and map (stdlib only).
- Quarterly: re-check `status`/errata for each registry entry (RFC Editor JSON
  `https://www.rfc-editor.org/rfc/rfcNNNN.json`, errata pages, CSRC planning notes), update
  `last_checked`. Known watch items: SP 800-38D revision (announced 2024-03-06), SP 800-56A
  update and SP 800-56C revision (announced 2026-01-06), FIPS 186-5 errata, SP 800-90A Rev. 2
  draft, RFC 9846 errata.
- After replacing any stored file: regenerate its map (`tools/gen_section_maps.py`,
  `gen_nist_maps.py`, `gen_heading_maps.py`), update `sha256` in `sources.yaml`, re-check
  every card citation that points into it.
