# MD-11 / 09 — Politika identity a důvěry

Audit + politika jen ke čtení, 2026-10-13, základ `a568282` (+ necommitnutá práce MD-11, která
kódu identity ani důvěry nesahá). Čísla řádků odpovídají současnému pracovnímu stromu.

Štítky:
- **[K]** současné chování doložené kódem;
- **[R]** bezpečnostní riziko nebo nedostatek;
- **[D]** doporučení;
- **[N]** neověřený předpoklad.

Google identitu a hardwarově chráněné klíče pokrývá `04-google-identity-research.md`; tady se na
ně jen odkazuje.

---

## 1. Vrstvy identity (co dnes existuje)

| Vrstva | Co to v Bridgey je | Kde |
|---|---|---|
| Uživatel | **nic**, Bridgey nemá pojem uživatele ani účtu | — |
| Účet (Google / Apple) | **nic**, nikde se nepoužívá | — |
| Device id | náhodné UUID, deklarované samotným zařízením, neodvozené z klíče | Android `BridgeyApplication.kt:51` (SharedPreferences `device_id`); Mac `DeviceCore.swift:37` (UserDefaults `deviceID`) |
| Klíč identity zařízení | P-256 **podpisový** klíč, vygenerovaný jednou na instalaci | Android `AndroidIdentity` (`PairingCoordinator.kt:3359`, alias AndroidKeyStore `bridgey.identity.p256.v1`, `PURPOSE_SIGN/VERIFY`, bez StrongBoxu, bez atestace); Mac `MacIdentity` (`Pairing.swift:3927`, generic password v Keychainu `dev.bridgey.identity` / `p256-signing-v1`, `AfterFirstUnlockThisDeviceOnly`, softwarový klíč, ne Secure Enclave) |
| Důvěra | připnutý klíč identity pro každé device id | Android `AndroidTrustRegistry` (`DeviceCore.kt:100`, SharedPreferences `bridgey.trust`); Mac `MacTrustRegistry` (Keychain `dev.bridgey.mac.trust` / `trusted-devices-v1`) |
| Klíč relace | ECDH pro každou relaci (čerstvý efemérní P-256 na obou stranách) → HKDF (salt = SHA-256(sessionId)) → `pairingKey`; AES-GCM pro všechny payloady | Android `Crypto.pairingMaterial` (`PairingCoordinator.kt:3274`); Mac `ProtocolCrypto.swift:8` |
| Přítomnost v síti | mDNS inzerát s **neověřenou** nápovědou device id, hostem a portem | Android `DevicePresence.group` (`DeviceCore.kt:65`); Mac `Discovery.swift` |
| Autorizace | přepínače funkcí: globální × pro zařízení; nové zařízení má **zapnuté** všechny funkce kromě Remote Start a KVM (opt-in) | Android `BridgeySettings.kt:45,63,183`; Mac `BridgeySettings.swift:177–183` |

**[K]** Vrstvy už jsou dobře oddělené:
- přítomnost nikdy nemění identitu (`recordConnection` aktualizuje jen metadata);
- důvěra je vázaná na device id + připnutý klíč;
- autorizace je samostatné úložiště nastavení;
- IP adresy ani hostnamy nikdy nejsou součástí identity.

## 2. Párování a autentizace (ověřený průběh)

1. Volající pošle `pairing.offer` (device id, jméno, efemérní klíč) a druhá strana odpoví
   `pairing.answer`. Obě odvodí `pairingKey` a 6místný kód (Android
   `PairingCoordinator.kt:2044–2078`, Mac `Pairing.swift:2046–2080`).
2. `authenticateOrPrompt` (Android `:2639`, Mac `:2851`):
   - pokud **tato strana** už má pro vzdálené device id připnutý klíč, potvrdí hned;
   - jinak ukáže kód („Codes match“, Android `MainActivity.kt:637`) a čeká na uživatele;
   - vždy jen jedno ověřování najednou.
3. `pairing.confirm` nese:
   - device id a klíč identity;
   - HMAC důkaz nad (relace, device id, klíč identity) s `pairingKey`;
   - ECDSA podpis transkriptu (`bridgey-auth-v1`, session id, obě device id, oba efemérní klíče).

   Příjemce ho odmítne při nesouladu s připnutým klíčem, špatném důkazu nebo špatném podpisu →
   `auth_error` (Android `:2079–2099`, Mac `:2081–2103`).
