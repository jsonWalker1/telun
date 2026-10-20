# MD-11 / 03 — Audit diagnostiky konektivity (před Diagnostics V1)

Jen ke čtení, 2026-10-12, základ `a568282`. Podklad pro Diagnostics V1 (viz `POC_LOG.md`, záznam 0).

## A. Co existovalo
1. **Systémový log** (logcat / `NSLog`):
   - podrobný, ale volný text (třídy výjimek jako `SocketTimeoutException`, `EHOSTUNREACH`);
   - `NSLog` je na pracovním Macu v unified logu `<private>`.
2. **`BridgeyDiagnostics`** (`diagnostics/android/BridgeyDiagnostics.kt`,
   `diagnostics/macos/BridgeyDiagnostics.swift`):
   - kruhový buffer 200 událostí v paměti (category / event / outcome);
   - ruční export (nastavení Androidu, na macOS „Export Diagnostics…“);
   - bez ID peeru, důvodu i délky;
   - ztratí se při restartu.
3. Všechno ostatní (poslední komunikace, pokusy, fáze) existovalo jen jako proměnné v paměti.

## B. Podle platformy
| Oblast | Android | macOS |
|---|---|---|
| Síť | `onLost` výchozí sítě zavře relace; NSD loguje „network available“ | nic |
| Discovery | snímek `presence` bez časů; stavy adresáře jen OFFLINE / CONNECTING / VERIFYING / CONNECTED | totéž |
| Transport | log `CONNECT failed <class>: <msg>`, „stream ended“, výjimka čtecí smyčky; v diagnostice jen `connection_started`, `transport/disconnected`, `protocol/session_failed` | log `TRANSPORT connection failed error=<NWError>`; podobná diagnostika + `local_network_denied` |
| Heartbeat | `lastReceivedAtMillis`, `heartbeatSupported` v paměti; bez času posledního pingu a bez RTT | totéž; bez záložního limitu |
| Relace | důvod jen jako text logu; `lastSeen` persistovaný při připojení; auth vs. transport vs. protokol jen podle textu logu | totéž |
| Reconnect | `reconnectAttempts` v paměti; v diagnostice jen `reconnect/scheduled`, `reconnect/attempt` | totéž |
| Funkce | logy cílů notifikací a médií; diagnostika přenosů; Photo Sync nic | logy; diagnostika notifikací a přenosů |

## C. Chybějící informace (tehdy)
- snímek sítě na začátku výpadku;
- `lastDiscoveredAt` pro každý peer;
- strukturovaný výsledek spojení a důvod odpojení;
- časy ping/pong;
- začátek, konec, délka, pokusy a výsledek výpadku;
- detekce opakovaných selhání;
- čas resyncu funkcí;
- stav „transport běží, funkce stojí“;
- persistence přes restart;
- události o pádu listeneru.

## D. Navržený minimální model (implementovaný jako Diagnostics V1)
- **Okamžitý stav pro každý peer** (v exportu): fáze, `lastReceivedAgeMs`, `lastDiscoveredAt`,
  pokusy, otevřený výpadek, poslední odpojení, poslední výsledek spojení.
- **Strukturované události** (schéma 2, volitelné `peer`):
  - `link/outage_started`;
  - `link/connect_failed` (první, při změně, každé desáté);
  - `link/recovered` (`durationMs`, `attempts`);
  - `link/listener_down`;
  - `net/path_changed` / `net/link_changed`;
  - `feature/resynced`.
- **Dlouhodobě:** jen souhrn posledního výpadku pro každý peer, persistovaný (SharedPreferences /
  UserDefaults).
- **Klasifikátory** jako čisté funkce se stejným významem na obou platformách. Žádné IP, BSSID ani
  obsah.

## E–F. Plán a testy (jak byly navrženy)
**Plán:**
1. Klasifikátory + události výpadku.
2. Export pro každý peer + pole `peer`.
3. Persistovaný poslední výpadek.
4. Logování pádu listeneru, sítě a probuzení na Macu a změn linky na Androidu (jen logování).
5. Události resyncu funkcí.

**Testy:**
- unit: klasifikace, stavový automat výpadku, export;
- integrační na loopbacku: refused, timeout, peer zavřel, heartbeat, délka obnovy;
- hardware: Wi-Fi vypnout a zapnout, roaming, zabít aplikaci na Macu, `pmset sleepnow`, dvě instance
  na M4, výpadek + restart aplikace.
