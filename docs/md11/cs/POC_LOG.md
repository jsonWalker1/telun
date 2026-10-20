# BRIDGEY — MD-11: DENÍK POC PRO OBNOVU KONEKTIVITY

Pracovní deník části 11 (MD-11): proofs of concept pro diagnostiku konektivity, samoopravu a
adaptivní obnovu. Každý POC má záznam s otázkou, s tím, co se postavilo, jak se to testovalo,
s výsledky a s tím, co to **nedokazuje**. O tom, co se bude implementovat, se rozhoduje na konci
(viz „Rozhodnutí“) na základě těchto záznamů.

Pravidla deníku:
- Oddělovat **dokázané** (kód, testy na skutečných socketech, hardware) od **simulovaného** a
  **předpokládaného**.
- POC jsou izolované: nic odsud není zapojené do produkčního Core, pokud to záznam výslovně neříká.
- Každý záznam uvádí své soubory, počty testů a stav na hardwaru.

Větev: `feature/multi-device` (základ `a568282`). Stav veškeré práce níže: **necommitnuto**.

---

## Přehled

| # | POC | Stav | Zapojeno do aplikace? | Hardware |
|---|---|---|---|---|
| 0 | Connectivity Diagnostics V1 (předpoklad) | implementováno, zrevidováno | ano (jen diagnostika) | čeká |
| 1 | Samoopravné spojení (rozhodovací logika) | POC hotov | ne | netestováno |
| 2 | Adaptivní učení konektivity | POC hotov | ne | netestováno |

---

## 0 — Connectivity Diagnostics V1 (předpoklad, ne POC)

**Otázka:** dokážeme z exportu rekonstruovat výpadek (proč, jak dlouho, kolik pokusů, obnovil se
sám, nebo se restartovala aplikace)?

**Postaveno:**
- `diagnostics/{android,macos}/LinkDiagnostics.*`:
  - společný slovník důvodů (13 důvodů; `unknown`, když to nejde doložit);
  - `LinkOutageTracker` pro každý peer (jen důvěryhodné peery);
  - persistovaný poslední výpadek pro každý peer (`app_restarted`, `restartedDuringOutage`);
  - export ve schématu 2 (`peers[]`, události s `peer` / `durationMs` / `attempts`).
- Napojení v `PairingCoordinator.kt` a `Pairing.swift`; chování spojení se nemění.
- Zdokumentováno v `diagnostics/README.md`.

**Testy:**
- Android `LinkDiagnosticsTest` 16, macOS `LinkDiagnosticsTests` 17 (celé sady tehdy 484 / 482).
- Znovu ověřeno 2026-10-13: Android 515 včetně POC a opravy routingu, macOS 482, vše prošlo.
- Code review: 3 závažné nálezy opraveny (nedůvěryhodná ID, ztracený důkaz o restartu, falešný
  výpadek během připojení).

**Hardware:** zatím ne (SSH na pracovní Mac vypršelo, na S23 bylo vypnuté bezdrátové ladění).
Plán: na S23 vypnout a zapnout Wi-Fi, zabít aplikaci na Macu, `pmset sleepnow`, zabít aplikaci
v telefonu uprostřed výpadku; export z obou stran.

---

## 1 — POC-1: Samoopravné spojení

**Otázka:** pozná Bridgey funkční relaci od zastaralé, vybere správnou akci, obnoví spojení a
obnovu *ověří* (nejen znovu otevře socket)?

**Současné chování (audit):**
- Heartbeat 30 s (obě platformy); Android navíc zavírá relace při `onLost` výchozí sítě.
- `endSession` → reconnect (Android přes discovery + planner, Mac přes `scheduleReconnect`,
  backoff 1–30 s) → nový handshake → `PeerLifecycle.sessionStarted` → resync funkcí.
- Hlavní mezery:
  - podezřelá relace se neověřuje probe (čeká se celých 30 s);
  - „obnoveno“ znamená ověřeno, ne „data tečou“;
  - backoff ignoruje signály ze sítě;
  - zastaralé endpointy;
  - Mac nereaguje na změnu sítě ani na probuzení.

**Postaveno:** `android/app/src/main/java/dev/bridgey/android/LinkRecoveryPoc.kt` (produkční kód
ho nevolá):
- čistý `LinkRecoveryPolicy` (OBSERVE → CLASSIFY → DECIDE);
- stavy HEALTHY / SUSPECT / DEAD / RECOVERING / RECOVERED_VERIFIED / BLOCKED;
- akce PROBE / CLOSE_STALE_SESSION / DIAL / WAIT_* / GIVE_UP;
- `RecoveryGate` (jeden běžící pokus na peer);
- nové vstupy, které Bridgey dnes nesleduje: čas odeslání probe a „provoz od připojení“.

**Testy:** `LinkRecoveryPocTest` 9 (rozhodovací logika), `LinkRecoveryTransportPocTest` 4
(skutečné loopback sockety, testovací řádkový protokol, ne drátový protokol Bridgey):
- zastaralý socket → PROBE → CLOSE → DIAL na nový endpoint → RECOVERED_VERIFIED (jedno vytočení);
- ověřená, ale tichá nová relace se nikdy nepočítá jako obnovená;
- peer, kterého discovery ukazuje, ale odmítá TCP → omezený počet pokusů → GIVE_UP, stabilně;
- zdravá relace se v tichu ověří probe, nikdy se nerestartuje.

**Dokázáno:** rozhodovací pravidla; izolace; chování na skutečných socketech.
**Simulováno:** změna sítě (peer zmlkne a objeví se nový port).
**Nedokázáno:** nic z toho na S23 / Macích; strana macOS.

