# MD-11 — Závěrečný report: konektivita, obnova spojení a Health Engine

Datum 2026-10-13 · větev `feature/multi-device` · základ `a568282` · **veškerá práce MD-11 je necommitnutá**.

## 1. Proč MD-11
11. 10. 2026 ztratil S23 spojení s Macy a obnovil se až po restartu aplikace. Uživatel to označil za
nepřijatelné a chtěl zjistit proč a opravit to: **nejdřív diagnostika, automatická obnova až na
základě zjištění**. MD-11 je tahle práce.

## 2. Stav
| Položka | Druh | Stav | Doloženo | Hardware |
|---|---|---|---|---|
| Diagnostics V1 | produkční kód (jen diagnostika) | implementováno, zrevidováno, nálezy z review opraveny | 16 Android + 17 macOS unit testů | **čeká** |
| POC-1 rozhodovací logika samoopravy | izolovaný POC | hotovo | 9 testů rozhodování + 4 testy na loopback socketech | netestováno |
| POC-2 adaptivní učení | izolovaný POC | hotovo | 16 testů včetně simulace | netestováno |
| Audity 01–03, 08 | jen čtení | hotovo | čtení kódu (odkazy na řádky) | — |
| Research 04–07 | jen čtení | hotovo | veřejná dokumentace (odkazy) | — |
| Identita a důvěra (09), časová osa incidentu (10), rozhodnutí a roadmapa (11) | jen čtení | hotovo | čtení kódu, testy znovu spuštěny 2026-10-13 | — |

Produkční kód žádný POC nevolá (ověřeno přes `git grep`). Nic nemění drátový protokol.

## 3. Co víme o výpadku (z kódu, zatím ne z naměřeného exportu)
Cesty, které můžou nechat peer odpojený až do restartu aplikace, nebo obnovu zpomalit:
1. **Mrtvé listenery** (Android accept smyčka, Mac `NWListener`) se znovu nespustí, takže
   příchozí spojení selhávají až do restartu (02). Diagnostics V1 teď loguje `link/listener_down`.
2. **macOS nemá žádný spouštěč při změně sítě ani při probuzení** (žádný `NWPathMonitor`, žádné
   zpracování probuzení). Spoléhá jen na backoff (02).
3. **Android používá jen první mDNS adresu** a drží endpoint až do `onServiceLost`. Může tak dál
   vytáčet zastaralý endpoint (01, 05, 08).
4. **`onLost` výchozí sítě zavře všechny relace**, i LAN relace, které možná dál fungují (riziko,
   potřebuje hardwarový test) (08).
5. **Detekce trvá 30–40 s**. Mac bez podpory heartbeatu peer nikdy neprohlásí za mrtvý (08).

Která z těchto příčin způsobila výpadek z 11. 10., je **neznámé**. Právě kvůli tomu existuje
Diagnostics V1: odpověď dá export z příštího výpadku.

## 4. Výsledky POC, poctivě
- **POC-1**: deterministický stavový automat pro každý peer (HEALTHY → SUSPECT → DEAD →
  RECOVERING → RECOVERED_VERIFIED / BLOCKED) s ochranou, aby běžel jen jeden pokus najednou.
  Rozhodnutí v testech sedí a třídy chyb socketů jsou skutečné (loopback). Produkci ale chybí dva
  vstupy, které potřebuje: čas posledního odeslaného probe a provoz od připojení.
- **POC-2**: Beta-Bernoulli učení pro každý kontext a strategii, konzervativní (dolní mez
  spolehlivosti, minimum důkazů, stárnutí, bezpečnost se nikdy neadaptuje).
  - V **simulovaném** roamingu se podíl obnov do 30 s zvedl z 38 % na 95 % (průměr 38,6 s → 7,8 s),
    ale 97 případů se zhoršilo.
  - Simulace restartů peeru nepřinesla zlepšení ani žádnou adaptaci.
  - **Tato čísla vycházejí z parametrů modelu, které jsme odhadli, ne z měření.** Neukazují, že
    restart discovery na S23 pomáhá.

