# MD-11 / 05 — Research: Spotify Connect (discovery, identita, konektivita)

Jen research, zdroje ověřeny 2026-10-13.

Štítky:
- **[F]** zdokumentovaný fakt;
- **[C]** náš závěr;
- **[H]** hypotéza.

## 1. Jak Spotify Connect funguje (doklady)
- **[F] Dvě cesty discovery:**
  - Lokální ZeroConf: mDNS `_spotify-connect._tcp`, TXT `CPath=<path>`, potom HTTP `getInfo`,
    které vrátí `deviceID`, `remoteName`, `publicKey`, `version`, `availability`, …
    ([ZeroConf API](https://developer.spotify.com/documentation/commercial-hardware/implementation/guides/zeroconf)).
  - Přes účet: zařízení přihlášené ke stejnému účtu se objeví i bez funkčního ZeroConf
    ([Connect Basics](https://developer.spotify.com/documentation/commercial-hardware/implementation/guides/connect-basics)).
- **[F] Inzerované ≠ dostupné:**
  - FAQ zvlášť rozlišuje tři chyby: „neinzeruje správně přes mDNS“, „HTTP server nepřijímá požadavky
    na inzerované IP“, „neplatné getInfo“.
  - Při více adresách (IPv4 + IPv6) aplikace zkusí obě a použije první, která funguje
    ([FAQ](https://developer.spotify.com/documentation/commercial-hardware/implementation/faqs)).
- **[F] Vrstvy identity:**
  - účet (`userName` + šifrovaný `blob` v `addUser`);
  - zařízení (`unique_id`, např. MAC adresa; musí zůstat stabilní přes restarty, jinak uložené
    přihlašovací údaje přestanou platit);
  - endpoint (IP z mDNS);
  - aktivní zařízení (hraje jen zařízení, které dostalo `kSpPlaybackNotifyBecameActive`; ve Web API
    `is_active`).
  - Device id ve Web API je „do jisté míry trvalé … bez záruky“
    ([devices](https://developer.spotify.com/documentation/web-api/reference/get-a-users-available-devices)).
- **[F] Přihlášení:**
  - před odpovědí na `addUser` nejdřív potvrdit přihlášení;
  - persistovat jen výsledný `credentials_blob`;
  - po restartu se přihlásit s ním.
- **[F] Události spojení:**
  - `kSpConnectionNotifyDisconnect`, `Reconnect`, `TemporaryError`, `LoggedIn`, `LoggedOut`
    ([API reference](https://developer.spotify.com/documentation/commercial-hardware/implementation/reference/3.199));
  - každá ZeroConf odpověď nese `status`, `statusString`, `spotifyError`, `responseSource`.
- **Neveřejné:** časy a backoff reconnectu přes cloud, zpracování změny IP uprostřed relace, jak dlouho
  zůstává zmizelé zařízení v seznamu.

## 2. Rozdíly oproti Bridgey
| Oblast | Spotify [F] | Bridgey [kód] |
|---|---|---|
| Objevené vs. dostupné | HTTP kontrola po mDNS; tři druhy chyb | presence = snímek mDNS; stav „objevené, ale nedostupné“ chybí |
| Víc adres | zkouší všechny, vyhrává první | Android bere `hostAddresses.firstOrNull()`; Mac vytáčí hostname |
| Mimo LAN | přes cloud (stejný účet) | jen LAN (záměrně) |
| Identita | stabilní `unique_id` | silnější: připnutý klíč pro každé `deviceId`, nesoulad se odmítne |
| Původ chyby | `responseSource`, `spotifyError` | `LinkReason`, bez původu |
| Dočasná chyba vs. odpojení | oddělené | jen odpojení (SUSPECT existuje v POC-1) |
| Aktivní zařízení | `is_active` | cílový Mac pro každou funkci (MD-9/10) |

## 3–4. Co převzít a kam
| Vrstva | Položka |
|---|---|
| Core / konektivita | zkoušet všechny inzerované adresy (vyhrává první); zahazovat zastaralé endpointy; držet identitu oddělenou od endpointu |
| Diagnostika | `lastDiscoveredAt` / `lastReachableAt`; druh a počet adres (bez adres samotných); původ chyby lokální / peer / síť; krátká historie incidentů (posledních N); dočasná chyba vs. odpojení |
| Health Engine | SUSPECT vs. DEAD, probe, alternativní adresa / restart discovery, skóre zdraví |

## 5. Hlavní příležitosti
1. Zkoušet na Androidu všechny inzerované adresy.
2. Stav „objevené, ale nedostupné“.
3. Historie incidentů s původem chyby a druhem adresy.

## 6. K ověření
- **[H]** Hlásí Android NSD pro Macy víc adres (IPv4/IPv6, link-local)?
- **[H]** Závodí `NWConnection` s hostname u nás mezi adresami (Happy Eyeballs)?
- Pozorování Spotify zvenku na vlastních zařízeních (`dns-sd -B _spotify-connect._tcp`, `getInfo`,
  čas znovuobjevení po vypnutí a zapnutí Wi-Fi). Je to jen pozorování, ne důkaz o vnitřku.
- Jak často se po roamingu použije zastaralý endpoint (Diagnostics V1 + druh adresy).
