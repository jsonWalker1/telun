# Case studies

Empty in P0 by design. Candidates for P1 (each to be added only with a primary source —
advisory, CVE record or paper — and a card stating what was actually read):

- Apple "goto fail" (CVE-2014-1266) — skipped signature check on one code path.
- Java ECDSA "psychic signatures" (CVE-2022-21449) — r = s = 0 accepted.
- KDE Connect CVE-2025-32898, Quick Share CVE-2024-38272, LocalSend CVE-2025-54792 — pairing
  flaws in comparable local-device bridges (listed in the 2026-10-25 Security v2 research notes,
  not verified here).
- Formal analyses: TLS 1.3 (DFGS, Cremers et al.), Noise Explorer, WireGuard (Dowling–Paterson;
  Lipp–Blanchet–Bhargavan), Signal (Cohn-Gordon et al.).