4. Obě strany potvrdily → `registry.remember` (odmítne přepsat device id na jiný klíč, Android
   `DeviceCore.kt:189`, Mac `DeviceCore.swift:121`) → relace CONNECTED.

**[K]** Reconnect už spárované dvojice zopakuje celý handshake s čerstvými efemérními klíči a
nevyžaduje uživatele. Každá strana prokáže, že vlastní svůj připnutý klíč identity, a podpis
transkriptu ho sváže s ECDH klíči této relace. Výsledkem je vzájemná autentizace a forward secrecy
pro každou relaci.

**[K]** Payloady (schránka, notifikace, soubory, média, funkce, příkazy) putují jen jako AES-GCM
`ciphertext` s `pairingKey`. `Message` nemá pole pro nešifrovaný payload
(`PairingCoordinator.kt:3206`). Zprávy funkcí se v rámci relace deduplikují podle `messageId`
(posledních 256, `:3067–3089`).

## 3. Zjištění

### F1 — Jednostranná důvěra a SAS ceremonie
- **[K]** Když připnutý klíč drží už jen jedna strana (druhá dala „Forget device“, byla
  přeinstalovaná nebo přišla o data), potvrdí strana s klíčem **automaticky**. Kód tak ukazuje jen
  druhá strana a není ho s čím porovnat.
- **[R]** Uživatel si zvykne mačkat „Codes match“ bez porovnání.
  - Aktivní útočník v LAN, který odpoví místo skutečného Macu (viz F4), si pak může nechat svůj klíč
    připnout v telefonu.
  - Vydávat se za telefon u Macu, který klíč telefonu pořád drží, útočník neumí.
- **[R]** Stejná výzva může přijít i nevyžádaně. Párování může kdykoli zahájit jakékoli zařízení
  v LAN, žádné párovací okno neexistuje. Pravidlo „jedno ověřování najednou“ spam omezuje, ale
  nezabrání mu.
- **[D]** Strana, která potvrzuje automaticky kvůli připnutému klíči, nemá nikdy dostat druhou
  stranu do výzvy jen s kódem.
  - Nejmenší oprava: vzdálená strana neukáže SAS, pokud uživatel nezahájil párování lokálně
    (výslovné okno „Přidat zařízení“). Nevyžádaná nabídka od neznámého zařízení se změní na
    notifikaci „Mac X se chce spárovat — otevřete Bridgey“ a párování začne odtud, s kódy na
    **obou** obrazovkách.
  - K tomu musí strana s připnutým klíčem ukázat svůj kód, když je druhá strana ve stavu ověřování.
- Jestli to vyžaduje zprávu protokolu, je potřeba zjistit před jakoukoli změnou. **[N]** Možná půjde
  s dnešním `pairing.cancel` a pravidlem v UI.

### F2 — Zapomenutí je jen lokální; odvolání se k peeru nedostane
- **[K]** `forget` lokálně odstraní důvěru, nastavení, záznam o výpadku, plán reconnectu i relaci
  (Android `PairingCoordinator.kt:529`, Mac `Pairing.swift:703`). Peer se nic nedozví.
- **[K]** Peer si připnutý klíč nechá a dál vytáčí:
  - Android vytáčí jen důvěryhodné peery s nižším id (`DeviceCore.kt:673`);
  - `scheduleReconnect` na Macu to zkouší vždy;
  - zapomenuté zařízení se tak může dál připojovat. Každé vytočení dorazí jako žádost o párování
    od neznámého zařízení → výzva podle F1.
- **[R]** „Forget“ tedy neznamená „tohle zařízení se ke mně už nedostane“, jen „zeptám se znovu“.
- **[R]** Ztracený nebo ukradený telefon má důvěru Macu, dokud ho uživatel nezapomene **na Macu**.
  Pro čistě lokální produkt přijatelné, uživateli to ale není nikde vysvětleno.
- **[D]** Lokální zapomenutí ponechat jako rozhodující. Bezpečnost nikdy nesmí záviset na tom, že
  peer poslechne.
