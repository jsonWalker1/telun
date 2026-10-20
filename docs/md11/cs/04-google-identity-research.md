# BRIDGEY — RESEARCH: GOOGLE IDENTITA A NATIVNÍ CROSS-DEVICE MOŽNOSTI

Jen research (žádný kód se neměnil). Zdroje ověřeny **2026-10-13**. Základ repozitáře:
`feature/multi-device` na `a568282`.

Hlavní otázka: může Bridgey využít nativní infrastrukturu Googlu ke zlepšení identity zařízení,
autentizace uživatele, prvního párování, důvěry, discovery a obnovy, aniž by se vzdal lokálního
provozu nebo oslabil bezpečnostní model?

Štítky níže:
- **ověřeno**: oficiální zdroj nebo kód;
- **odvozeno**: náš závěr;
- **hypotéza**: potřebuje experiment.

---

## A. Shrnutí

- Google **nenabízí nic, co by mohlo bezpečně nahradit** identitu zařízení, důvěru nebo transport
  v Bridgey.
- Dvě věci ho můžou **doplnit**:
  1. volitelný signál „stejný Google účet“ při párování, svázaný s tímto párováním (hypotéza,
     experiment E1);
  2. Nearby Connections jako možný budoucí offline transport. Interoperabilita Android ↔ macOS mimo
     Wi-Fi LAN ale není zdokumentovaná (hypotéza, E4).
- Nejcennější zjištění **není od Googlu**:
  - klíč identity je na Macu softwarový klíč v Keychainu;
  - na Androidu je to klíč v AndroidKeyStore bez StrongBoxu a bez atestace;
  - přesun do Secure Enclave / StrongBoxu (+ atestace klíče) je nejlevnější skutečné bezpečnostní
    zlepšení.
- Tvrdé limity (ověřeno):
  - Cross device SDK je archivované;
  - Quick Share nemá API pro třetí strany;
  - FCM nepodporuje macOS;
  - Play Integrity, App Attest a passkeys potřebují vlastní backend;
  - Google dokumentuje ověření ID tokenu na serveru. Ověření druhým zařízením je technicky možné,
    ale není to zdokumentovaný postup.

---

## Současný stav Bridgey (ověřeno z kódu)

| Oblast | Implementace |
|---|---|
| Identita zařízení (Android) | `device_id` = náhodné UUID v SharedPreferences `bridgey` (`BridgeyApplication.onCreate`); P-256 klíč s aliasem `bridgey.identity.p256.v1` v AndroidKeyStore (`AndroidIdentity`, konec `PairingCoordinator.kt`); bez StrongBoxu, bez atestační výzvy |
| Identita zařízení (macOS) | `deviceID` v UserDefaults; P-256 podpisový klíč v Keychainu `dev.bridgey.identity` / `p256-signing-v1`, jen pro toto zařízení (`MacIdentity`, `core/identity/README.md`); ne Secure Enclave |
| Párování | efemérní ECDH + SAS potvrzený na obou zařízeních + potvrzovací důkaz + podpis identity nad transkriptem (`authTranscript`, `Crypto.confirmationProof`) |
| Důvěra | připnutý klíč identity pro každé `deviceId`, nikdy se nepřepíše (`DeviceRegistry.evaluate/remember`); na macOS v Keychainu (`MacTrustRegistry`); **na Androidu v obyčejných SharedPreferences `bridgey.trust`**; odstraní se při `forget` |
| Discovery / transport | mDNS (`NsdDiscoveryService`, `BonjourDiscovery`); TCP + AES-GCM |
| Google / cloud | nic: v buildech není `play-services`, Firebase ani žádné Google SDK |
| Reinstalace (Android) | nové `device_id` + nový klíč, peery vidí nové zařízení; staré se musí ručně zapomenout |

---

## B. Matice možností

