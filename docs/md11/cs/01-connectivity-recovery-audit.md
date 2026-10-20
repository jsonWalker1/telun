# MD-11 / 01 — Audit konektivity a obnovy (+ srovnání s konkurencí)

Audit jen ke čtení, 2026-10-12, základ `a568282`.

Štítky:
- **[code]** doloženo implementací;
- **[test]** pokryto testy;
- **[hyp]** potřebuje běžící aplikaci / hardware;
- **[unknown]** neznámé.

## A. Shrnutí
- **Dnes funguje [code]:**
  - nekonečný reconnect s backoffem 1→2→4→…→30 s + jitter, rotace endpointů;
  - heartbeat 10 s, mrtvé po 30 s (Android má navíc 90 s záložní limit bez dohodnutého heartbeatu);
  - samooprava Android NSD:
    - nový cyklus listeneru, opakování 2/5/15/30/60 s;
    - restart při Wi-Fi `onAvailable`;
    - držený MulticastLock;
  - Android zavírá relace při `onLost` výchozí sítě;
  - na pozadí:
    - foreground služba (`connectedDevice`), `START_STICKY`, start po bootu;
    - wake/Wi-Fi lock během připojení;
    - žádost o výjimku z optimalizace baterie;
  - resync funkcí po nové relaci:
    - notifikace, média, telemetrie, nové prohledání fotek;
    - soubory se přeruší, opakování je ruční.
- **Testováno [test]:**
  - čisté funkce (backoff, heartbeat, debounce ztráty sítě);
  - `connectWithTimeout` na loopbacku;
  - reconnect planner a rotace endpointů;
  - izolace relací;
  - stav funkcí po reconnectu.
  - **Žádný automatický test** skutečné ztráty sítě, změny IP, uspání a probuzení, Doze ani
    polootevřených socketů.
- **Cesty vyžadující restart [code]:**
  1. Android listener trvale umře po selhání `accept()`. Smyčka `acceptConnections` v
     `DeviceCore.kt` skončí přes `break` a `start()` se vrátí hned, protože `acceptJob != null`.
  2. macOS `NWListener` ve stavu `.failed` se jen zaloguje (`startListener` v `Pairing.swift`).
  3. macOS Bonjour `didNotSearch` se jen zaloguje (`Discovery.swift`).

## B. Mapa architektury
- **Android:** Wi-Fi/OS → `NsdDiscoveryService` → `DeviceRegistry.presence` (endpointy podle TXT
  `id`) → `ReconnectPlanner.discoveryDialTargets` (vytáčí nižší deviceId) → `dial` /
  `acceptConnections` → `handle` (čtecí smyčka, handshake, heartbeat) → `PeerSessionManager` →
  `PeerLifecycle` → funkce.
- **macOS:** síť → `BonjourDiscovery` (`NetServiceBrowser`) → `registry.presence` (host =
  hostname) → `connectTrustedPeersIfNeeded` (nižší id) **a** `scheduleReconnect` (vždy, se
  záložními `lastEndpoints`) → `NWConnection` / `NWListener` → `Session` → heartbeat →
  `PeerLifecycle`.

| | Android | macOS |
|---|---|---|
| Reakce na síť | `onLost` výchozí sítě zavře relace; Wi-Fi `onAvailable` restartuje NSD | žádná (chybí `NWPathMonitor`) |
| Uspání / probuzení | wake/Wi-Fi lock během připojení | žádné (chybí `didWakeNotification`) |
| Heartbeat bez podpory | 90 s záložní limit | nikdy nevyprší |
| Kdo vytáčí po pádu | jen nižší id (planner) | vždy (`scheduleReconnect`) |
| Endpoint | první IP z `hostAddresses` | mDNS hostname |
| Discovery API | NsdManager + samooprava | `NetServiceBrowser` (zastaralé, náhrada `nw_browser_t`) |

## C. Tabulka vrstev (L1 → aplikace)
| Vrstva | Dnes | Detekce | Obnova | Mezery |
|---|---|---|---|---|
| L1/L2 Wi-Fi | Android callbacky; Mac nic | Android `onLost` / `onAvailable` (roaming se stejným `Network` se nehlásí) | zavření + restart NSD | žádná reakce na změnu vlastností linky; Mac nic |
| L3 IP | Android IP z mDNS; Mac hostname | jen chyba spojení (tehdy neklasifikovaná) | rotace endpointů, backoff | chybělo rozlišení EHOSTUNREACH / timeout / refused (doplněno v Diagnostics V1); zastaralá IP až do `onServiceLost` |
| L4 TCP | Android keepalive, 10 s read timeout, 5 s connect timeout; Mac výchozí `NWConnection` | heartbeat 30 s; Android `onLost`; Mac `.failed` | `endSession` → reconnect | Mac: chybí connect timeout (jen 8 s na handshake), chybí viability / better-path; mrtvé listenery |
| Discovery | samooprava NSD / Bonjour | lost / remove | Android restart + opakování; Mac nic | Android bez presence nevytáčí; Mac vytáčí zastaralé `lastEndpoints` |
| Core / relace | handshake, jedna relace na zařízení, nižší id rozhoduje | timeout handshaku (Android 30 s, Mac 8 s), heartbeat | reconnect, deduplikace | signály sítě backoff nikdy neresetují; chyběl důvod a délka výpadku (tehdy) |
| OS / životní cyklus | FGS, boot, výjimka z optimalizace baterie | — | proces zůstává | Mac ignoruje uspání a probuzení; heartbeat používá `DispatchTime` vs `Date`, takže první tik po probuzení relaci shodí |
| Aplikace | srovnání stavu funkcí přes `PeerLifecycle` | — | resync | chybí signál „transport běží, ale funkce stojí“ |

