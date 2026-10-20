# MD-11 / 11 — Architektonická rozhodnutí a roadmapa

2026-10-13 · větev `feature/multi-device` · základ `a568282` · všechno nad základem je
**necommitnuté**.

Vstupy: dokumenty 01–10, `FINAL_REPORT.md`, `POC_LOG.md` a kód s testy, dnes znovu zkontrolované:
- macOS: `swift test` **482 / 482** prošlo (spuštěno dnes, v kopii bez `my-doc/`).
- Android: `testDebugUnitTest` **515 / 515** prošlo dnes, po opravě routingu níže.
- Android `lintDebug` lokálně hlásí 18 chyb, všechny v souborech, kterých se MD-11 netýká
  (`BridgeyNotificationListenerService.kt` NewApi, `strings.xml` MissingTranslation,
  `BridgeyInputMethodService.kt`, `WebHandoffPocService.kt`). **[N]** Proč se to liší od CI na
  `a568282`, zatím nezjištěno.

Produktové principy jako omezení:
- local-first;
- žádný povinný cloud;
- stabilní identita zařízení nezávislá na IP a hostname;
- explicitní důvěra, oddělená autorizace;
- lokální Health Engine;
- cloud jen pro minimální telemetrii a notifikace;
- žádný obsah ani soubory přes cloud.

---

## A. Funguje a je ověřené (kód + testy + reálná zařízení)

| Položka | Doklad |
|---|---|
| Multi-device Core orientovaný na peery (MD-1 až MD-10): relace podle device id, reconnect planner, heartbeat 10 / 30 s, backoff 1–30 s, samooprava NSD | na `main` `a568282`, CI, používáno na hardwaru od MD-1 |
| Párování: ECDH + 6místný SAS + podpis klíčem identity; připnutý klíč pro každé device id, nikdy se nepřepíše | kód (09 §2), unit testy, denní používání |
| Všechny payloady AES-GCM s klíčem pro každou relaci | kód (09 §2) |
| Notifikace a média na jeden cílový Mac (MD-9 / MD-10) | ověřeno uživatelem na hardwaru (M4 + pracovní Mac + S23) |
| Čistě lokální provoz, bez účtu | dáno návrhem |

## B. Implementované, neověřené na reálných zařízeních

| Položka | Stav |
|---|---|
| Connectivity Diagnostics V1 (POC_LOG 0) | zrevidováno; 16 Android + 17 macOS unit testů; **hardwarový test čeká**; necommitnuto |
| Oprava přepínače routingu (2026-10-13, mimo MD-11) | `DeviceList.kt` `selectedStandsInForPreferred`, `MainActivity.kt` `PreferredDeviceOfflineRow`, +2 testy v `DeviceListTest`. Chyba: když byl preferovaný Mac offline a jediný připojený Mac ho jen zastupoval, nedalo se přepnout a notifikace nešly nikam. Pravidlo MD-9 / MD-10 „bez fallbacku“ zůstává. Necommitnuto, na S23 zatím není |

## C. Jen POC (izolované, nezapojené)

| Položka | Dokázáno | Nedokázáno |
|---|---|---|
| POC-1 rozhodovací logika samoopravy | rozhodovací pravidla (9 testů), skutečné loopback sockety (4 testy) | nic na S23 / Macích; strana macOS; dva chybějící produkční signály |
| POC-2 adaptivní učení | bezpečnostní vlastnosti, determinismus (16 testů); přínos **uvnitř simulace s odhadnutými parametry** | že restart discovery na S23 pomáhá; reálné časy |

## D. Jen výzkumné návrhy

- Položky politiky identity a důvěry F1–F9 (09).
- Rozšíření časové osy incidentu (10).
- Zkoušení všech adres a rozlišení objevené / dostupné (05, 08).
- Stínový Health Engine (07 §8).
- Hardwarově chráněné klíče a atestace (04 E2 / E3).
- Google identita jako volitelný signál (04).
- Cloudový relay pro fallback a C1–C4 (06).
- Minimální volitelná telemetrie (07 §4).

## E. Rozhodnutí, která už jsou podložená