| Možnost | API / služba | Android | macOS | Backend | Internet | Stabilní identita zařízení | Záruky | Připravenost | Relevance |
|---|---|---|---|---|---|---|---|---|---|
| Přihlášení přes Google | Credential Manager + Sign in with Google (`GetGoogleIdOption`) | Ano | Ne (viz další řádek) | Doporučený ¹ | Ano | Ne (účet, `sub`) | ID token podepsaný Googlem, `aud` = client ID, nonce | Produkční | Střední (bootstrap) |
| Přihlášení přes Google na Macu | GoogleSignIn-iOS (macOS přes prohlížeč) | — | Ano | Doporučený | Ano | Ne | ID token; nonce v novějších verzích | Produkční | Střední |
| Starý Google Sign-In | `play-services-auth` GoogleSignInClient | Zastaralé | — | — | — | — | — | Bude odstraněno | Nepoužívat |
| Passkeys | Credential Manager / WebAuthn | Ano (API 28+) | Ano (Apple) | **Ano** (RP server, doména) | Při registraci | Ne | Asymetrický klíč vázaný na RP | Produkční | Nízká (nemáme účtovou službu) |
| Nearby Connections | Play services Nearby (Android), Swift SPM (Apple) | Ano | Částečně ² | Ne | Ne | Ne | Šifrované; symetrické přijetí | Android produkční; Swift nejasné | Střední (budoucí offline transport) |
| Cross device SDK | — | Preview | Ne | — | — | — | — | **Archivováno 2026-04-17** | Slepá ulička |
| Quick Share | — (jen funkce pro uživatele) | Bez API | Ne | — | — | — | — | Bez API | Slepá ulička |
| Nearby Messages | Play services | Ukončeno | — | Google | Ano | Ne | — | Ukončeno | Slepá ulička |
| Hardwarový klíč | AndroidKeyStore / StrongBox | Ano / na S23 neznámé | — | Ne | Ne | Ano (klíč) | Neexportovatelný klíč | Produkční | **Vysoká** |
| Atestace klíče | Android Keystore attestation | Ano | Peer může ověřit řetězec | Doporučený | Kvůli CRL | Ano (atestuje klíč) | Řetězec ke kořeni Googlu; TEE / StrongBox | Produkční | Střední až vysoká |
| Secure Enclave | CryptoKit `SecureEnclave.P256` | — | Ano (Apple silicon) | Ne | Ne | Ano (klíč) | Neexportovatelný klíč | Produkční | **Vysoká** |
| App Attest | DeviceCheck `DCAppAttestService` | — | macOS 11+ (ověřit `isSupported`) | **Ano** | Ano | Ne (instance aplikace) | Atestuje instanci aplikace | Produkční | Nízká |
| Play Integrity | Play Integrity API | Ano | Ne | **Ano** | Ano | Ne | Verdikty aplikace / zařízení / účtu; výchozí limit 10 000 požadavků denně | Produkční | Nízká (jen přes server) |
| ANDROID_ID | `Settings.Secure.ANDROID_ID` | Ano | — | Ne | Ne | Částečně (podpisový klíč × uživatel × zařízení; přežije reinstalaci) | Není kryptografické | Produkční | Nízká (jen nápověda) |
| FCM | Firebase Cloud Messaging | Ano | **Ne** ³ | **Ano** | Ano | Ne | — | Produkční | Nízká |

