# MD-11 / 10 — Kontext a časová osa incidentu

Audit + návrh jen ke čtení, 2026-10-13, základ `a568282` + necommitnutá Diagnostics V1. Navazuje na
03 (co existovalo před V1) a 08 §5–7 (co V1 umí a neumí změřit, minimální datový model) a ty
neopakuje.

Odpovídá na jedinou otázku: co musí stávající `BridgeyDiagnostics` + `LinkDiagnostics` doplnit, aby
Health Engine dokázal zrekonstruovat celý incident? Žádný nový subsystém, žádný paralelní
logovací framework.

Štítky:
- **[K]** kód;
- **[R]** riziko;
- **[D]** doporučení;
- **[N]** neověřeno.

---

## 1. Co dnes zaznamenáváme (inventura z kódu)

Kruhový buffer: `BridgeyDiagnostics`, 200 událostí v paměti, ztratí se při restartu, exportuje se
ručně.

| Vrstva | Události na Androidu | Události na macOS |
|---|---|---|
| Síť | `net/link_changed` (ztráta výchozí sítě) | — |
| Discovery / přítomnost | — (presence je jen snímek v paměti) | — |
| Transport | `transport/listener_started`, `transport/disconnected`, `link/listener_down` | totéž + `transport/local_network_denied` |
| Relace / spojení | `pairing/connection_started`, `pairing/connected`, `protocol/session_failed`, `link/outage_started`, `link/connect_failed` (první / změna / každé desáté), `link/recovered` (`durationMs`, `attempts`) | totéž; na Macu místo `session_failed` je `protocol/message_dropped` (jedna zpráva zahozena, session zůstává) a `protocol/message_flood` (příliš mnoho, session zavřena) |
| Identita / důvěra | nic (nesoulad identity se projeví jen jako důvod `auth_error` ve výpadku) | totéž |
| Rozhodnutí o reconnectu | `reconnect/scheduled`, `reconnect/attempt` | totéž |
| Funkce | `feature/resynced` (notifikace / média, **žádost odeslána**), události notifikací / médií / hovorů / přenosů / routingu | události notifikací / médií / hovorů / schránky / přenosů; `feature/resynced` chybí |

Persistuje se jen `OutageSummary`, tedy **poslední** výpadek každého důvěryhodného peeru:
- Android: SharedPreferences `bridgey.diagnostics`, klíč `outage.<deviceId>`;
- Mac: UserDefaults `diagnostics.outage.*`.

Při zapomenutí zařízení se smaže.

Export: schéma 2.
- `peers[]`: stav, `lastReceivedAgeMs`, pokusy, poslední odpojení a připojení, otevřený a poslední
  výpadek;
- `events[]`;
- ID jako 8znakové prefixy; žádné IP, BSSID ani obsah.

## 2. Mezery v časové ose incidentu

Časová osa incidentu je: *kontext předtím → první příznak → detekce → rozhodnutí → akce → výsledky
→ transport obnoven → funkce obnoveny → uzavřeno*. Po vrstvách:

| Vrstva | Chybí | Proč na tom záleží |
|---|---|---|
| Síť | Mac: jakákoli událost sítě (chybí `NWPathMonitor` i probuzení, viz 02). Android: jen „výchozí síť ztracena“, ne „dostupná / změněná / pořád na Wi-Fi“ | Nejde rozlišit „změnila se síť“ od „peer umřel“ |
| Discovery | `lastDiscoveredAt`, inzerát ztracen / nalezen, počet a druh adres (v4 / v6 / link-local, nikdy hodnota) | Nejde rozlišit „objevený, ale nedostupný“ od „neobjevený“; zastaralý endpoint (05, 08 F2) |
| Transport / relace | `lastReceivedAt` uložené **spolu** s výpadkem (dnes jen živé `lastReceivedAgeMs`); která strana vytočila obnovující relaci (vlastní vytočení / příchozí) | Skutečný čas detekce; přiřazení výsledku |
| Identita / důvěra | `trust/identity_mismatch` (jednou za peer a klíč), `trust/forgotten`, `pairing/unsolicited_offer` (09 F1–F3) | Odliší „nemůže se připojit“ od „odmítá se připojit“ |
| Funkce | `feature/resynced` je žádost, ne výsledek; na Macu protějšek chybí; Photo Sync a telemetrie nepokryté | Stav „transport běží, funkce stojí“ je neviditelný |
| Rozhodnutí | Jen `reconnect/scheduled`; chybí záznam **proč** (backoff / událost sítě / discovery) a co se přeskočilo | Bez toho nejde vyhodnotit žádný Health Engine |
| Propojení | Události nejsou spojené s výpadkem; při víc než 200 událostech nebo po restartu se pořadí ztratí | Časovou osu nejde zpětně sestavit |

