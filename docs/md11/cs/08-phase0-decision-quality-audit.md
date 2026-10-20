# MD-11 / 08 — Health Engine fáze 0: audit kvality rozhodování

Jen ke čtení, 2026-10-13, základ `a568282` (+ necommitnutá práce MD-11). Výsledky testů jsou
převzaté z existujících reportů z 2026-10-12.

Štítky:
- **[K]** kód;
- **[R]** pravděpodobné riziko;
- **[H]** potřebuje test;
- **[N]** neznámé.

## 1. Shrnutí
- Dnešní rozhodování je reaktivní a jednoduché. Heartbeat, reconnect s backoffem i resync funkcí
  fungují.
- Stojí ale na slabých signálech:
  - první mDNS adresa na Androidu;
  - výchozí síť místo LAN;
  - „ověřeno = obnoveno“.
- Výsledky rozhodnutí se neměří.
- Učící POC je izolovaný a jeho přínos je jen simulovaný.
- Teď má největší hodnotu zaznamenávat rozhodnutí a jejich výsledky (stínový režim), ne učení.

## 2. Učící POC (z repozitáře)
| | Fakt |
|---|---|
| Implementace | `LinkRecoveryLearningPoc.kt` (214 řádků): `RecoveryStrategy`, `OutageKind`, `RecoveryExperience`, `attributeOutcome`, `RecoveryExperienceLog` (≤ 200, JSON), `AdaptiveRecoveryPolicy` |
| Model | Beta-Bernoulli pro každý (kontext, strategie), neutrální prior, poločas 14 dní, LCB vs. UCB výchozí strategie, minimální vážené důkazy 4; SECURITY / bez sítě se nikdy neadaptuje; zkoušení jen v režimu učení |
| Vstupy | druh výpadku + dostupnost sítě; **žádná skutečná data**, zkušenosti jen v testech a simulaci |
| Úspěch | ověřená relace z vlastního vytočení do 30 s; později = FAILED; příchozí = COINCIDENTAL; jinak UNKNOWN |
| Testy | `LinkRecoveryLearningPocTest` 16/16 (report 2026-10-12 21:42) |
| Simulace | roaming 38 % → 95 %, 38,6 s → 7,8 s, zbytečné pokusy 975 → 96, 97 případů horších (~+3 s); restarty Macu 0 adaptací, mírná cena za zkoušení |
| Dokazuje | bezpečnostní vlastnosti, determinismus, přínos **uvnitř modelu** |
| Nedokazuje | že parametry modelu (discovery 3 s / 45 s, 70 % zastaralých) odpovídají realitě; že restart discovery zrychlí obnovu na S23 |
| Izolace | ano, žádné odkazy z produkce (`git grep`) |

POC-1 (`LinkRecoveryPoc.kt`): 9/9 testů rozhodování, 4/4 testy transportu na loopbacku; izolovaný;
potřebuje signály „čas odeslání probe“ a „provoz od připojení“.