---

## 2 — POC-2: Adaptivní učení konektivity

**Otázka:** mohou minulé výsledky bezpečně a měřitelně zlepšit volbu mezi existujícími akcemi
obnovy?

**Audit:**
- Diagnostics V1 zaznamenává výpadky, ne výsledky jednotlivých akcí, takže skutečná trénovací data
  zatím neexistují.
- Skutečné akce dnes:
  - vytočení po backoffu (výchozí);
  - vytočení hned;
  - restart discovery (Android `restartNsd`, dnes spouštěný jen callbacky sítě);
  - zavření relace.

**Postaveno:** `android/app/src/main/java/dev/bridgey/android/LinkRecoveryLearningPoc.kt`
(produkční kód ho nevolá):
- zkušenost = druh výpadku (z důvodů V1) + strategie + výsledek (SUCCEEDED / FAILED včetně „příliš
  pomalé“ > 30 s / UNKNOWN / COINCIDENTAL) + čas do ověření; žádná ID, IP, BSSID ani obsah;
  nejvýš 200 záznamů;
- přiřazení: úspěch jen tehdy, když ověřenou relaci vytvořilo vlastní vytočení strategie; když se
  připojí peer sám, je to COINCIDENTAL (nepočítá se ani pro, ani proti);
- `AdaptiveRecoveryPolicy`:
  - Beta-Bernoulli pro každý (kontext, strategie), poločas 14 dní, dolní mez spolehlivosti;
  - výchozí volbu nahradí jen při dostatku důkazů a jasně lepším pesimistickém odhadu;
  - pevná množina povolených akcí;
  - chyby AUTH / PROTOCOL a „žádná síť“ se nikdy neadaptují;
  - zkoušení jiných strategií jen ve výslovném režimu učení.

**Testy:** `LinkRecoveryLearningPocTest` 16 (všech 12 požadovaných vlastností + simulace).

**Simulace (deterministická, 300 výpadků, párová — každá strategie ve stejné situaci):**

| Prostředí | Strategie | Úspěch ≤ 30 s | Průměrná obnova | Zbytečné pokusy |
|---|---|---|---|---|
| Roaming (endpoint často zastaralý) | pevná | 38 % | 38,6 s | 975 |
| | adaptivní | **95 %** | **7,8 s** | **96** |
| Restarty Macu (endpoint platný) | pevná | 70 % | 16,9 s | 815 |
| | adaptivní | 70 % | 18,2 s | 830 |

- Roaming: naučila se „nejdřív restartovat discovery“. Cena je zhruba +3 s v 97 z 300 výpadků, kde
  endpoint zastaralý nebyl.
- Restarty Macu: správně se nic neadaptovalo; malá cena jen z počátečního zkoušení.
- Simulace odhalila skutečnou chybu návrhu (zkoušení se kvůli stárnutí zastavilo těsně pod prahem
  důkazů). Opraveno.

**Dokázáno:** rozhodovací vlastnosti, bezpečnostní limity, determinismus, persistence.
**Simulováno:** časy discovery (3 s po restartu / 45 s samo od sebe), pravděpodobnost zastaralého
endpointu, příchozí obnovy.
**Nedokázáno:** že restart discovery na S23 obnovu skutečně zrychlí; reálné časy.

---

## Související research
Všechny dokumenty MD-11 jsou v této složce (viz `README.md`):
- `01-connectivity-recovery-audit.md`: audit konektivity a obnovy + srovnání s konkurencí
- `02-listener-and-macos-lifecycle-verification.md`: ověření listenerů a životního cyklu na macOS
- `03-connectivity-diagnostics-audit.md`: audit diagnostiky (základ pro záznam 0)
- `04-google-identity-research.md`: Google identita a nativní cross-device možnosti (2026-10-13).
  Doporučuje nejdřív lokální zpevnění (Secure Enclave / StrongBox, atestace); přihlášení přes
  Google jen jako volitelný signál při párování po experimentu E1.
- `05-spotify-connect-research.md`: poučení ze Spotify Connect (discovery, identita, konektivita)
- `06-cloud-fallback-research.md`: volitelný cloud fallback (FCM / APNs / relay), POC C1–C4
- `07-health-engine-vision.md`: produktová vize Health / Selfcare Engine + minimální cloud
- `08-phase0-decision-quality-audit.md`: Health Engine fáze 0, kvalita dnešních rozhodnutí
- `09-identity-trust-policy.md`: audit a politika identity a důvěry (F1–F9)
- `10-context-incident-timeline.md`: časová osa incidentu nad Diagnostics V1
- `11-architecture-decisions-roadmap.md`: rozhodnutí (přijatá / otevřená) a roadmapa

## Otevřené otázky (zodpovědět dalšími POC / hardwarem)
- Zkrátí `restartNsd` na S23 obnovu po roamingu? (změřit dřív, než budeme věřit POC-2)
- Jak dlouho Androidu NSD trvá nahlásit přesunutý Mac bez restartu?
- Byl výpadek z 11. 10. na úrovni zařízení, nebo procesu? (export Diagnostics V1 z příštího výpadku)
- macOS: dávají NWPathMonitor / didWake použitelné spouštěče?

## Plánované POC
_(doplnit sem)_

## Rozhodnutí
Doporučení (zatím neschválené): viz `FINAL_REPORT.md` §6; rozhodnutí a roadmapa v
`11-architecture-decisions-roadmap.md`.