**[K] Dva problémy s konzistencí, nalezené teď:**
1. **Hodiny.** Časy výpadků používají čas reálných hodin (`System.currentTimeMillis` / `Date`),
   živost ale monotónní čas (`elapsedRealtime`). Změna hodin během výpadku zkreslí `durationMs`.
   **[R]** nízké.
2. **Text u tlačítka exportu.** Na obou platformách pořád tvrdí, že log neobsahuje „device
   identifiers“ (Android `MainActivity.kt:1043`, Mac `BridgeyApp.swift:819`). Schéma 2 ale přidává
   8znakové prefixy. **[D]** Před commitem V1 text upravit (např. „…addresses, or full device
   identifiers“), nebo prefix brát jako pseudonymní štítek.

## 3. Návrh: incident = výpadek s id (rozšířit, nepřidávat)

**[D]** Jako vlastníka incidentu použít `LinkOutageTracker`. Výpadky pro každý peer už otevírá,
persistuje i zavírá.

- **Id incidentu:**
  - krátký náhodný token vytvořený v `openOutage` a uložený v `OutageSummary`;
  - přidá se jako volitelné pole `incident` ke každé `DiagnosticEvent` daného peeru, dokud je
    výpadek otevřený (stejný vzor volitelného pole jako `peer`, `durationMs`, `attempts`);
  - propojí události sítě, discovery, rozhodnutí i funkcí bez nového systému událostí.
- **Fáze** uložené v `OutageSummary` (jen časy):
  - `lastReceivedAt`;
  - `detectedAt` (= dnešní `startedAt`);
  - `firstDiscoveredAt` po detekci;
  - `firstReachableAt` (TCP spojeno);
  - `authenticatedAt` (= dnešní `endedAt`);
  - `firstTrafficAt` (první zpráva po ověření);
  - `featuresRestoredAt` (všechny vyžádané resynchronizace potvrzeny, nebo timeout).
- **Záznam rozhodnutí:** jedna událost při změně rozhodnutí, ne při každém tiku.
  - Pole: `decision/<akce>`, outcome = token pravidla (`backoff`, `network_available`,
    `discovery_changed`, `blocked_identity`) a `attempts`.
- **Záznam výsledku:** `link/recovered` dostane `by` = `own_dial` | `inbound` | `unknown`.
  S `firstTrafficAt` to dává přiřazení podle §4.
- **Historie:**
  - místo jednoho záznamu posledních **N = 20** uzavřených `OutageSummary` pro každý peer (kruhově);
  - jako jedno JSON pole pro každý peer pod stávajícím klíčem;
  - velikost asi 20 × 300 B × počet peerů, tedy zanedbatelná.

## 4. Skutečný účinek vs. náhoda (pravidlo přiřazení)

Akci se obnova připíše jen tehdy, když platí **všechno**:
1. tato strana akci provedla (`decision/*` se stejným id incidentu);
2. obnovující relaci po akci **vytočila tato strana** (`by = own_dial`);
3. ověřila se v okně akce (např. ≤ 30 s, jako v POC-2 `attributeOutcome`);
4. následoval provoz (`firstTrafficAt` do např. 15 s po ověření). Tichá ověřená relace se nepočítá
   (pravidlo POC-1).

