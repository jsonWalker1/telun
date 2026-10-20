# MD-11 — Konektivita, obnova spojení a Health Engine (česká verze)

Česká verze dokumentů MD-11. Anglické originály jsou o složku výš (`docs/md11/`) a jsou závazné.
Tady jde o překlad pro čtení. Názvy souborů jsou stejné, odkazy mezi dokumenty proto platí i tady.

Začni souborem **`FINAL_REPORT.md`**, potom **`11-architecture-decisions-roadmap.md`**
(rozhodnutí a pořadí práce).

| Soubor | Typ | Obsah |
|---|---|---|
| `FINAL_REPORT.md` | souhrn | co je postavené, co je ověřené, doporučené rozhodnutí a pořadí |
| `POC_LOG.md` | deník | záznam 0 Diagnostics V1, záznam 1 POC-1, záznam 2 POC-2; otevřené otázky; rozhodnutí |
| `01-connectivity-recovery-audit.md` | audit | cesty konektivity a obnovy + srovnání s konkurencí |
| `02-listener-and-macos-lifecycle-verification.md` | ověření | pád listenerů, síť a probuzení na macOS |
| `03-connectivity-diagnostics-audit.md` | audit | diagnostika před V1 a navržený model |
| `04-google-identity-research.md` | research | Google identita a nativní cross-device možnosti |
| `05-spotify-connect-research.md` | research | Spotify Connect: discovery, identita, konektivita |
| `06-cloud-fallback-research.md` | research | volitelný cloud fallback (FCM / APNs / relay) |
| `07-health-engine-vision.md` | research | vize Health / Selfcare Engine + minimální cloud |
| `08-phase0-decision-quality-audit.md` | audit | kvalita dnešních rozhodnutí o obnově, metriky, datový model |
| `09-identity-trust-policy.md` | audit + politika | vrstvy identity, životní cyklus párování a důvěry, zjištění F1–F9, cílový model |
| `10-context-incident-timeline.md` | audit + návrh | co musí diagnostika doplnit pro rekonstrukci incidentu; přiřazení výsledku, uchovávání, soukromí |
| `11-architecture-decisions-roadmap.md` | rozhodnutí | stav A–D, rozhodnutá a otevřená rozhodnutí, roadmapa po oblastech, další krok |

## Kód (zůstává ve zdrojovém stromu, necommitnutý)
- **Diagnostics V1** (zapojená do aplikace, jen diagnostika):
  - nové soubory `diagnostics/android/LinkDiagnostics.kt` a `diagnostics/macos/LinkDiagnostics.swift`;
  - změny v `BridgeyDiagnostics.{kt,swift}`, `PairingCoordinator.kt`, `Pairing.swift` a
    `diagnostics/README.md`;
  - testy `diagnostics/tests/android/LinkDiagnosticsTest.kt` a
    `diagnostics/tests/macos/LinkDiagnosticsTests.swift`.
- **POC-1** (izolovaný): `android/app/src/main/java/dev/bridgey/android/LinkRecoveryPoc.kt`; testy
  `LinkRecoveryPocTest.kt` a `LinkRecoveryTransportPocTest.kt`.
- **POC-2** (izolovaný): `android/app/src/main/java/dev/bridgey/android/LinkRecoveryLearningPoc.kt`;
  test `LinkRecoveryLearningPocTest.kt` (obsahuje i simulaci).

Větev `feature/multi-device`, základ `a568282`.