| # | Rozhodnutí | Podklad |
|---|---|---|
| E1 | Identita zařízení = device id + připnutý P-256 klíč; IP / hostname / mDNS / účet jsou jen nápovědy | kód (09 §1, F4) |
| E2 | Nejdřív diagnostika, automatická obnova jen podle naměřených zjištění | zadání uživatele; 08 (výsledky rozhodnutí dnes nejdou změřit) |
| E3 | Health Engine je lokální a deterministický; učení smí jen **řadit** povolené bezpečné akce; AI není v rozhodovací smyčce | 07 §3; návrh POC-1 / POC-2 |
| E4 | Žádné adaptivní chování v produkci, dokud neexistují skutečné připsané zkušenosti | limity POC-2 (C) |
| E5 | Rozšířit `BridgeyDiagnostics` / `LinkOutageTracker`; žádný paralelní logovací framework | 10 §3 |
| E6 | Jakýkoli cloud je volitelný a potřebuje vlastní relay (FCM na macOS není) a nový klíč pro každý pár → změna protokolu | 06 §1 |
| E7 | Při SUSPECT nikdy nepřecházet na cloud; vracet se až po RECOVERED_VERIFIED | 06 §4, stavy POC-1 |
| E8 | Google identita nikdy nenahradí ani neobejde připnutý klíč | 04 §C–E |
| E9 | Notifikace a média si drží „jeden cíl, bez automatického fallbacku“; přepnutí zůstává výslovné | rozhodnutí MD-9 / MD-10, uživatel znovu potvrdil 2026-10-13 |

## F. Rozhodnutí, která je ještě potřeba udělat (rozhoduje uživatel)

| # | Otázka | Potřeba před |
|---|---|---|
| F1 | Nevyžádaná nabídka párování: notifikace místo výzvy s kódem, a kódy na **obou** stranách? (09 F1) | krokem identity I-3 |
| F2 | Výchozí oprávnění nově spárovaného zařízení (všechny funkce vs. bezpečný základ + povolení) (09 F8) | jakoukoli prací na UX párování |
| F3 | Protokol v2 (ověřená obálka, oddělené odvozené klíče): kdy a s čím dohromady? (09 F5 / F6) | jakoukoli změnou drátu |
| F4 | Které akce obnovy smí někdy běžet automaticky (probe, zavření zastaralé relace, restart discovery)? | krokem Health H-3 |
| F5 | Chceme vůbec cloudový relay, a kdo by ho provozoval? | jakýmkoli krokem s cloudem |
| F6 | Text o soukromí exportu: jsou 8znakové prefixy ID v exportu přijatelné? (10 §2) | commitem V1 |

---

## G. Roadmapa

Pravidlo: najednou se posouvá jen jedna linie, pokud krok není drobný. Každý krok má kontrolu,
která může selhat.

### Závislosti
```
HW test V1 + commit ──► Diagnostika D-2..D-4 ──► Health H-1 (stínový) ──► H-2/H-3
        │                                │
        ├──► Core C-1..C-3 (opravy podle exportů)
        └──► Identita I-1, I-2 (nezávislé, malé)
Cloud: až po H-3 a rozhodnutí F5
```

### Diagnostika a časová osa incidentu
| Krok | Obsah | Kontrola |
|---|---|---|
| **D-1** | Hardwarový test V1 (Wi-Fi vypnout a zapnout, zabít aplikaci na Macu, `pmset sleepnow`, zabít aplikaci v telefonu během výpadku) → oprava textu exportu → commit | exporty z S23, M4 a pracovního Macu zrekonstruují každý scénář |
| D-2 | `lastReceivedAt`, `by`, `firstTrafficAt` v `OutageSummary` (10 §7.2) | čas detekce a přiřazení jsou vidět v exportu |
| D-3 | Id incidentu, historie 20 incidentů, limit 30 dní | časová osa přežije restart |
| D-4 | Pole z discovery, `trust/identity_mismatch`, potvrzený resync | „objevený, ale nedostupný“ a „funkce stojí“ jsou vidět |