1. Google: „pošli `getIdToken()` na svůj server“ ([SIWG implementace](https://developer.android.com/identity/sign-in/credential-manager-siwg-implementation)).
   Token je JWT, ověřitelný proti JWKS `https://www.googleapis.com/oauth2/v3/certs` s kontrolami
   `aud`, `iss`, `exp` ([ověření ID tokenu](https://developers.google.com/identity/gsi/web/guides/verify-google-id-token)).
   Stažení klíčů potřebuje internet.
2. Swift balíček uvádí macOS 10.15 přes SPM ([zrcadlo Package.swift](https://chromium.googlesource.com/external/github.com/google/nearby-connections/+/a977a6bd7c85b417919111bf98c139be782ce6cc/Package.swift), nalezeno vyhledáváním).
   README uvádí pro Apple Wi-Fi LAN, BLE a AWDL ([README](https://github.com/google/nearby/blob/main/connections/README.md)).
   Vyjádření správců z let 2023–2024: Android ↔ iOS jen na stejné Wi-Fi, offline jen Android ↔
   Android ([diskuse #2447](https://github.com/google/nearby/discussions/2447)). Pro macOS ↔
   Android nic dalšího zdokumentováno není.
3. [Podpora platforem Apple ve Firebase](https://firebase.google.com/docs/ios/learn-more): Cloud
   Messaging na macOS není podporováno.

---

## C. Současný Bridgey vs. Google

| Možnost | Zařazení |
|---|---|
| Kryptografická identita zařízení | Už implementováno; **zlepšit nativně** (Secure Enclave / StrongBox / atestace). Google identita by ji duplikovala a oslabila. |
| Párování (ECDH + SAS) | Už implementováno dostatečně; Google by ho mohl **doplnit** volitelným signálem stejného účtu. |
| Registr důvěry | Už implementováno; Android ho ukládá nešifrovaně (vlastní zlepšení, ne Google). |
| LAN discovery | Už implementováno (mDNS); Nearby by ho na stejné Wi-Fi **duplikovalo**. |
| Offline / bez společné Wi-Fi | **Potřebuje ověření** (Nearby BLE/AWDL Android ↔ Mac není zdokumentováno). |
| Identita uživatele / účtu | Google by ji mohl **doplnit** (`sub`); lokální ověření je možné, zdokumentované je jen na serveru. |
| Obnova po reinstalaci / ztrátě | Google by mohl pomoct **jen s backendem**; ANDROID_ID dává jen nápovědu. |
| Rendezvous mimo LAN, probuzení | **Nevhodné** bez backendu; FCM na macOS není. |
| Integrita aplikace / zařízení | **Potřebuje ověření / nevhodné**: Play Integrity a App Attest potřebují server; atestaci klíče může ověřit peer. |

---

## D. Tři architektury

### 1. Plně lokální (dnes + zpevnění)
- **Průběh:**
  - stávající párování (ECDH + SAS);
  - klíč identity v Secure Enclave / StrongBoxu;
  - Android pošle peeru svůj atestační řetězec klíče a Mac ho lokálně ověří proti kořeni Googlu
    (CRL, když je online);
  - volitelně QR kód jako potvrzení otisku klíče mimo pásmo.
- **Hranice důvěry:** jen zařízení a uživatel, který potvrdí SAS.
- **Selhání:** reinstalace = nové zařízení; staré se musí zapomenout.
- **Soukromí / cena:** maximální soukromí, žádné provozní náklady.

### 2. Bootstrap s pomocí Googlu (volitelně)
- **Průběh:**
  1. uživatel se volitelně přihlásí přes Google na obou zařízeních (Android Credential Manager,
     Mac GoogleSignIn);
  2. během párování si zařízení přes už šifrovaný kanál Bridgey vymění ID tokeny, každý s
     `nonce = H(transkript párování)`;
  3. každá strana lokálně ověří token té druhé (podpis přes JWKS, `aud` ∈ naše client ID, `iss`,
     `exp`, nonce);
  4. shodné `sub` se zobrazí jako doplňkový signál „stejný Google účet“;
  5. **SAS zůstává povinný**;
  6. u záznamu důvěry se uloží jen hash `sub` (při dalších párováních varování „jiný účet“).
- **Hranice důvěry:** Google tvrdí jen „tento token byl vydán pro účet X, naši aplikaci a toto
  párování“, nic o zařízení.
- **Selhání:** bez internetu / Googlu se krok přeskočí; spárovaná zařízení fungují dál (Google se po
  spárování nepoužívá).
- **Cena:**
  - Google Cloud projekt s OAuth klienty (Android klient vázaný na balíček + SHA-1, iOS/macOS klient)
    a obrazovkou souhlasu;
  - **žádný vlastní backend**;
  - riziko, že lokální ověření není podporovaný postup.
- **Soukromí:** ID tokeny obsahují e-mail a jméno; putují jen mezi dvěma peery a neukládají se.

### 3. Volitelná obnova / rendezvous s pomocí cloudu
- **Průběh:** vlastní backend ověří ID token a drží šifrovaný seznam zařízení a vazeb na klíče
  identity pro každé `sub`. Slouží pro rendezvous mimo LAN, šíření odvolání a novou vazbu po
  reinstalaci.
- **Proč je backend nevyhnutelný:** Google nenabízí rendezvous peerů ani push pro macOS (FCM macOS
  nepodporuje).
- **Hranice důvěry:** backend se stává účastníkem; kompromitovaný účet může přidat zařízení, pokud se
  dál nevyžaduje lokální potvrzení.
- **Cena:** provoz, GDPR, uchovávání dat.

---

## E. Doporučení
- **Krátkodobě — architektura 1:** Secure Enclave / StrongBox, atestace Androidu ověřená peerem,
  šifrovaný registr důvěry na Androidu, UX pro zapomenutí a reinstalaci. Nejlepší poměr
  bezpečnosti a ceny, bez závislostí.
- **Střednědobě — architektura 2 jako volitelný experiment**, jen pokud E1 prokáže lokální ověření a
  vazbu na transkript na obou platformách.
- **Architektura 3 — teď ne:** není prokázaná potřeba a přidává backend, který lokální produkt
  nepotřebuje.

---

## F. Minimální experimenty (nezačaté)

| # | Hypotéza | API | Úspěch | Neúspěch | Internet / backend |
|---|---|---|---|---|---|
| **E1** | ID token z Credential Manageru (S23) a z GoogleSignIn (Mac) s nonce = hash transkriptu umí druhé zařízení ověřit lokálně a shodné `sub` je spolehlivé | Credential Manager `setNonce`, GoogleSignIn nonce, JWT knihovna, JWKS | Obě strany ověří podpis, `aud`, `exp`, nonce; shodné `sub`; token s jiným nonce se odmítne | Na Macu nejde nastavit nonce, `aud` nejde spolehlivě omezit, nebo lokální ověření selže | Internet ano (přihlášení, JWKS); backend ne |
| E2 | Mac umí držet klíč identity v Secure Enclave bez zvláštních entitlementů; S23 má StrongBox | CryptoKit `SecureEnclave.P256`, `setIsStrongBoxBacked` / `FEATURE_STRONGBOX_KEYSTORE` | Klíč vznikne, podepisuje, přežije restart | Chybí podpora / je potřeba entitlement | Ne |
| E3 | Mac lokálně ověří atestační řetězec klíče S23 (kořen Googlu, úroveň zabezpečení, výzva = nonce párování) | `setAttestationChallenge`, X.509 na Macu, CRL | Řetězec platný, úroveň TEE / StrongBox | Řetězec nejde ověřit / neobvyklý formát od Samsungu | CRL ano |
| E4 | Swift Nearby Connections na macOS najde S23 a připojí se k němu | SPM `google/nearby`, Play services Nearby | Spojení na Wi-Fi LAN; bonus: bez společné Wi-Fi | Nejde sestavit pro macOS / bez interoperability | Ne |
| E5 | `DCAppAttestService.isSupported` na M4 | DeviceCheck | `true` | `false` | Server pro skutečné použití |

Bezpečnostní poznámky ke všem experimentům: tokeny a atestační data zůstávají mezi dvěma
zařízeními; žádná změna produkčního chování ani drátového protokolu; experimenty běží
v izolovaném dev buildu.

---

## G. Seřazené příležitosti

| # | Příležitost | Hodnota pro uživatele | Bezpečnost | Pracnost | Riziko | Závislost na Googlu / cloudu | Důkazy |
|---|---|---|---|---|---|---|---|
| 1 | Klíč identity v Secure Enclave / StrongBoxu | Nízká (neviditelné) | Vysoká | Malá | Nízké | Žádná | Vysoké |
| 2 | Šifrovaný registr důvěry na Androidu | Nízká | Střední | Malá | Nízké | Žádná | Vysoké |
| 3 | Atestace klíče ověřená peerem | Nízká | Střední | Střední | Střední | Kořen Googlu / CRL | Střední (E3) |
| 4 | Volitelný signál stejného účtu (E1) | Střední | Nízká až střední | Střední | Střední | Google jen při párování | Střední až nízké |
| 5 | Nearby jako offline transport (E4) | Potenciálně vysoká | Neutrální | Velká | Vysoké | Play services na Androidu | Nízké |

---

## H. Otevřené otázky
- Podporuje Google ověření ID tokenu na druhém zařízení? Dokumentace popisuje jen servery.
- Jaké hodnoty `aud` nesou tokeny z Androidu a Macu? Peer musí přijmout víc client ID.
- Funguje nonce spolehlivě v aktuálním GoogleSignIn na macOS?
- Má S23 StrongBox a jak vypadá atestační řetězec od Samsungu?
- Je Nearby Connections pro Swift oficiálně podporované na macOS? (Swift průvodce neuvádí stav ani
  macOS.)
- Vrací `App Attest isSupported` na Macu s Apple silicon `true`?

---

## Závěry

**Tři nejslibnější příležitosti**
1. Hardwarově chráněný klíč identity (Secure Enclave, StrongBox).
2. Atestace klíče Androidu ověřená Macem během párování.
3. Volitelný signál „stejný Google účet“ svázaný přes nonce s transkriptem párování, jen jako doplněk
   k SAS.

**Tři omyly / slepé uličky**
1. „Stejný Google účet = důvěryhodné zařízení“: útočník s účtem umí vyrobit platné tokeny na
   jakémkoli zařízení.
2. Cross device SDK (archivované), Quick Share (bez API), Nearby Messages (ukončeno).
3. FCM, Play Integrity, App Attest a passkeys jako pomoc pro lokální P2P: všechny potřebují backend
   a FCM na macOS nefunguje.

**Jediný nejlepší další experiment:** E1. Rozhodne, jestli má architektura 2 smysl bez backendu.
Kdyby rozhodovala jen bezpečnost, je levnější E2 s jistějším přínosem.

**Ověřené / odvozené / otevřené**
- **Ověřeno:**
  - Credential Manager nahrazuje starý Google Sign-In;
  - `sub` je stabilní identifikátor a e-mail se používat nesmí;
  - Google popisuje ověření ID tokenu na serveru přes JWKS;
  - GoogleSignIn podporuje macOS;
  - Cross device SDK je archivované;
  - FCM na macOS není;
  - Play Integrity a App Attest potřebují server;
  - atestaci klíče je potřeba ověřovat mimo atestované zařízení s kontrolou CRL;
  - ANDROID_ID je od Androidu 8 vázané na podpisový klíč × uživatele × zařízení a přežije
    reinstalaci.
- **Odvozeno:** architektura 1 hned, 2 volitelně po E1, 3 ne.
- **Hypotézy:** lokální ověření tokenů peerem, interoperabilita Nearby Android ↔ macOS, StrongBox na
  S23, Secure Enclave bez entitlementů, App Attest na M4.

---

## Zdroje (ověřeno 2026-10-13)
- [Credential Manager – Sign in with Google](https://developer.android.com/identity/sign-in/credential-manager-siwg)
- [SIWG implementace (nonce, ověření)](https://developer.android.com/identity/sign-in/credential-manager-siwg-implementation)
- [Migrace ze starého Google Sign-In](https://developer.android.com/identity/sign-in/legacy-gsi-migration)
- [Ověření Google ID tokenu](https://developers.google.com/identity/gsi/web/guides/verify-google-id-token)
- [GoogleSignIn-iOS](https://github.com/google/GoogleSignIn-iOS), [nonce PR #402](https://github.com/google/GoogleSignIn-iOS/pull/402)
- [google/nearby](https://github.com/google/nearby), [connections README](https://github.com/google/nearby/blob/main/connections/README.md), [diskuse #2447](https://github.com/google/nearby/discussions/2447)
- [Přehled Nearby Connections](https://developers.google.com/nearby/connections/overview), [Swift get started](https://developers.google.com/nearby/connections/swift/get-started)
- [Repozitář Cross device SDK](https://github.com/google/cross-device-sdk), [oznámení 2022](https://android-developers.googleblog.com/2022/07/announcing-cross-device-SDK-Developer-Preview-for-Android.html)
- [Nápověda Quick Share](https://support.google.com/android/answer/9286773?hl=en)
- [Atestace klíče](https://developer.android.com/privacy-and-security/security-key-attestation)
- [Změny chování v Androidu 8.0 (ANDROID_ID)](https://developer.android.com/about/versions/oreo/android-8.0-changes)
- [DCAppAttestService](https://developer.apple.com/documentation/devicecheck/dcappattestservice)
- [Play Integrity](https://developer.android.com/google/play/integrity/overview)
- [Podpora platforem Apple ve Firebase](https://firebase.google.com/docs/ios/learn-more)
- [Passkeys na Androidu](https://developer.android.com/identity/passkeys)
- [Spotify Connect ZeroConf](https://developer.spotify.com/documentation/commercial-hardware/implementation/guides/zeroconf)
