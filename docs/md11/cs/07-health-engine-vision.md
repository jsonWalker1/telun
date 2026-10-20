# MD-11 / 07 — Research: Bridgey Health / Selfcare Engine + minimální cloud (produktová vize)

Jen research, 2026-10-13.

Štítky:
- **[F]** fakt;
- **[K]** stav kódu;
- **[D]** doporučení;
- **[H]** hypotéza.

## 1. Vize
Spojení, které:
1. pozná, že něco není v pořádku;
2. vysvětlí proč, srozumitelně („router nedovolí zařízením spolu mluvit“, „telefon šetří baterii“,
   „Mac spí“);
3. udělá jen bezpečné kroky;
4. ověří, že funkce znovu fungují (nejen socket);
5. se naučí, co pomáhá v prostředí daného uživatele, lokálně a bez účtu.

Diagnostika, automatická obnova a adaptivní učení jsou **tři schopnosti v různém stádiu**.
Existuje jen první, a ta je zatím necommitnutá.

## 2. Co máme a co chybí
| Oblast | Stav |
|---|---|
| Heartbeat, backoff reconnectu, samooprava NSD, Android `onLost` | [K] v produkci |
| Resync funkcí po reconnectu, `PeerLifecycle` | [K] v produkci (MD-9/10) |
| Diagnostics V1 | [K] implementováno, zrevidováno, necommitnuto, bez hardwarového testu |
| Rozhodovací logika POC-1 | [K] POC, 13 testů; potřebuje dva signály, které produkce nemá |
| Adaptivní učení POC-2 | [K] POC, 16 testů; přínos jen v simulaci s odhadnutými parametry |
| Časová osa / historie incidentů | chybí (jen poslední výpadek) |
| Objevené vs. dostupné, info o adresách, původ chyby | chybí |
| Samorestart listeneru, síť a probuzení na Macu | chybí (potvrzené cesty vyžadující restart) |
| Hardwarově chráněná identita (Secure Enclave / StrongBox) | chybí |
| Cloud | žádný |

## 3. Architektura [D]
- **Core / konektivita** provádí: vytočení (všechny adresy), probe, zavření, restart discovery,
  restart listeneru.
- **Diagnostika** zaznamenává:
  - časovou osu incidentu pro každý peer (objeven / dostupný / ověřený / funkce obnoveny);
  - důvody a původ;
  - akce a jejich výsledky.
- **Health Engine** rozhoduje:
  - deterministický stavový automat pro každý peer (POC-1);
  - jen povolené akce, limity pokusů, jeden běžící pokus;
  - úspěch = provoz po připojení + resync funkcí.
- **Adaptivní vrstva** jen řadí povolené akce podle ověřených výsledků (POC-2), se spolehlivostí.
  Bez dat platí výchozí pořadí. Oprávnění ani důvěry se nikdy nedotýká.
- **Funkce** hlásí „resync hotový“ a vlastní svůj stav.
- **Co je deterministické, co se učí:**
  - deterministické: bezpečnost, limity a backoff, definice úspěchu, povolená množina akcí;
  - naučitelné: pořadí a načasování bezpečných akcí;
  - AI: nanejvýš srozumitelné vysvětlení (stačí šablony), **ne v rozhodovací smyčce**.
- **Identita:** historie je vázaná na `deviceId` + připnutý klíč; reinstalace = nové zařízení a nová
  historie.

## 4. Minimální cloud
- **[F]** Push potřebuje relay (FCM není na macOS; pro Mac APNs; přihlašovací údaje serveru).
- **Telemetrie [D]:**
  - volitelná (opt-in), jen agregované počty: výpadky podle třídy důvodu, histogramy doby obnovy,
    verze aplikace a OS;
  - denní dávka;
  - žádná ID, IP, BSSID, obsah ani exporty;
  - uchování ~90 dní;
  - nikdy neřídí rozhodování.
- **Push [D]:** minimální, E2E šifrovaný klíčem páru, podepsaný identitou Bridgey. Relay vidí jen
  směrování a velikost.
- **Výpadek cloudu nemá lokální dopad.** Doručení přes cloud je samostatná událost a **nikdy
  neukončí lokální výpadek**.

## 5. Konkurenční příležitost
- **[F]** Microsoft po uživatelích chce, aby optimalizaci baterie a AP isolation řešili ručně
  ([Phone Link](https://support.microsoft.com/en-us/windows/apps/phonelink/troubleshooting-the-phone-link)).
  Apple vyjmenuje požadavky, ale sám nic nediagnostikuje ([Handoff](https://support.apple.com/en-us/102426)).
- **[F]** Intel Unison skončil 30. 6. 2025
  ([Android Central](https://www.androidcentral.com/apps-software/intel-unison-a-powerful-and-free-app-bridging-android-phones-and-pcs-is-shutting-down),
  [XDA](https://www.xda-developers.com/intels-discontinue-unison-app-in-june/)).
- **[D]** Odlišit se kombinací „lokální + bez účtu + vysvětlená a ověřená obnova“, ne vzdáleným
  ovládáním nebo synchronizací.
- **[H]** Konkurence automatickou diagnózu nedělá (vnitřek není veřejný).

## 6. Rizika a přehnaná očekávání
- „učení“ bez dat;
- problémy, které aplikace opravit neumí (síť na úrovni zařízení, AP isolation, šetření baterie):
  ty jen detekovat a vysvětlit;
- falešný úspěch;
- zbytečné zásahy;
- provoz cloudu;
- AI do rozhodovací smyčky nic nepřináší.

## 7. Pořadí
1. Hardwarový test + commit Diagnostics V1.
2. Doplňky diagnostiky (objevené / dostupné, druh adresy, původ, historie).
3. Oprava cest vyžadujících restart (listenery, všechny adresy).
4. Stínový Health Engine.
5. První nízkoriziková akce (probe) za přepínačem, změřit.
6. Adaptivní vrstva na skutečných datech.
7. Cloud: C3/C4, volitelná telemetrie, push (C1/C2).

## 8. První realistický POC — stínový Health Engine
- Jen Android, za dev přepínačem (výchozí vypnuto).
- Při každém tiku heartbeatu sestaví `LinkObservation` ze skutečného stavu a rozhodnutí zaloguje.
  **Nic neprovede.**
- Doplní dva chybějící signály: poslední odeslaný ping a provoz od připojení.
- Úspěch:
  - 0 doporučení „zavřít“ pro zdravé relace;
  - DEAD rozpoznané dřív než za 30 s tam, kde peer opravdu zmizel;
  - z exportu jde zrekonstruovat sled událostí.
- Scénáře: Wi-Fi vypnout a zapnout, roaming, zabít aplikaci na Macu, `pmset sleepnow`, 1 h běžného
  používání.

## 9. Positioning
| Tvrzení | Stav |
|---|---|
| „Funguje lokálně, bez účtu, bez cloudu“ | ověřitelné dnes |
| „Párování chráněné kryptografií na zařízení, potvrzené kódem na obou stranách“ | ověřitelné dnes |
| „Po ztrátě sítě se automaticky znovu připojí“ | částečně: existuje, časy nezměřené |
| „Řekne vám, proč spojení selhává“ | hypotetické (důvody se sbírají, uživatel je nevidí) |
| „Samoopravná kontinuita“ | hypotetické do kroků 4–5 + měření |
| „Naučí se, co ve vaší síti funguje“ | vize (jen simulace) |
| „Your devices. In sync. On their own.“ | vágní, slibuje autonomii, kterou nemáme; nedoporučeno |
| „Local by design. Cloud when useful.“ | silný princip; dnes poctivě jen „Local by design.“ |