## D. Matice selhání (výběr)
| Scénář | Současné chování | Automaticky? | Priorita |
|---|---|---|---|
| Wi-Fi vypnout a zapnout (Android) | `onLost` zavře, restart NSD, planner vytočí | ano | — |
| Reasociace / roaming se stejným `Network` (11. 10.) | heartbeat po 30 s, backoff až 30 s | ano, pokud síť funguje; 11. 10. nefungovala | **vysoká** |
| Změna sítě / IP Macu | Mac nic nezjistí; telefon vytáčí starou IP až do aktualizace mDNS | neznámé | vysoká |
| Uspání / probuzení Macu | relace spadne na heartbeatu; další pokus po backoffu | ano, pomalu | střední |
| Android Doze | locky jen během připojení; FGS | neznámé | střední |
| Selhání Android listeneru | trvalé | **ne** | **vysoká** |
| Mac listener `.failed` | jen log | **ne** | **vysoká** |
| Mac `didNotSearch` | jen log | **ne** | střední |
| Polootevřený socket | heartbeat 30 s (Mac jen s podporou) | ano | nízká |
| AP isolation / firewall | nekonečné opakování bez důvodu | ne (dá se jen diagnostikovat) | střední |
| LAN v pořádku, internet ne | na internetu nezávisí | ano | — |

## E. Mezery v diagnostice (tehdy, částečně uzavřeno Diagnostics V1)
Nešlo rozlišit:
- „síť nejde“ vs. „peer nedostupný“ vs. „problém procesu“;
- selhání discovery vs. selhání TCP.

Chyběly:
- důvod odpojení pro každý peer;
- délka výpadku;
- počet pokusů do úspěchu;
- doba obnovy funkcí.

## F. Historické hypotézy
| Hypotéza | Stav |
|---|---|
| Změna BSSID při roamingu rozbije TCP | neověřeno; výpadek 11. 10. následoval po reasociaci (`CTRL-EVENT-CONNECTED` + `ConnectivityService: BUG`), příčinná souvislost nedokázána |
| Obnova mDNS závisí na MulticastLock | lock se drží po celou dobu běhu aplikace, nejde o chybějící mechanismus |
| Doze zdržuje heartbeat | zmírněno wake/Wi-Fi lockem během připojení + FGS; znovu neměřeno |
| Účinnost backoffu | správný, ale ignoruje signály sítě |
| Mac nereaguje na cestu sítě ani probuzení | potvrzeno |
| 11. 10.: žádný Mac nedostupný, adb nefungovalo, restart to spravil za ~9 s | nerozhodnuto: selhaly oba směry i adb (pravděpodobně úroveň zařízení / sítě); načasování restartu může být náhoda |

## Srovnání s konkurencí (zdroje ověřeny 2026-10-12)
- **Apple (zdokumentováno):**
  - Handoff potřebuje Bluetooth + Wi-Fi + stejný Apple účet, odemčené zařízení v blízkosti
    ([Apple](https://support.apple.com/en-us/102426));
  - párování přes BLE mimo pásmo přes APNs, reklamy AES-256-GCM, větší data přes TLS na Wi-Fi
    ([Handoff security](https://support.apple.com/guide/security/handoff-security-secf78dbe639/web));
  - AirDrop: BLE + P2P Wi-Fi s TLS;
  - vývojářská API: `NWConnection.betterPathUpdateHandler`, `viabilityUpdateHandler`,
    `NWPathMonitor`, `NSWorkspace.didWakeNotification`.
- **Microsoft (zdokumentováno):**
  - Phone Link preferuje stejnou důvěryhodnou Wi-Fi a umí přejít na mobilní data;
  - při potížích žádá uživatele, aby vypnul optimalizaci baterie a AP isolation
    ([řešení potíží](https://support.microsoft.com/en-us/windows/apps/phonelink/troubleshooting-the-phone-link));
  - API: `NetworkStatusChanged`, `INetworkListManagerEvents` (`SUBNET` / `LOCALNETWORK` /
    `INTERNET`), `PBT_APMRESUMEAUTOMATIC`.
- **Android / Google:**
  - výchozí síť se může kdykoli změnit; `Network` umí navázat sockety
    ([Android](https://developer.android.com/develop/connectivity/network-ops/reading-network-state));
  - Doze pozastavuje síť a ignoruje wake locky kromě aplikací s výjimkou
    ([Doze](https://developer.android.com/training/monitoring-device-state/doze-standby)).
- **Neveřejné:** vnitřní obnova Handoffu, Universal Clipboard, AirDropu a Phone Linku.
- **Top 5 pro Bridgey:**
  1. diagnostika pro každý peer + klasifikace chyb;
  2. samorestart listeneru a Bonjour;
  3. Mac `NWPathMonitor` + probuzení jako spouštěče;
  4. Android reakce na změnu vlastností linky + reset backoffu (`bindSocket` jen podle důkazů);
  5. diagnóza pro uživatele (izolace, baterie).
