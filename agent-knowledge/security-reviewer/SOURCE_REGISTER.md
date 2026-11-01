# security-reviewer source register (additions)

The primary register is `security-knowledge/sources.yaml` (40 entries, unchanged by this program).
This file lists additional sources used by the method files. None is stored locally.

| # | Title | Issuer / author | URL | Version / date | Licence | Stored | Why for Bridgey | Capability |
|---|---|---|---|---|---|---|---|---|
| SR-S1 | Threat Modeling Cheat Sheet | OWASP | https://cheatsheetseries.owasp.org/cheatsheets/Threat_Modeling_Cheat_Sheet.html | read 2026-11-01 | CC BY-SA 4.0 | summary only (THREAT_MODEL.md) | Four-question method and STRIDE for new features | Threat modelling |
| SR-S2 | OWASP MASVS (STORAGE, CRYPTO, AUTH, NETWORK, PLATFORM, CODE, RESILIENCE, PRIVACY) | OWASP | https://mas.owasp.org/MASVS/ · https://github.com/OWASP/masvs | read 2026-11-01; version not shown on page | CC BY-SA 4.0 (repo badge) | CRYPTO excerpt already in `security-knowledge/mobile-security/`; other groups URL only | Storage, platform and privacy controls beyond crypto | Mobile app security |
| SR-S3 | OWASP MASTG | OWASP | https://mas.owasp.org/MASTG/ | not read | CC BY-SA 4.0 per OWASP MAS project (not re-verified) | URL only | Test cases for findings | Verifiability |
| SR-S4 | Bluetooth Core Specification 6.0 — Vol 3 Part C (GAP, privacy) and Part H (Security Manager) | Bluetooth SIG | https://www.bluetooth.com/wp-content/uploads/Files/Specification/HTML/Core-60/out/en/index-en.html | v6.0 (index found 2026-11-01; Part H located in 5.4 HTML) | Bluetooth SIG copyright | URL only | Attacker model 2; address rotation and resolvable private addresses interacting with Bridgey's BLE link | BLE review |
| SR-S5 | CWE (e.g. CWE-294 Authentication Bypass by Capture-replay, CWE-345 Insufficient Verification of Data Authenticity) | MITRE | https://cwe.mitre.org/ | terms read 2026-11-01 | reproduction allowed with MITRE notice | IDs only | Consistent naming | Reporting |
| SR-S6 | SIGMA: the "SIGn-and-MAc" approach (Krawczyk, CRYPTO 2003) | H. Krawczyk | metadata in `sources.yaml` (`krawczyk-sigma-2003`) | 2003 | publisher copyright | metadata | QR pairing follows SIGMA | Composition |