### Core / konektivita (jen opravy, které potvrdí exporty nebo kód)
| Krok | Obsah | Kontrola |
|---|---|---|
| C-1 | Supervisory listenerů na obou platformách (02, potvrzená cesta vyžadující restart) | zabitý listener se vrátí bez restartu aplikace |
| C-2 | Android: zkoušet všechny inzerované adresy (05, 08 F2) | vytočení uspěje, i když je první adresa zastaralá |
| C-3 | Mac: `NWPathMonitor` + spouštěč při probuzení (02) | reconnect po `pmset sleepnow` bez čekání na backoff |
| C-4 | Android: rozhodnout o zpracování `onLost` výchozí sítě **až po** hardwarovém testu rizika 1 z 08 | fungující LAN relace přežije přepnutí na mobilní data |

### Identita a důvěra
| Krok | Obsah | Kontrola |
|---|---|---|
| I-1 | BLOCKED při nesouladu identity: přestat vytáčet, jedna událost, text pro uživatele (09 F3) | žádná smyčka reconnectů po resetu klíče na Macu |
| I-2 | Deny-list zapomenutých zařízení (09 F2) | zapomenutý peer nevyvolá výzvu |
| I-3 | Zpracování nevyžádaných nabídek + kódy na obou stranách (09 F1, potřebuje rozhodnutí F1 a ux-designera) | uživatel vždy porovnává dva kódy |
| I-4 | Spike Secure Enclave / StrongBox (04 E2) | klíč vznikne, podepisuje, přežije restart |
| I-5 | Protokol v2 (09 F5 / F6), jen spolu s jinou plánovanou změnou drátu (F3) | — |

### Health / Selfcare Engine
| Krok | Obsah | Kontrola |
|---|---|---|
| H-1 | Stínový engine (Android, dev přepínač): rozhodnutí POC-1 nad skutečným stavem, jen se logují, **nic se neprovede** (07 §8) | 0 doporučení „zavřít“ pro zdravé relace za 1 h běžného používání |
| H-2 | Vysvětlení aktuálního stavu pro uživatele z tokenů důvodů (šablony, bez AI) | — |
| H-3 | První automatická akce (probe) za přepínačem, po rozhodnutí F4; změřit před a po | detekce pod 30 s bez falešných zavření |
| H-4 | Adaptivní řazení (POC-2) jen na skutečných připsaných zkušenostech | porazí výchozí strategii na reálných datech, ne v simulaci |

### Volitelný cloud (jen minimální telemetrie + push)
| Krok | Obsah | Podmínka |
|---|---|---|
| X-1 | C3 / C4 offline (podepsaná obálka + deduplikace, rozhodnutí o failoveru v simulaci) | po H-3, rozhodnutí F5 |
| X-2 | Volitelná agregovaná telemetrie (jen počty a histogramy) | samostatná revize soukromí |
| X-3 | Push přes relay (C1 FCM na S23, C2 APNs na M4) | rozhodnuto, kdo relay provozuje |

## H. Priority a další krok

1. **D-1** (hardwarový test V1 → commit). Všechno ostatní závisí na skutečných exportech. Opravu
   routingu (B) jde nasadit při stejném sezení se S23.
2. **I-1** a **C-1**: malé, lokální, kódem už potvrzené. Odstraní stavy, které vyžadují restart
   nebo se točí ve smyčce.
3. **D-2**, potom **H-1**.

Mimo rozsah, dokud se nesplní podmínky výše: učení v produkci, cloud, přihlášení přes Google,
protokol v2, změny výchozích oprávnění.

**Konkrétní další krok:** zapnout na S23 bezdrátové ladění a na pracovním Macu SSH. Pak nasadit
V1 + opravu routingu, projet čtyři scénáře D-1 a sebrat tři exporty.

## I. Hlavní rizika

- Stavět H-* dřív, než bude hotové D-*: rozhodnutí bez měření (08).
- Přeceňovat čísla ze simulace POC-2 (C).
- Rozšiřování rozsahu směrem k cloudu nebo přepracování identity. 09 záměrně navrhuje jen malé
  lokální opravy.
- Proklouznutí změn drátového protokolu přes I-3, D-4 nebo X-*. Každá potřebuje výslovné
  schválení.