## 3. Mapa rozhodování (současná čísla řádků)
| Krok | Android | macOS |
|---|---|---|
| Událost sítě | `networkCallback.onLost` výchozí sítě (`PairingCoordinator.kt:310`), debounce 3 s, zavře všechny identifikované relace; NSD `onAvailable` restartuje discovery (`restartNsd:166`) | žádná |
| Discovery | snímek NSD; endpoint zmizí jen při `onServiceLost` (`:112`); samooprava s opakováním | `NetServiceBrowser` (`Discovery.swift:159–178`), `didNotSearch` jen log |
| Endpoint | `resolvedHost` = první z `hostAddresses` (`:283`); planner rotuje inzeráty, ne adresy (`DeviceCore.kt:666`) | hostname (`Discovery.swift:150`); záložní `lastEndpoints` (`Pairing.swift:2899`) |
| Kdo vytáčí | nižší id + presence (`connectTrustedPeersIfNeeded:1979`) | discovery: nižší id; `scheduleReconnect` vždy |
| Spojení | `connectWithTimeout` 5 s (`dial:460`) | `NWConnection`, 8 s včetně handshaku (`scheduleConnectionTimeout:2932`) |
| Ověření | timeout handshaku 30 s, ECDH + SAS + podpis, `completeIfConfirmed:2695` | totéž (`:2680`), 8 s |
| Živost | 10 s read timeout, ping, mrtvé po 30 s (90 s bez podpory) (`handle:1749`) | ping 10 s (`scheduleHeartbeat:3198`), 30 s, bez podpory nikdy |
| Reconnect | `endSession:1857` → hned / backoff; `scheduleReconnect:2974` 1→30 s; počítadlo se nuluje jen při úspěchu | `endSession:1877` → `scheduleReconnect` 1→30 s |
| Obnova relace | `PeerLifecycle.sessionStarted`, `features.update` → `refreshNotificationTarget:1185`, `refreshMediaTarget:1207` | `PeerLifecycle`, příjem stavu |
| Resync funkcí | srovnání notifikací, čerstvý stav médií, nové přihlášení k telemetrii; `feature/resynced` = žádost odeslána, nepotvrzeno | reaguje na zprávy |