- **[D]** Přidat deny-list „zapomenutých zařízení“ (device id + otisk klíče, žádný obsah, lokálně):
  - nabídky od nich se tiše zahodí, bez výzvy, dokud uživatel výslovně nespáruje znovu;
  - zastaví to smyčku výzev při reconnectu;
  - bez změny protokolu. **[N]** Ověřit, že to neblokuje legitimní nové spárování.
- **[D]** Volitelně později podepsané oznámení `trust.revoked`, aby peer přestal vytáčet. Je to
  rozšíření protokolu (potřebuje schválení) a jen zdvořilost, ne bezpečnostní kontrola.

### F3 — Smyčky při nesouladu připnutého klíče
- **[K]** Nesoulad se pozná a odmítne na obou stranách (`auth_error`).
- **[K]** Typické příčiny:
  - smazaná položka identity v Keychainu Macu, zatímco `deviceID` v UserDefaults přežilo:
    `MacIdentity` pak vytvoří nový klíč pod starým id. Ochrana R1 tomu brání jen při chybě čtení,
    ne při „položka nenalezena“;
  - skutečný pokus o vydávání se za jiné zařízení.
- **[R]** Odmítající strana dál plánuje reconnecty, takže se selhání opakuje po každém backoffu.
  Diagnostics V1 ukáže jen pokusy s `auth_error`.
- **[R]** Uživatel uvidí „Pinned identity changed“ (text chyby na Androidu) bez návodu. Jediná
  náprava je „Forget“ a znovu spárovat.
- **[D]** `IDENTITY_MISMATCH` brát jako BLOCKED pro daný peer (odpovídá BLOCKED v POC-1):
  - přestat ho automaticky vytáčet;
  - zaznamenat jednu diagnostickou událost `trust/identity_mismatch`;
  - říct uživateli, co zkontrolovat, a nabídnout „Spárovat znovu“.
  - Nový klíč nikdy nepřijímat automaticky.

### F4 — Nápovědy z discovery nejsou ověřené
- **[K]** Nápověda device id z mDNS rozhoduje, **komu volat**, nikdy **komu věřit**. Ověření vždy
  používá připnutý klíč.
- **[R]** Podvržený inzerát s id důvěryhodného peeru umí směrovat vytáčení na špatného hosta:
  - každé takové vytočení skončí `auth_error`, což může zdržet obnovu (dostupnost, ne důvěrnost);
  - Android používá jen první adresu (viz 08), což to usnadňuje.
- **[D]** Nechat, jak to je (návrh je správný). Řešit v rámci už plánované práce na konektivitě:
  - zkoušet všechny adresy;
  - rozlišit objevené vs. dostupné;
  - počítat `auth_error` pro každý endpoint, aby jeden špatný endpoint nezablokoval dobrý.

### F5 — Řídicí obálky v otevřeném textu
- **[K]** Některé řídicí zprávy nemají ciphertext a nejsou ověřené:
  - `heartbeat.*`, `pairing.cancel`;
  - `files.accept` / `files.rejected` / `files.cancel` / `files.cancel.ack`;
  - `clipboard.ack` / `clipboard.rejected`, `ping.ack`, `calls.rejected`.
  - `kind`, `sessionId` a `messageId` nejsou svázané s ciphertextem (bez AAD); uvádí to i komentář
    v `PairingCoordinator.kt:898–905`.
- **[R]** Nízké. Zneužití vyžaduje vkládání do TCP na cestě v LAN.
  - Dopad je omezený na zrušení nebo potvrzení přenosů, ukončení párování nebo udržení heartbeatu.
  - Žádný únik obsahu, žádné spuštění funkce.
- **[D]** Teď neměnit. Zapsat jako položku protokolu v2: ověřovat všechny řídicí zprávy a obálku
  vázat jako associated data AES-GCM. **Je to změna drátového protokolu a potřebuje schválení.**

### F6 — Hygiena klíčů v odvození
- **[K]** 6místný SAS se bere z prvních 4 bajtů stejného výstupu HKDF, který slouží jako
  `pairingKey`. Ten klíč se používá pro AES-GCM i pro HMAC důkaz.