## 5. Závěry z researche
- **Spotify Connect (05):**
  - „objevené“ neznamená „dostupné“;
  - zkoušet všechny inzerované adresy;
  - zaznamenávat, odkud chyba přišla;
  - oddělit dočasnou chybu od odpojení.
- **Cloud fallback (06):**
  - jde jen s vlastním relayem (FCM na macOS neexistuje, APNs potřebuje server);
  - E2E by vyžadovalo nový klíč pro každý pár, což je změna protokolu;
  - použít až po ověřeném DEAD, nikdy při SUSPECT;
  - je to pozdější fáze.
- **Google identita (04):**
  - nejdřív zpevnit lokálně (Secure Enclave / StrongBox, atestace);
  - přihlášení přes Google může být později volitelný signál při párování, nikdy základ důvěry.
- **Vize Health Engine (07):**
  - odlišuje nás „lokální, bez účtu, vysvětlená a ověřená obnova“;
  - AI do rozhodování nepatří;
  - poctivé tvrzení dnes je jen „Local by design.“
- **Kvalita rozhodnutí (08):**
  - umíme měřit délku obnovy, důvod a počet pokusů;
  - zatím neumíme měřit čas detekce, zbytečné pokusy, předčasná zavření, kdo spojení obnovil ani
    jestli se vrátily funkce.

## 6. Doporučené rozhodnutí a pořadí (čeká na schválení)
Podrobná roadmapa po oblastech (diagnostika, core, identita, Health Engine, cloud) s kontrolami a
otevřenými rozhodnutími je v `11-architecture-decisions-roadmap.md`. Tady je krátká verze.

1. **Diagnostics V1: hardwarový test, pak commit.**
   - Scénáře: Wi-Fi vypnout a zapnout; zabít aplikaci na Macu; `pmset sleepnow`; zabít aplikaci
     v telefonu během výpadku.
   - Porovnat exporty z S23, M4 a pracovního Macu.
2. **Malé doplňky diagnostiky** (pořád jen diagnostika):
   - ukládat `lastReceivedAt` s výpadkem;
   - kdo spojení obnovil (vlastní vytočení, nebo příchozí);
   - druh a počet adres;
   - objevený vs. dostupný;
   - potvrzený resync funkcí;
   - historie posledních N incidentů.
3. **Opravit cesty, které vyžadují restart**, jen ty, které kód už potvrzuje:
   - supervisory listenerů na obou platformách;
   - zkoušet všechny adresy na Androidu;
   - `NWPathMonitor` a spouštěč při probuzení na Macu;
   - řešení `onLost` výchozí sítě, až hardwarový test potvrdí riziko.
4. **Stínový Health Engine** (Android, dev přepínač):
   - počítá rozhodnutí POC-1 nad skutečným stavem a jen je loguje;
   - kritérium úspěchu: nikdy nedoporučí zavřít zdravou relaci.
5. **První nízkorizikovou akci** (probe) zapnout přes přepínač a změřit stav před a po.
6. **Adaptivní vrstvu (POC-2)** zavést až ve chvíli, kdy existují skutečné přiřazené zkušenosti.
7. **Cloud** (nejdřív C3/C4 offline, pak C1/C2) jen tehdy, když lokální vrstva nebude stačit.

Teď nedoporučeno: zapojit POC-2 do produkce, jakákoli práce na cloudu, přihlášení přes Google.

## 7. Otevřené otázky
- Co způsobilo výpadek z 11. 10.: zařízení, proces, nebo listener? Potřebujeme export z příštího
  výpadku.
- Zkrátí `restartNsd` na S23 obnovu po roamingu?
- Hlásí Android NSD pro Macy víc adres (IPv4 / IPv6 / link-local)?
- Zavře přepnutí výchozí sítě na mobilní data fungující LAN relaci?
- Dávají `NWPathMonitor` a probuzení na Macu použitelné spouštěče?

## 8. Mimo rozsah / beze změny
- KVM je zmrazené.
- Oprava notifikace hovoru z WhatsAppu: nezačato.
- Žádná změna drátového protokolu.
- Žádný nový event bus ani framework.
- `my-doc/` nedotčeno.
- `/Applications/Bridgey.app` nedotčeno.
