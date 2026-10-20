# MD-11 / 06 — Research: volitelný cloud fallback pro základní kontinuitu

Jen research, zdroje ověřeny 2026-10-13.

Štítky:
- **[F]** fakt;
- **[D]** doporučení;
- **[H]** hypotéza.

## 1. Co je technicky možné
- **[F] FCM:**
  - Android, iOS a web, **ne macOS** ([platformy Firebase](https://firebase.google.com/docs/ios/learn-more));
  - payload 4096 B; TTL 0 až 4 týdny;
  - nejvýš 4 sbalitelné klíče a 100 čekajících nesbalitelných zpráv na zařízení;
  - vysoká priorita se doručuje okamžitě i v Doze
    ([typy](https://firebase.google.com/docs/cloud-messaging/customize-messages/set-message-type),
    [sbalitelné](https://firebase.google.com/docs/cloud-messaging/customize-messages/collapsible-message-types),
    [priorita](https://firebase.google.com/docs/cloud-messaging/customize-messages/setting-message-priority)).
- **[F] APNs:**
  - 4 KB; `apns-expiration`; `apns-collapse-id` (≤ 64 B); priorita 10/5/1;
  - potřebuje provider server s tokenem `.p8` nebo certifikátem
    ([APNs](https://developer.apple.com/documentation/usernotifications/sending-notification-requests-to-apns));
  - push na pozadí „dva nebo tři za hodinu“, doručení není zaručené (zdokumentováno pro
    iOS/watchOS, [na pozadí](https://developer.apple.com/documentation/usernotifications/pushing-background-updates-to-your-app));
  - **[H]** chování na macOS.
- **[F]** Obojí potřebuje přihlašovací údaje serveru, takže si zařízení push nemůžou posílat přímo.
- **[F kód]** Klíče identity Bridgey jsou jen podpisové (AndroidKeyStore `PURPOSE_SIGN`, na Macu
  P-256 Signing). E2E kanál přes cloud proto potřebuje samostatný klíč pro každý pár, vyměněný přes
  důvěryhodnou lokální relaci (**nová zpráva protokolu**).

## 2. První funkce
1. Stav peeru („telefon je dostupný přes cloud, ne lokálně“, naposledy viděn, baterie).
2. Důležité notifikace ve zkrácené podobě (metadata; obsah jen volitelně a E2E).
3. Vyzvánění příchozího hovoru (jen zobrazení).
4. Volitelné vzdálené „najít zařízení“.

Později nebo nikdy přes cloud: odpovědi, ovládání hovorů, schránka, soubory, sdílení obrazovky, KVM,
Remote Start, změny párování a nastavení.

## 3. Backend
- Minimální relay je nevyhnutelný (přihlašovací údaje FCM + APNs; Mac FCM nemá).
- Registrace zařízení vázaná na podpis klíčem identity Bridgey + token z párování, ne jen na Google
  účet.
- Fronta a deduplikace jen tehdy, pokud půjdeme dál než k push.
- **[H]** APNs pro náš build mimo App Store (provisioning s push capability).

## 4. Architektura a hranice [D]
```
Health Engine (lokální, běží vždy)
  LOCAL_OK → lokálně
  SUSPECT → jen lokální obnova (probe), žádný cloud
  DEAD (ověřené) + ochranná lhůta → CLOUD_FALLBACK: povolené funkce, E2E; lokální obnova běží dál
  RECOVERED_VERIFIED → zpět na lokál + srovnání stavu
```
- **Důvěra jen od Bridgey:** každá cloudová zpráva je podepsaná klíčem identity odesílatele a
  šifrovaná klíčem páru. Relay ani Google účet nic neopravňují.
- **Žádná tichá eskalace:** povolení cloudu pro každou funkci a každé zařízení se uděluje lokálně,
  výchozí stav je vypnuto.
- **Deduplikace a pořadí:** `messageId`, sekvence odesílatele, `expiresAt`; příjemce drží množinu
  už viděných zpráv přes obě cesty.
- **Návrat na lokál:** jen po ověřeném provozu; potom srovnání stavu a zneplatnění cloudové fronty.
- **Bez LAN i bez cloudu:** omezený režim, „offline od …“, zastaralý stav funkcí, žádné akce naslepo.
- **Jen lokálně:** párování a důvěra, soubory, schránka (výchozí), sdílení obrazovky, KVM, Remote
  Start, nastavení.

## 5. Rizika
- provoz relaye, GDPR, metadata;
- kompromitace účtu nebo relaye může zprávy zahodit nebo zdržet (bez klíčů je nepodvrhne);
- ukradený push token = jen šum;
- replay řeší id / sekvence / expirace (posun hodin);
- spolehlivost doručení (limity Applu na pozadí, **[H]** baterie u Samsungu);
- falešný failover jen kvůli pomalosti;
- změna protokolu kvůli výměně klíčů.

## 6. Plán malých POC
| # | Cíl | Backend |
|---|---|---|
| C1 | S23 dostane FCM s vysokou prioritou v Doze / při omezeních Samsungu; změřit latenci | minimální relay |
| C2 | Bridgey build na M4 dostane APNs alert + push na pozadí | relay + `.p8` |
| C3 | E2E podepsaná obálka + deduplikace přes dvě cesty (čisté unit testy) | žádný |
| C4 | Rozhodnutí Health Engine o failoveru (simulace, staví na POC-1) | žádný |

Pořadí: nejdřív C3 + C4, potom C1 + C2.