## 4. Problémy a rizika
1. **[R]** Android zavírá možná funkční LAN relace, když se změní *výchozí* síť (např. na mobilní
   data). `onLost` callbacku výchozí sítě znamená „ztratila status výchozí sítě, možná je
   odpojená“ ([Android](https://developer.android.com/develop/connectivity/network-ops/reading-network-state)).
   **[H]** otestovat.
2. **[K]** Zastaralý / nevhodný endpoint (jen první adresa; endpoint drží až do `onServiceLost`; Mac
   má záložní zastaralý hostname).
3. **[K]** Pomalá detekce (30–40 s; Mac bez podpory heartbeatu nikdy).
4. **[K]** Backoff ignoruje signály sítě; Mac nemá žádný spouštěč.
5. **[K]** Ověřená relace spustí resync, ale jeho dokončení se neověřuje; ověřeno ≠ provoz **[N]**
   v praxi.
6. **[R]** Stejné vytočení se opakuje, i když nemůže pomoct (EHOSTUNREACH na úrovni zařízení);
   restart discovery jen přes `onAvailable`.
7. **[K]** Restart ztratí počítadla pokusů, presence i otevřené výpadky (persistuje se jen poslední
   souhrn).
8. **[K]** Chybí přiřazení obnovy (vlastní vytočení vs. příchozí) a záznam předchozí akce.
9. **[K]** Asymetrie Android / macOS (záložní heartbeat, timeout handshaku, kdo vytáčí, reakce na
   síť).
10. **[K]** Mrtvé listenery na obou platformách (viz 02).

## 5. Co Diagnostics V1 umí a neumí
**Umí:**
- detekovaný začátek výpadku a důvod;
- neúspěšné pokusy a jejich výsledky;
- dobu do ověřené relace;
- restart aplikace během výpadku;
- pád listeneru;
- ztrátu výchozí sítě (Android);
- žádost o resync notifikací a médií (Android).

**Neumí:**
- skutečný začátek ticha;
- objevené vs. dostupné;
- použitou adresu a její druh;
- kdo spojení obnovil;
- předchozí akci;
- dokončení resyncu;
- opakování výpadků;
- jakékoli `net/*` / `feature/*` na macOS.

## 6. Metriky (bez hodnot, chybí skutečná data)
| Metrika | Definice | Z V1? | Chybí |
|---|---|---|---|
| Čas detekce | detekce − poslední přijetí | částečně | ukládat `lastReceivedAt` s výpadkem |
| Čas obnovy | ověření − detekce | ano | — |
| Funkční obnova | potvrzený resync funkcí − detekce | ne | potvrzené `feature/resynced` (obě platformy) |
| Neúspěšné pokusy | `attempts` | ano | — |
| Zbytečné pokusy | pokusy, jejichž výsledek se nemohl změnit (stejná adresa, stejná chyba, bez sítě) | ne | druh adresy, stav sítě u každého pokusu |
| Předčasná zavření | zavření kvůli `network_lost`, po kterém do X s přišel provoz / na staré relaci | ne | důvod zavření + čas prvního provozu |
| Neúčinné opakování | ≥ N stejných výsledků po sobě | částečně | historie pokusů |
| Úspěšnost podle situace | podíl obnovených podle důvodu | ano (pro každé zařízení) | historie N výpadků |
| Opakování | nový výpadek do T po obnově | ne | historie |
| Úspěšnost resyncu funkcí | potvrzené / vyžádané | ne | potvrzení |
| Podíl neurčených | (`unknown` + `coincidental`) / vše | částečně | kdo obnovil |

## 7. Minimální datový model (rozšiřuje V1)
- `obs`: fáze, `lastReceivedAgeMs`, síť ano/ne, presence + počet adres, druh adresy;
- `decision`: akce, token důvodu, pravidlo;
- `result`: výsledek, kdo obnovil, `featureResynced` pro každou funkci (potvrzeno / timeout);
- `attributable`: vlastní vytočení + ověřeno + první provoz v okně, jinak coincidental / unknown;
- id incidentu, které je propojuje;
- kruhová historie posledních N (např. 20) incidentů pro každý peer.

## 8. Testovací plán
| Scénář | Očekávané | Ověření |
|---|---|---|
| Wi-Fi vypnout a zapnout | Android `onLost` → zavření, reconnect po `onAvailable` | hardware |
| Výchozí síť → mobilní data, LAN v pořádku | **nesmí** zavřít LAN relaci (dnes zavře [R]) | hardware + integrační |
| Změna IP Macu | aktualizace presence, vytočení nové adresy | hardware (obnovení DHCP) |
| Objevený, TCP nedostupné | refused / host unreachable, omezený počet pokusů | loopback (POC-1) + hardware (síť pro hosty) |
| Otevřený, ale mrtvý socket | probe, zavření před 30 s | logika POC-1 + integrační |
| Restart aplikace během výpadku | `app_restarted` / pokračující výpadek | unit (V1) + hardware |
| Uspání / probuzení Macu | detekce po probuzení, rychlý reconnect | hardware (`pmset sleepnow`) |
| Reconnect OK, média neobnovena | detekovat neúplnou obnovu | integrační + hardware |
| Souběžná vytočení | jedna relace, žádný falešný výpadek | unit / integrační (`MultiDeviceCore`) |
| Dlouho nedostupný peer | řídké logování, žádný dopad na baterii | simulace + hardware (Mac vypnutý 1 h) |

## 9. Další kroky
1. Hardwarový test + commit V1.
2. Doplnit `lastReceivedAt` s výpadkem, kdo obnovil, druh a počet adres, objevené / dostupné,
   potvrzený resync, historii N incidentů.
3. Stínový Health Engine.
4. Opravit potvrzené problémy a změřit před a po.
5. Učení na skutečných zkušenostech.

## Odpovědi
- **Umíme změřit kvalitu dnešních rozhodnutí?** Částečně. Délku, důvod a pokusy ano. Čas detekce,
  zbytečné pokusy, předčasná zavření, přiřazení a funkční obnovu ne.
- **Největší mezery v datech:** skutečný začátek ticha, kdo obnovil, použitá adresa, dokončení
  resyncu, historie.
- **Co ověřit na hardwaru:**
  - výchozí síť → mobilní data při fungující LAN;
  - roaming / změna IP;
  - uspání Macu;
  - restart během výpadku;
  - funkce neobnovené po reconnectu;
  - jestli restart discovery pomáhá na S23.
- **Nejmenší krok s nejvyšší hodnotou:** po commitu V1 doplnit `lastReceivedAt` s výpadkem, kdo
  obnovil (vlastní vytočení vs. příchozí) a druh / počet adres.
