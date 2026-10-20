# MD-11 / 02 — Ověření 1: listenery a síťový životní cyklus na macOS

Jen ke čtení, 2026-10-12, základ `a568282`.

## A. Android listener — potvrzeno; vysoká jistota (chování), nízká (četnost)
- `PairingCoordinator.start()` + `acceptConnections()` (`DeviceCore.kt`): při `IOException`
  z `accept()` na otevřeném socketu nastaví `onFailure` jen `failureMessage` a zavolá
  `refreshState()`. Smyčka skončí přes `break` a `ServerSocket` zůstane otevřený v `server`.
- `acceptJob` (rodičovská korutina) doběhne, ale nikdy se nevynuluje. `start()` kontroluje
  `acceptJob != null` (ne `isActive`), takže se listener nikdy znovu nespustí.
- Jediná obnova: uživatel Bridgey vypne a zapne (`disableBridgey` → `pause()` vynuluje,
  `enableBridgey` → `start()`), nebo restart procesu. `start()` se volá jen z `enableBridgey()`.
- Aplikace běží dál bez listeneru a NSD dál inzeruje port 42458.
  - Fatální je to jen tehdy, když má telefon vyšší deviceId (vytáčí jen nižší id).
  - Současný S23 má nižší id než oba Macy.
- Kdy `accept()` na otevřeném socketu vyhodí výjimku, z kódu určit nejde (server nemá
  `soTimeout`; jde o systémové chyby jako vyčerpání file descriptorů).
  - Test `MultiDeviceCoreTest.concurrentAcceptServesSeveralPeersAtOnce` pokrývá jen zdravou cestu.
- **Další krok:** supervisor listeneru. Při selhání listener zavřít a po backoffu vytvořit znovu;
  `start()` má kontrolovat `isActive`.

## B. macOS listener — potvrzeno
- `startListener()` se volá jednou z `init`.
  - Stav `.failed` vede jen na `NSLog`: žádné `cancel()`, žádné nové vytvoření, žádný
    `failureMessage`; mrtvý listener zůstane v `self.listener`.
  - Chyba při vytvoření nastaví `failureMessage`, ale nikdy se neopakuje.
- Odchozí spojení dál fungují, příchozí ne; Bonjour dál inzeruje 42458.
- Více listenerů:
  - v jednom procesu ne;
  - **mezi procesy ano**: dev build vedle `/Applications/Bridgey.app` nemůže obsadit 42458
    (pravděpodobně `EADDRINUSE`, odvozeno). Jen se to zaloguje a oba inzerují.
  - Žádné testy.
- **Další krok:** při `.failed` listener zrušit a s backoffem vytvořit znovu; „port obsazen“ (druhá
  instance) hlásit zvlášť.

## C. Síťový životní cyklus na macOS — potvrzeno, že chybí
- V `macos/Sources`, `features/*/macos` ani `platform/macos` není `NWPathMonitor`,
  `didWakeNotification`, `willSleep` ani `IORegisterForSystemPower`.
- Změna sítě: `NWConnection` přejde do `.failed` / `.cancelled` → `endSession` +
  `scheduleReconnect`. Bonjour se nerestartuje.
- Uspání a probuzení:
  - heartbeat běží přes `DispatchQueue.main.asyncAfter` (DispatchTime se ve spánku zastaví), ale
    `lastReceivedAt` je `Date`;
  - první kontrola po probuzení (≤ 10 s) proto relaci nechá vypršet;
  - pokus o reconnect přijde za ~1 s, pokud se počítadla vynulovala, nebo až za 30 s, pokud pokusy
    během spánku selhaly.
- Endpointy: když je presence prázdná, `scheduleReconnect` se vrací k `lastEndpoints`. Hostnamy
  Androidu se ale mění (`Android_44IZTVGW.local` 10. 10. vs `Android_N4I1A4YB.local` 11. 10.).
- **Přidat jen `NWPathMonitor` / `didWake` nestačí.** Handler musí:
  - restartovat browse;
  - zrušit `reconnectWork`;
  - vynulovat backoff;
  - vytočit známé peery;
  - nevěřit zastaralým `lastEndpoints`.
  Restart browse vyprázdní presence, takže záleží na pořadí kroků.

## D. Nejmenší testy
| Riziko | Unit | Integrační | Hardware |
|---|---|---|---|
| Android listener | falešný `ServerSocket`, který vyhodí výjimku → `onFailure` + konec smyčky; rozhodnutí supervisoru | loopback: vyvolat selhání, nový klient se připojí bez restartu procesu | vložení chyby v debug buildu + Mac se znovu připojí |
| Mac listener | čistá funkce „stav listeneru → akce“ | dva `NWListener` na jednom portu → `.failed` se pozná, po uvolnění restart | M4: spustit dev build a `/Applications` zároveň |
| Mac síť / probuzení | čistá funkce „událost → plán“ | ruční vyvolání handleru | `pmset sleepnow`, Wi-Fi Macu vypnout a zapnout, obnovení DHCP |

## E. Pořadí
1. Diagnostika (důvody pro každý peer, stav listeneru, na Macu zatím jen logování sítě a probuzení).
2. Supervisor listeneru na Androidu.
3. Supervisor listeneru na macOS.
4. Reakce Macu na síť a probuzení podle dat z kroku 1.
5. Android reakce na změnu vlastností linky / `bindSocket` podle dat z výpadků.