- **[R]** Velmi nízké, ale není to čisté:
  - kód na obrazovce prozrazuje ~20 bitů klíče relace;
  - jeden klíč slouží dvěma primitivům.
- **[D]** Protokol v2: odvodit z PRK samostatné označené výstupy (SAS, šifrovací klíč, klíč pro
  důkaz). Mění drát, takže jen spolu s F5.

### F7 — Ukládání klíčů
- **[K]** Úložiště dnes:
  - identita Macu: softwarový klíč v Keychainu, jen pro toto zařízení, nesynchronizovaný. **[N]**
    Přenese se při obnově z Time Machine na jiný Mac? (`ThisDeviceOnly` by tomu mělo zabránit.)
  - identita Androidu: AndroidKeyStore bez StrongBoxu; `allowBackup="false"`
    (`AndroidManifest.xml:73`), takže se důvěra ani identita neobnoví z cloudové zálohy.
  - důvěra na Androidu: obyčejné SharedPreferences. Ukládají se jen **veřejné** klíče, takže víc
    záleží na integritě než na utajení; na nerootnutém zařízení je chrání sandbox aplikace.
- **[D]** Jako v 04, experiment E2: Secure Enclave / StrongBox. Nejlevnější skutečné zpevnění, bez
  změny protokolu, pokud formát klíče zůstane P-256.

### F8 — Výchozí oprávnění nového zařízení
- **[K]** Po potvrzení kódů dostane nové zařízení hned všechny globálně zapnuté funkce (notifikace,
  schránka, soubory, hovory, …). Jen Remote Start a KVM jsou opt-in. Přepínače pro jednotlivá
  zařízení existují (Android `MainActivity.kt:1016–1035`).
- **[R]** Princip „explicitní důvěra a oddělená autorizace“ je technicky splněný (oddělená
  úložiště), ale ve výchozím stavu důvěra znamená široké oprávnění.
- **[D]** Výchozí nastavení teď neměnit; je to UX a produktové rozhodnutí. Zapsat jako otevřenou
  otázku:
  - má nově spárované zařízení dostat jen bezpečný základ (baterie, ping, odkazy)?
  - mají citlivé funkce (notifikace, schránka, soubory, hovory) potřebovat jednorázové povolení
    pro každé zařízení?

### F9 — Zastaralé záznamy důvěry
- **[K]** Důvěra nemá expiraci.
  - `lastSeen` se ukládá (`recordConnection`), ale pro politiku se nepoužívá.
  - Přeinstalované Android zařízení se objeví jako **nové** (nové UUID + nový klíč); jeho starý
    záznam zůstane na Macu, dokud ho někdo ručně nezapomene.
- **[D]** Nic automaticky nemazat; důvěra nikdy nesmí potichu zmizet. Později v seznamu zařízení
  ukázat „naposledy viděno“ a „pravděpodobně nahrazeno“ (stejné jméno, starší záznam). To je UX,
  teď mimo rozsah.

## 4. Scénáře životního cyklu

| Scénář | Dnes [K] | Mezera / doporučení |
|---|---|---|
| Reinstalace Androidu / „Vymazat data“ | nové `device_id`; klíč v Keystore se **[N]** smaže s daty aplikace (při odinstalaci se to čeká, u „Vymazat data“ neověřeno); Mac vidí nové zařízení; starý záznam zůstane | F9; spárovat jako nové zařízení |
| Reinstalace aplikace na Macu (smazat jen aplikaci) | UserDefaults + Keychain obvykle přežijí → stejná identita **[N]** (na hardwaru neověřeno) | zdokumentovat |
| Ztracená položka v Keychainu Macu, `deviceID` zůstalo | nový klíč pod starým id → telefony navždy odmítají (`auth_error`), smyčka reconnectů | F3 |
| Nový Google / Apple účet na zařízení | žádný vliv: Bridgey účty nepoužívá | — |
| Kompromitované zařízení (malware s právy aplikace, root) | softwarové klíče jde použít nebo zkopírovat; na Androidu (root) jde změnit připnuté klíče | F7 (hardwarové klíče omezí kopírování, ne použití); uživatel musí zařízení zapomenout na peerech |
| Ztracené / ukradené zařízení | peer mu věří, dokud ho na peeru nezapomene; jen LAN omezuje dosah | F2: zdokumentovat „zapomeňte ho na ostatních zařízeních“ |
| Uživatel zapomene zařízení jen na jedné straně | druhá strana dál vytáčí → nevyžádaná výzva s kódem | F1 + F2 |
| Staré zařízení se po zapomenutí zkouší připojit | bere se jako neznámé zařízení → výzva k párování (nepřijme se potichu) | F2 deny-list |
| Vydávání se za zařízení s důvěryhodným id | odmítnuto (`IDENTITY_MISMATCH` / špatný podpis) | F3: zastavit smyčku, vysvětlit |