Jinak je výsledek `coincidental` (peer se připojil sám nebo se síť vrátila sama) nebo `unknown`.
Do učení POC-2 smějí vstupovat jen připsané výsledky. **[N]** Okna (30 s / 15 s) jsou předpoklady,
které je potřeba ověřit proti exportům z hardwaru.

## 5. Uchovávání

| Data | Kde | Jak dlouho |
|---|---|---|
| Kruhový buffer událostí (včetně id incidentů) | paměť | 200 událostí, po dobu běhu procesu (jako dnes) |
| Otevřený incident (`OutageSummary` + časy fází) | persistentně | do uzavření; při dalším startu označen `app_restarted` (jako dnes) |
| Uzavřené incidenty | persistentně | posledních 20 pro každý peer **a** nejvýš 30 dní; smazány při zapomenutí (jako dnes) |
| Živý stav peeru (`peers[]`) | paměť | po dobu běhu procesu |
| Zkušenosti pro učení (POC-2, pokud by se zapojil) | persistentně | ≤ 200, poločas 14 dní (návrh POC-2) |

Žádné nové úložiště: stejné klíče SharedPreferences / UserDefaults, jen JSON pole místo jednoho
objektu.

## 6. Pravidla soukromí a bezpečnosti (principy beze změny, jen výslovně)

- **Nikdy:**
  - IP adresy, hostnamy, SSID / BSSID, MAC adresy;
  - obsah ani názvy notifikací, schránky a souborů;
  - telefonní čísla, jména kontaktů, ID účtů;
  - klíčový materiál ani otisky klíčů.
- **Povoleno:**
  - tokeny z pevných slovníků (`LinkReason`, pravidla rozhodování, *druh* a *počet* adres);
  - délky, počty, časy;
  - 8znakový prefix device id (pseudonymní);
  - názvy funkcí.
- Každé nové pole musí pocházet z enumu nebo být číslo. Sanitizér `token()` (`[a-z0-9_.-]`, ≤ 64)
  zůstává poslední obrannou linií, ne hlavní.
- Export zůstává ruční, spouští ho uživatel. Persistovaná historie patří k důvěryhodnému peeru a
  maže se spolu s ním.
- Testy musí ověřovat, že nová pole neobsahují adresy ani obsah (rozšířit `LinkDiagnosticsTest`).

## 7. Pořadí (každý krok je použitelný sám o sobě)

1. **Commit V1 po hardwarovém testu** (FINAL_REPORT §6.1). Předtím opravit text u tlačítka exportu (§2).
2. `lastReceivedAt`, `by` (own_dial / inbound), `firstTrafficAt` v `OutageSummary` → skutečný čas
   detekce a přiřazení (08, „nejmenší krok“).
3. Id incidentu u událostí + historie 20 + limit 30 dní.
4. Pole z discovery (`lastDiscoveredAt`, druh a počet adres) + `trust/identity_mismatch`.
5. Potvrzený resync funkcí (nejdřív notifikace a média na Androidu, pak protějšek na Macu).
6. Záznamy rozhodnutí, až bude existovat stínový Health Engine (07 §8). Jeho rozhodnutí budou
   prvním zdrojem.

Kroky 2–4 jsou jen diagnostika (žádná změna chování ani drátu). Krok 5 může potřebovat malé
potvrzení „resync hotový“. **Než se navrhne jakákoli změna drátu, ověřit, jestli to už z
existujících zpráv nevyplývá.**

## 8. Otevřené otázky
- Stačí 200 událostí v paměti na jeden incident s dlouhým výpadkem? (Omezení na každé desáté
  opakování by to mělo držet malé. **[N]**, ověřit na hardwaru.)
- Má Mac dostat události `net/*` před opravou `NWPathMonitor` (02), nebo spolu s ní? Nejdřív jen
  logovat je levnější a odpovídá to principu „nejdřív diagnostika“.
- Dá se „první provoz po ověření“ vzít z `lastReceivedAtMillis` bez nového háčku? **[N]** Spíš ano
  (aktualizuje se při každém čtení).
