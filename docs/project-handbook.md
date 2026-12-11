# Telun — příručka projektu

Tohle je první dokument, který si otevři, když přijdeš k projektu (nebo se k němu vrátíš po půl roce).
Za deset minut bys měl vědět, co Telun je, jak je postavený, na čem se pracuje a jak se v projektu
pracuje. Detaily jsou v odkazovaných dokumentech; tady je jen to, co potřebuješ, abys věděl, kam sáhnout.

> Kód, balíčky a repozitář se pořád jmenují **Bridgey**. Produkt se jmenuje **Telun**. Nepřejmenovávej
> kód ani balíček — identita aplikace (`applicationId`) je otevřené rozhodnutí.

## Obsah

1. [Co je Telun](#co-je-telun)
2. [Jak je postavený](#jak-je-postavený)
3. [Mapa repozitáře](#mapa-repozitáře)
4. [Jak začít](#jak-začít)
5. [Jak se tu pracuje](#jak-se-tu-pracuje)
6. [Git](#git)
7. [Verze a release](#verze-a-release)
8. [Testování](#testování)
9. [Kde je co (source of truth)](#kde-je-co-source-of-truth)

---

## Co je Telun

Telun propojuje Android telefon a Mac v jedné lokální síti: notifikace, přehrávání médií, schránka,
soubory, fotky, hovory a SMS, stav zařízení, vyzvánění „najdi telefon“, předávání odkazů, ovládání Macu
z telefonu a sdílení obrazovky. Na Macu je vidět hlavně v menu baru a v notchi.

**Problém, který řeší:** kdo má Android a Mac, nemá nic jako Apple Continuity. Existující nástroje buď
umí jen jednu věc (přenos souboru), nebo vyžadují účet, cloud, konkrétního výrobce nebo Windows.

**Principy, na kterých se nesmlouvá:**

- **Local-first.** Zařízení se najdou přes Bonjour/mDNS a mluví spolu přímo. Žádný účet, žádný cloud,
  žádná telemetrie. Nic neopouští tvoji síť.
- **Rovnocenná zařízení.** Každá instalace je peer: jeden telefon může mít několik Maců a naopak.
- **Explicitní důvěra.** Nové spárování jde jen přes QR kód; klíče identity jsou v hardwaru (Secure
  Enclave / Android Keystore) a po síti se nikdy nemění.
- **Pravdivý stav.** Aplikace nikdy neukazuje zastaralý stav jako živý.
- **Baterie.** Na pozadí se zastavuje jen telemetrie; spojení, notifikace, schránka a hovory fungují dál.

**Platformy:** macOS 13+ (Swift, SwiftUI/AppKit; TLS transport vyžaduje macOS 15+) a Android 12+ (API 31+, Kotlin, Compose).
Android 11 a starší (API 26–30) oficiálně podporované nejsou (rozhodnutí z 2026-12-11). Testovací hardware: Samsung Galaxy S23 Ultra
a MacBook Air M4. *Historicky* (do 2026-12-11, kdy byl minimální Android 8.0) se testovalo také na Huawei P10 (Android 8) a na Xiaomi
se staršími Androidy; ta zařízení už nejsou testovací ani podporovaná a jejich staré logy (TLN-0013, TLN-0014) zůstávají jen jako historie.

**Současný stav:** aktivní vývoj, zatím žádný veřejný Telun release. Poslední build je
`0.6.0-rc.3` z doby před vlastním verzováním; první Telun release bude `0.7.0` (viz
[Verze a release](#verze-a-release)).

## Jak je postavený

```mermaid
flowchart TB
  UI["UI — menu bar, notch, okna / Android Compose"] --> App
  App["App — skládání a životní cyklus"] --> Features
  Features["Features — notifikace, média, soubory, hovory, …"] --> Core
  Core["Core — identita, důvěra, přítomnost, spojení, zprávy, autorizace"] --> Platform
  Platform["Platform adapters — Bonjour/NSD, TCP, BLE, OS API"]
```

Závislosti vedou jen dolů. **Core nikdy nezná žádnou feature** — díky tomu jde přidat feature bez
zásahu do bezpečnostního jádra.

- Mac poslouchá na TCP portu 42458, sessions jsou šifrované (AES-GCM).
- Volitelně běží i autentizovaný BLE kanál (telefon = peripheral, Mac = central) jako záloha, když
  vypadne Wi-Fi.
- Nic, co přijde z discovery nebo BLE, se nepovažuje za důvěryhodné, dokud neproběhne autentizace.
- Mac a Android jsou dvě poloviny jednoho protokolu. Každá změna formátu zpráv začíná v
  [protocol.md](protocol.md) a pak se dělá na obou stranách.

Celá architektura: [ARCHITECTURE.md](../ARCHITECTURE.md). Bezpečnostní model: [SECURITY.md](../SECURITY.md)
a [SECURITY_STATUS.md](SECURITY_STATUS.md).

## Mapa repozitáře

| Kde | Co tam je |
|---|---|
| `macos/Sources/BridgeyMac/` | Mac aplikace a její jádro; testy v `macos/Tests/BridgeyMacTests/` |
| `android/app/src/main/java/dev/bridgey/android/` | Android aplikace a její jádro; testy v `android/app/src/test/…` |
| `features/<název>/{android,macos}` | jednotlivé funkce (calls, clipboard, files, find, handoff, media, notifications, phone-apps, photos, ping, screen-share, telemetry); testy ve `features/<název>/tests/` |
| `core/`, `platform/`, `diagnostics/` | návrh jádra po doménách, OS adaptéry (např. `platform/android/discovery`), diagnostika bez obsahu |
| `protocol/`, `docs/protocol.md` | drátový protokol a testovací vektory |
| `docs/` | průřezová technická dokumentace: protokol, bezpečnost, release |
| `BRIDGEY_*_STATE.md`, `features/*/README.md` | stav a návrh jednotlivých funkcí |
| `tools/` | `release.py` (verze), `gen-repo-index.sh` (index), `lai.py` (lokální AI) a jejich testy |
| `.claude/agents/`, `agent-knowledge/` | AI agenti a jejich znalosti |
| `AGENTS.md`, `CLAUDE.md`, `OPENCODE.md` | pravidla pro AI (pro lidi je tahle příručka) |
| `design/`, `branding/`, `website/` | brandové studie, ikony, web (GitHub Pages) |
| `experiments/` | výzkumný kód, nikdy se nevydává |
| `REPO_INDEX.md` | všechny soubory s typy a funkcemi — hledej v něm grepem, nečti ho celý |

## Jak začít

Potřebuješ Xcode (Swift), JDK 21 a Android SDK 36 (`~/Library/Android/sdk`, viz
`android/local.properties`).

```bash
# Mac: testy a aplikace
swift build && swift test                     # z kořene repa
cd macos && ./build-app.sh                    # → macos/.build/debug/Telun.app
open .build/debug/Telun.app                   # předtím ukonči běžící Telun

# Android: testy a debug APK
export JAVA_HOME=/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home
android/gradlew -p android :app:testDebugUnitTest :app:assembleDebug
adb install -r android/app/build/outputs/apk/debug/app-debug.apk
```

Telefon jde připojit i bez kabelu: na telefonu zapni *Možnosti vývojáře → Bezdrátové ladění*, pak
`adb mdns services` a `adb pair`/`adb connect`. Starší Androidy (bez bezdrátového ladění) jednou kabelem
a `adb tcpip 5555`.

Debug build má ve verzi commit, ze kterého vznikl (např. `0.6.0-rc.3+g72bc804`). Uvidíš ho v exportu
diagnostiky (`appVersion`) a přes `adb shell dumpsys package dev.bridgey.android | grep versionName` —
takže vždycky víš, co na telefonu běží.

## Jak se tu pracuje

### Mám nápad na novou funkci. Co teď?

1. **Sepiš, co chceš změnit** a proč — pár vět stačí.
2. **U větší změny nech udělat návrh**: kroky, soubory, testy. Pravidlo: když změna sahá na víc než ~3
   soubory nebo na obě platformy, nejdřív se rozdělí na malé kroky a každý se dělá zvlášť.
3. **Implementace**.
4. **Testy** — unit testy dané platformy, pak celá sada.
5. **Review podle typu změny** — code review, QA, security review (jen když se změna týká bezpečnosti).
6. **Test na zařízení**, pokud se změna týká něčeho, co unit testy neověří (síť, BLE, životní cyklus,
   notifikace, UI).
7. **Logický commit** (viz [Git](#git)).

Ne každá změna potřebuje všechny kroky. Oprava překlepu nebo dokumentace: rovnou commit. Malá lokální
oprava s testem: testy → commit. Změna párování, šifrování nebo toho, co smí přijít po síti: celá cesta
včetně security review.

### Mám chybu z telefonu. Co teď?

Chyby z reálného použití se zapisují do osobního buglogu mimo repo (`~/projekty/telun/poznamky/buglog.md`,
ID `TLN-xxxx`) a mají ve sloupci *Board*
klíč úkolu. Ladění na zařízeních má vlastní pracovní složku mimo repo (`~/projekty/telun/debug/`,
s `tools/collect.sh` pro logy ze všech telefonů a z Macu). Když oprava projde testem na zařízení, chyba se
v buglogu přepne na *verified (hardware)*.

## Git

**Větve:**

```text
main      stabilní; posouvá se jen fast-forwardem na develop, a jen na rozhodnutí majitele
develop   všechno rozpracované spojené dohromady; z něj jdou testovací buildy na telefony a Mac
feature/* jedna funkce = jedna větev z develop; do develop se mergne, když se má testovat
```

**Co je commit:** commit neznamená „vyčistit working tree“. Commit znamená: *tahle logická změna je hotová,
otestovaná a stojí za zachování.* Jedna oprava = jeden commit; nesouvisející změny nepatří do stejného commitu.

- Commituj, když změna dává smysl sama o sobě a testy procházejí.
- Necommituj rozdělanou práci jen proto, že je pozdě; necommituj rozbité testy.
- Stageuj konkrétní soubory (`git add -- cesta/k/souboru`), ne `git add .` naslepo — snadno tak přibalíš
  něco, co tam nepatří.
- Zpráva: `oblast: co se změnilo a proč` v jednom řádku, např.
  `discovery: token-gate NSD resolves so a late callback can't end the next one (TLN-0013/14)`. Do těla patří
  proč a co bylo otestováno.
- Push je samostatné rozhodnutí. AI agenti nepushují bez výslovného pokynu; specialisté nemohou commitovat
  vůbec.

```bash
git status --short                 # co se změnilo
git diff                           # jak
git add -- soubor1 soubor2         # jen to, co patří k téhle změně
git commit -m "oblast: co a proč"
git push origin feature/moje-vetev # až když to má jít ven
```

## Verze a release

Telun má vlastní verzování a nebere čísla z historie projektu, ze kterého vznikl. Verze je na jednom místě,
v souboru `version.properties`, aby Android i macOS měly vždycky stejné číslo. Když chceme vydat novou verzi,
použijeme `./release.sh` — ten spočítá další verzi a `versionCode`, zapíše je, udělá commit a Git tag.

```text
version.properties ──> Android (build.gradle.kts) a macOS (Info.plist)
        ▲
   ./release.sh ──> commit „release: vX“ + anotovaný tag vX  (push děláš ty)
```

**Čísla verzí (SemVer):** `MAJOR.MINOR.PATCH`. Oprava chyby zvýší PATCH (0.7.0 → 0.7.1), nová funkce
MINOR (0.7.1 → 0.8.0), zásadní nekompatibilní změna nebo 1.0 MAJOR. Před vydáním existují mezikroky:
`0.8.0-dev.1` (raný testovací build), `0.8.0-rc.1` (kandidát na vydání — už jen opravy), a pak `0.8.0`.

**versionCode:** Android vyžaduje, aby každá nová verze měla vyšší `versionCode`, jinak ji telefon (i Google
Play) odmítne jako aktualizaci. Proto je to prostý rostoucí čítač: každý tag dostane o jedno vyšší číslo.
Žádný vzorec — potřebujeme jen jistotu, že nová verze je vždycky výš než předchozí.

**Proč 0.7.0 a versionCode 100:** builds z doby před Telunem došly k `0.6.0-rc.3` / versionCode 26 a jsou
nainstalované na telefonech. 0.7.0 je vyšší verze a 100 vyšší kód, takže se všechno čistě aktualizuje — a
je jasně vidět, kde začíná historie Telunu.

**Jak vydat verzi:**

```bash
./release.sh status                  # jaká je verze, poslední tag, jestli je working tree čistý
./release.sh rc minor                # jen ukáže plán: 0.6.0-rc.3 → 0.7.0-rc.1, versionCode 26 → 100
./release.sh rc minor --release      # zapíše verzi, commitne jen soubory s verzí a vytvoří tag
./release.sh check v0.7.0-rc.1       # ověří, že soubory s verzí sedí na tag
git push origin HEAD v0.7.0-rc.1     # zveřejní; GitHub Actions postaví APK a DMG
```

Bez `--release` se nic nezmění — jen vidíš, co by se stalo (`--prepare` je totéž). S `--release` nástroj
odmítne pracovat, když máš necommitnuté změny, a vypíše je: nikdy nic sám nestageuje navíc, nestashuje,
nemaže a nepushuje. Další kandidát je `./release.sh rc`, finální verze `./release.sh stable`, oprava
`./release.sh patch`.

Celá pravidla (dev/rc/stable, branch, rollback, co dělat při chybě): [releasing.md](releasing.md).

## Testování

| Úroveň | Kdy | Jak |
|---|---|---|
| Unit testy Mac | každá změna Swift kódu | `swift test` (baseline 993 testů) |
| Unit testy Android | každá změna Kotlin kódu | `android/gradlew -p android :app:testDebugUnitTest` (939) a pro discovery `:core:discovery:testDebugUnitTest` (11) |
| Nástroje | změna v `tools/` nebo `.claude/hooks/` | `python3 -I tools/test_release.py`, `python3 -I tools/test_readonly_bash_hook.py` |
| Build | před testem na zařízení a před releasem | `macos/build-app.sh`, `:app:assembleDebug` / `:app:assembleRelease` |
| Test na zařízení | síť, BLE, párování, životní cyklus (spánek, Doze, restart), notifikace, hovory, UI | build na telefon a Mac, scénář od qa-engineer, záznam buildu s výsledkem |
| Validace release | před `stable` | rc na všech testovacích zařízeních |

Méně testů než baseline znamená, že se něco rozbilo nebo smazalo — vždycky to řekni.

**Kdy je test na zařízení nutný:** když jde o něco, co unit test neověří — chování OS (NsdManager na starém
Androidu, Doze, oprávnění), skutečnou síť a Bluetooth, více zařízení naráz, nebo to, co uživatel vidí.
Čistá logika s unit testem (výpočet, parser, stavový automat) na zařízení testovat nemusíš. Testovací
scénáře a log markery: `agent-knowledge/qa-engineer/HW_TESTING.md` a `EXECUTION.md`; starší akceptační
checklist: [testing-0.6.md](testing-0.6.md); bezpečnostní testy: [security-testing.md](security-testing.md).

## Kde je co (source of truth)

| Informace | Zdroj pravdy |
|---|---|
| Verze a versionCode | `version.properties` (zapisuje jen `./release.sh`) |
| Release proces | [releasing.md](releasing.md) |
| Architektura | [ARCHITECTURE.md](../ARCHITECTURE.md), `core/*/README.md`, `features/*/README.md` |
| Drátový protokol | [protocol.md](protocol.md) |
| Bezpečnostní nálezy | [SECURITY_STATUS.md](SECURITY_STATUS.md) |
| Stav jednotlivých funkcí | `BRIDGEY_*_STATE.md`, `features/*/README.md` |
| Chyby z HW | osobní buglog mimo repo (`~/projekty/telun/poznamky/buglog.md`) |
| Pravidla pro AI agenty | [AGENTS.md](../AGENTS.md), [CLAUDE.md](../CLAUDE.md), [AGENT_NETWORK.md](../agent-knowledge/shared/AGENT_NETWORK.md) |
| Seznam souborů | `REPO_INDEX.md` (generuje `tools/gen-repo-index.sh`) |