## 5. Cílový bezpečnostní model (politika)

1. **Identita zařízení** = device id + klíč identity, kořenem je klíč. Id je jen štítek; důvěra se
   nikdy neuděluje podle id, jména, IP, hostname ani účtu.
2. **Důvěra** vzniká jen vzájemným SAS potvrzeným uživatelem, s kódy viditelnými na obou
   obrazovkách a s párováním zahájeným lokálně. Nikdy se nepřepíše na jiný klíč a odstraňuje ji
   jen uživatel.
3. **Autorizace** je oddělená od důvěry: pro každé zařízení a funkci zvlášť; citlivé funkce
   potřebují výslovné povolení (rozhodnutí čeká, F8).
4. **Odvolání** je lokální a okamžité. Na zapomenuté zařízení se nikdy automaticky neptáme
   (deny-list). Upozornění peeru je jen zdvořilost.
5. **Selhání identity** (nesoulad, chybějící klíč) vede na BLOCKED a vysvětlení. Nikdy automatické
   přijetí, nikdy nekonečné opakování.
6. **Přítomnost** (mDNS, IP, hostname) je jen nápověda. Špatná nápověda stojí dostupnost, nikdy
   důvěru.
7. **Google nebo jakýkoli účet** může později přidat *volitelný* signál (např. nápovědu „stejný
   vlastník“ při párování, rendezvous pro cloud fallback). Nikdy nenahradí ani neobejde připnutý
   klíč a nikdy nebude povinný (viz 04 §D–E, 06 §4).

**Souhrn mezer:** body 1, 6 a 7 jsou dnes splněné. Body 2, 4 a 5 jsou splněné částečně (F1, F2,
F3). Bod 3 je splněný technicky, ale výchozí nastavení zůstává otevřené (F8).

## 6. Doporučené pořadí (jen identita a důvěra, bez velkého refactoringu)

1. **F3:** BLOCKED při nesouladu identity, přestat vytáčet, jedna diagnostická událost, text pro
   uživatele. Malé, lokální, bez změny protokolu.
2. **F2:** deny-list zapomenutých zařízení. Malé, lokální, bez změny protokolu.
3. **F1:** nevyžádaná nabídka vede na notifikaci místo výzvy s kódem a kód se objeví na obou
   stranách. Nejdřív UX a kontrola protokolu; konzultovat s ux-designerem.
4. **F7 / E2:** spike Secure Enclave / StrongBox (z 04).
5. **F5 + F6:** protokol v2 (ověřená obálka, oddělené odvozené klíče), jen když se stejně bude
   plánovat jiná změna drátu.
6. **F8:** produktové rozhodnutí o výchozích oprávněních.

## 7. Neověřené předpoklady [N]
- Android „Vymazat data“ odstraní položku AndroidKeyStore pro náš alias (odinstalace ano).
- Identita Macu přežije smazání a novou instalaci aplikace; `ThisDeviceOnly` zabrání přenosu přes
  Migration Assistant / Time Machine na jiný Mac.
- F1 jde opravit bez nové zprávy protokolu.
- S23 má StrongBox; Mac umí použít Secure Enclave bez dalších entitlementů (04, E2).
- Žádné současné UI neukazuje kód na straně, která potvrzuje automaticky. Zkontrolováno: Android
  `MainActivity.kt:637`; Mac ukazuje `.verification` jen pro svůj vlastní stav ověřování
  (`BridgeyApp.swift:142`).
