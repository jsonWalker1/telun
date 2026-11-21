# Deep Naming Research: Bridgey Rebranding (Round 3)

*2026-11-03. Independent naming exploration. Nothing in the repository was
modified; this file lives outside it.*

## How to read this report

| Label | Meaning |
|---|---|
| **[verified]** | Observed in this session: a web search result, App Store API result, GitHub API/HTTP result, or registry WHOIS/RDAP lookup (links at the end) |
| **[background]** | General knowledge **not** re-checked in this session. Treat as likely, but verify. |
| **[not verified]** | Not checked, or the check failed. |
| *Interpretation* | My analysis or opinion. Not a fact. |

### What was actually checked, and what wasn't

| Check | Coverage | Method |
|---|---|---|
| `.com` registration | all 194 candidates | Verisign registry WHOIS |
| `.app` registration | all 194 | Google Registry RDAP (negative control: a random name returns 404) |
| GitHub user/org exists | all 194 | HTTP status of `github.com/<name>` |
| GitHub repositories with that name | 31 shortlisted names | GitHub search API, sorted by stars. A few names hit rate limits and are marked [not verified]. |
| App Store (iOS + macOS) | 37 shortlisted names | Public iTunes Search API, US storefront, first word of the app title |
| Web search for products/companies | about 35 names | Web search tool |
| `.dev`, `.cz`, `.eu`; HTTP content of `.com` | top candidates only | RDAP / CZ.NIC / EURid WHOIS / HTTP |
| **Google Play** | **not checked** | No public search API. Only incidental hits from web search. |
| **Trademark registers** | **not checked** | TMview's API **rejected automated requests** ("Request Rejected"). No register (ÚPV, EUIPO, USPTO, WIPO) was searched. **Every trademark statement below is a risk assessment, not a search result.** |

**Registered domain ≠ active product.** Most registered `.com`s here are
parked or unused. **GitHub user taken ≠ software project:** a taken
username usually means one dormant personal account. **Trademark
registration ≠ brand strength**, and vice versa.

---

## Headline (be warned)

*Interpretation.* **No candidate in this round reaches the bar set by the
brief** (Sonos / Roku / Firefox quality with low collision risk). The best
score is **7.1/10**, and the top seven sit between 6.2 and 7.1. The
strongest *concept* is **ownership expressed in a Slavic voice**, carried
by **Svoja**. Svoja is the leading candidate, not a winner. Its main open
risks are English spelling and pronunciation, and the Russian-language
connotation. Both can be tested cheaply before anything else (§H).

---

## A. Naming landscape

*Interpretation, built on the verified collisions listed in §C and §D.*

| Territory | Potential | Crowding | Notes |
|---|---|---|---|
| **A. Ownership & sovereignty** | **High** | Low in tech | The clearest expression of "my devices are mine". Nordic and Latin forms are taken (Egen = egen.ai, Eigen = C++ library, Sui = blockchain). **Slavic forms (Svoja) are open** and match the founder's own language. The legal concept of *allodium* (land with no lord above it) is a striking but niche metaphor. |
| **B. Freedom** | Medium | **High** | Free/libre vocabulary is heavily used (Libre*, Liber*) or politically loaded (Azad, Swaraj, Spolu). Volna is disqualified by its association with occupied Crimea. The freedom idea works better in **taglines** than in the name. |
| **C. Independent peers** | **High** | Medium | Fits "no master device" exactly (Pares = equals, Sodal = companion, Kamo = buddy). Collisions were mostly moderate. Many words carry a **"two"** connotation (Ambo, Ryo, pair-words), which is wrong for a multi-device platform. |
| **D. Continuity without dependence** | Low–Medium | **Very high** | Path and flow words (Via, Iter, Strada, Transit, Ford) are generic or owned. Czech words (Brod, Proud, Tok) collide (Brod = Kafka client for Erlang; Proud means something else in English). This is the most overused territory in the category, and it brings back the "bridge/cable" feel the rebrand is meant to escape. |
| **E. Invented** | Medium | **Very high** for -ora/-ela/-ova/-yra | The verification confirmed the brief's fear. *Avela* has 5 App Store apps; *Nivora* has 4 (incl. a smart ring) plus a Play developer and 5 exact GitHub repos; *Viora* has a macOS voice assistant; *Elyra* is an IBM OSS project. **This suffix family is effectively exhausted.** Short CVCV inventions (Tavo, Kolo, Revo, Lumo, Varo) almost all collide. An invented name only works if it's built from a meaningful seed and screened hard. |

**Most promising:** A (Slavic ownership) and C (peers/companions).
**Most overcrowded:** D (path/flow) and E-suffix coinages.

---

## B. Candidate pool (194 names)

Grouped by **conceptual origin** (sections), with **linguistic inspiration**,
**phonetic structure** (syllables + consonant/vowel shape), **brand
personality** and screening data. The data columns are machine-generated
from the lookups. "reg. YYYY" = `.com` registered since that year.

### A. Ownership & sovereignty (32)

| Name | Linguistic inspiration | Meaning | Phonetics | Personality | .com | .app | GitHub user | Screening |
|---|---|---|---|---|---|---|---|---|
| Svoja | Slavic (HR/SR/SL/SK) | one's own (fem.) | 2 syl, CVCV | sovereign, grounded | reg. 2002 | free | free | **→ Top 20** |
| Svoj | Slavic | one's own (masc.) | 1 syl, CVC | sovereign, grounded | reg. 2006 | free | taken | eliminated |
| Svojo | Slavic (SL acc.) | one's own (fem. acc.) | 2 syl, CVCV | sovereign, grounded | reg. 2013 | free | taken | eliminated |
| Moje | Czech | mine | 2 syl, CVCV | sovereign, grounded | reg. 2000 | reg. | taken | eliminated |
| Vlasta | Czech | common female first name (vlast = one's own/homeland) | 2 syl, CVCV | sovereign, grounded | reg. 2001 | reg. | taken | eliminated |
| Samo | Slavic/Spanish | self / alone; 'Samo' = 7th-c. Slavic ruler | 2 syl, CVCV | sovereign, grounded | reg. 2000 | reg. | taken | eliminated |
| Egen | Nordic (DA/NO/SV) | own | 2 syl, VCVC | sovereign, grounded | reg. 1996 | reg. | taken | eliminated |
| Eget | Swedish/Danish | own (neuter) | 2 syl, VCVC | sovereign, grounded | reg. 1998 | reg. | taken | eliminated |
| Selv | Danish/Norwegian | self | 1 syl, CVC | sovereign, grounded | reg. 2003 | reg. | taken | **→ Top 20** |
| Sjalv | Swedish (själv) | self | 1 syl, CVC | sovereign, grounded | reg. 2023 | free | taken | eliminated |
| Oma | Finnish/Estonian | own | 2 syl, VCV | sovereign, grounded | reg. 1993 | reg. | taken | eliminated |
| Omaz | Finnish-derived coinage | own + z | 2 syl, VCVC | sovereign, grounded | reg. 1998 | free | taken | eliminated |
| Sajat | Hungarian (saját) | own | 2 syl, CVCVC | sovereign, grounded | reg. 2009 | free | taken | eliminated |
| Suum | Latin | one's own (suum cuique - to each his own) | 1 syl, CVC | sovereign, grounded | reg. 2003 | reg. | taken | **→ Top 20** |
| Sui | Latin | of oneself | 1 syl, CV | sovereign, grounded | reg. 1998 | reg. | taken | eliminated |
| Meum | Latin | mine | 1 syl, CVC | sovereign, grounded | reg. 2001 | reg. | taken | eliminated |
| Propria | Latin | one's own | 2 syl, CVCV | sovereign, grounded | reg. 2004 | reg. | taken | eliminated |
| Idios | Greek | own | 2 syl, VCVC | sovereign, grounded | reg. 1999 | reg. | taken | eliminated |
| Autos | Greek | self | 2 syl, VCVC | sovereign, grounded | reg. 1994 | reg. | taken | eliminated |
| Sva | Sanskrit | own/self | 1 syl, CV | sovereign, grounded | reg. 1995 | reg. | taken | eliminated |
| Swaraj | Sanskrit/Hindi | self-rule (Indian independence movement) | 2 syl, CVCVC | sovereign, grounded | reg. 2001 | reg. | taken | eliminated |
| Svaro | Sanskrit-derived | sva + -ro | 2 syl, CVCV | sovereign, grounded | reg. 2005 | free | taken | eliminated |
| Allod | Medieval law (allodium) | land owned outright, with no feudal lord above it | 2 syl, VCVC | sovereign, grounded | reg. 2000 | reg. | taken | **→ Top 20** |
| Allodia | Latin | plural of allodium | 3 syl, VCVCV | sovereign, grounded | reg. 2003 | reg. | taken | eliminated |
| Odal | Old Norse (othala) | inherited family land | 2 syl, VCVC | sovereign, grounded | reg. 2004 | reg. | taken | eliminated |
| Othal | Old Norse | as Odal | 2 syl, VCVC | sovereign, grounded | reg. 2007 | free | taken | eliminated |
| Dominus | Latin | lord, master | 3 syl, CVCVCVC | sovereign, grounded | reg. 1997 | reg. | taken | eliminated |
| Sovren | English coinage | sovereign | 2 syl, CVCVC | sovereign, grounded | reg. 1997 | reg. | taken | eliminated |
| Mio | Italian/Spanish | mine | 1 syl, CV | sovereign, grounded | reg. 1995 | reg. | taken | eliminated |
| Proprio | Italian | own / exactly | 2 syl, CVCV | sovereign, grounded | reg. 1999 | reg. | taken | eliminated |
| Eigen | German/Dutch | own | 2 syl, VCVC | sovereign, grounded | reg. 1997 | reg. | taken | eliminated |
| Propra | Esperanto | own | 2 syl, CVCV | sovereign, grounded | reg. 2005 | reg. | free | eliminated |

### B. Freedom (20)

| Name | Linguistic inspiration | Meaning | Phonetics | Personality | .com | .app | GitHub user | Screening |
|---|---|---|---|---|---|---|---|---|
| Volna | Czech/Slovak; RU | free (fem.) / RU 'wave' | 2 syl, CVCV | open, spirited | reg. 1997 | reg. | taken | eliminated |
| Volny | Czech (volný) | free | 2 syl, CVCV | open, spirited | reg. 1998 | free | taken | eliminated |
| Svoboda | Czech/Slavic | freedom | 3 syl, CVCVCV | open, spirited | reg. 1997 | reg. | taken | eliminated |
| Wolna | Polish | free (fem.) | 2 syl, CVCV | open, spirited | reg. 2005 | reg. | taken | eliminated |
| Fri | Scandinavian | free | 1 syl, CV | open, spirited | reg. 1993 | reg. | taken | eliminated |
| Fria | Swedish | free (pl.) | 1 syl, CV | open, spirited | reg. 1999 | reg. | taken | eliminated |
| Frey | Old Norse | Freyr (god) | 1 syl, CV | open, spirited | reg. 1997 | reg. | taken | eliminated |
| Vapaa | Finnish | free | 2 syl, CVCV | open, spirited | reg. 2004 | free | taken | eliminated |
| Liber | Latin | free / book | 2 syl, CVCVC | open, spirited | reg. 1996 | reg. | taken | eliminated |
| Libera | Latin/Italian | free (fem.) | 3 syl, CVCVCV | open, spirited | reg. 1996 | reg. | taken | eliminated |
| Eleuthera | Greek | freedom; Bahamas island | 4 syl, VCVCVCV | open, spirited | reg. 1997 | free | taken | eliminated |
| Azad | Persian/Urdu | free | 2 syl, VCVC | open, spirited | reg. 1996 | reg. | taken | eliminated |
| Vola | Latin/Italian | fly! | 2 syl, CVCV | open, spirited | reg. 1996 | reg. | taken | eliminated |
| Roam | English | wander | 1 syl, CVC | open, spirited | reg. 1995 | reg. | taken | eliminated |
| Vandra | Swedish | to wander | 2 syl, CVCV | open, spirited | reg. 2002 | reg. | taken | eliminated |
| Fara | Swedish/Romanian | travel / without | 2 syl, CVCV | open, spirited | reg. 1995 | reg. | taken | eliminated |
| Ferd | Norwegian | journey | 1 syl, CVC | open, spirited | reg. 2000 | reg. | taken | eliminated |
| Leid | Old Norse/German | way / sorrow (DE 'Leid') | 1 syl, CVC | open, spirited | reg. 1998 | reg. | taken | eliminated |
| Huru | Swahili | free | 2 syl, CVCV | open, spirited | reg. 1999 | reg. | taken | **→ Top 20** |
| Volno | Czech | free time / freely | 2 syl, CVCV | open, spirited | reg. 2012 | reg. | taken | **→ Top 20** |

### C. Independent peers (38)

| Name | Linguistic inspiration | Meaning | Phonetics | Personality | .com | .app | GitHub user | Screening |
|---|---|---|---|---|---|---|---|---|
| Pares | Latin | equals (primus inter pares) | 2 syl, CVCVC | warm, communal | reg. 2010 | reg. | taken | **→ Top 20** |
| Parem | Latin | equal (acc.) | 2 syl, CVCVC | warm, communal | reg. 1999 | free | taken | eliminated |
| Pari | Latin/French | equal / bet (FR) | 2 syl, CVCV | warm, communal | reg. 1998 | reg. | taken | eliminated |
| Paro | Latin/Spanish | pair / unemployment (ES) | 2 syl, CVCV | warm, communal | reg. 1998 | reg. | taken | eliminated |
| Isos | Greek | equal | 2 syl, VCVC | warm, communal | reg. 1997 | reg. | taken | eliminated |
| Ambo | Latin | both | 2 syl, VCV | warm, communal | reg. 2002 | reg. | taken | **→ Top 20** |
| Una | Latin/Italian | one / together | 2 syl, VCV | warm, communal | reg. 1996 | reg. | taken | eliminated |
| Mutua | Latin/Spanish | mutual | 2 syl, CVCV | warm, communal | reg. 2011 | reg. | taken | eliminated |
| Simul | Latin | together, at once | 2 syl, CVCVC | warm, communal | reg. 1996 | reg. | taken | eliminated |
| Comes | Latin | companion | 2 syl, CVCVC | warm, communal | reg. 1997 | reg. | taken | eliminated |
| Socia | Latin | partner (fem.) | 2 syl, CVCV | warm, communal | reg. 2001 | reg. | taken | eliminated |
| Sodal | Latin (sodalis) | companion, comrade | 2 syl, CVCVC | warm, communal | reg. 2003 | reg. | taken | **→ Top 20** |
| Druh | Czech | kind/species; archaic 'companion'; modern 'druh/družka' = common-law partner | 1 syl, CVC | warm, communal | reg. 1999 | reg. | taken | eliminated |
| Kamo | Czech slang (kámo) | buddy, mate | 2 syl, CVCV | warm, communal | reg. 1998 | reg. | taken | **→ Top 20** |
| Parta | Czech/Slovak | gang, crew | 2 syl, CVCV | warm, communal | reg. 2003 | reg. | taken | eliminated |
| Spolu | Czech | together | 2 syl, CVCV | warm, communal | reg. 2001 | reg. | taken | eliminated |
| Druzina | Slavic | retinue, war band | 3 syl, CVCVCV | warm, communal | reg. 2004 | free | taken | eliminated |
| Sobor | Slavic | council / cathedral | 2 syl, CVCVC | warm, communal | reg. 2000 | reg. | taken | eliminated |
| Zadruga | South Slavic | extended family commune | 3 syl, CVCVCV | warm, communal | reg. 2006 | free | taken | eliminated |
| Kith | English | friends (kith and kin) | 1 syl, CVC | warm, communal | reg. 2000 | reg. | taken | eliminated |
| Kin | English | family | 1 syl, CVC | warm, communal | reg. 1995 | reg. | taken | eliminated |
| Covey | English | small flock | 2 syl, CVCV | warm, communal | reg. 2003 | reg. | taken | eliminated |
| Ami | French | friend | 2 syl, VCV | warm, communal | reg. 1996 | reg. | taken | eliminated |
| Amis | French | friends | 2 syl, VCVC | warm, communal | reg. 1990 | reg. | taken | eliminated |
| Nakama | Japanese | comrades | 3 syl, CVCVCV | warm, communal | reg. 2002 | reg. | taken | eliminated |
| Pamoja | Swahili | together | 3 syl, CVCVCV | warm, communal | reg. 2000 | reg. | taken | eliminated |
| Ubuntu | Nguni | humanity towards others | 3 syl, VCVCV | warm, communal | reg. 2004 | reg. | taken | eliminated |
| Whanau | Maori | extended family | 2 syl, CVCV | warm, communal | reg. 2002 | reg. | taken | eliminated |
| Lag | Scandinavian | team / law | 1 syl, CVC | warm, communal | reg. 1996 | reg. | taken | eliminated |
| Felag | Old Norse | fellowship (origin of 'fellow') | 2 syl, CVCVC | warm, communal | reg. 2008 | reg. | taken | eliminated |
| Sammen | Danish/Norwegian | together | 2 syl, CVCVC | warm, communal | reg. 2003 | reg. | taken | eliminated |
| Tilsammans | Swedish | together | 3 syl, CVCVCVC | warm, communal | free | free | taken | eliminated |
| Yhdessa | Finnish | together | 3 syl, VCVCV | warm, communal | reg. 2017 | reg. | taken | eliminated |
| Kune | Esperanto | together | 2 syl, CVCV | warm, communal | reg. 2001 | reg. | taken | **→ Top 20** |
| Kaveri | Finnish | buddy / Indian river | 3 syl, CVCVCV | warm, communal | reg. 1999 | reg. | taken | eliminated |
| Isono | Greek-derived | equal law | 3 syl, VCVCV | warm, communal | reg. 2003 | free | taken | eliminated |
| Ryo | Japanese | both | 1 syl, CV | warm, communal | reg. 1996 | reg. | taken | eliminated |
| Spolek | Czech | club, association | 2 syl, CVCVC | warm, communal | reg. 2004 | free | taken | eliminated |

### D. Continuity without dependence (30)

| Name | Linguistic inspiration | Meaning | Phonetics | Personality | .com | .app | GitHub user | Screening |
|---|---|---|---|---|---|---|---|---|
| Tok | Czech/Slavic | flow, current | 1 syl, CVC | fluid, calm | reg. 1996 | reg. | taken | eliminated |
| Proud | Czech | stream, current | 1 syl, CVC | fluid, calm | reg. 1995 | reg. | taken | eliminated |
| Brod | Czech | ford (river crossing) | 1 syl, CVC | fluid, calm | reg. 2002 | reg. | taken | **→ Top 20** |
| Trvat | Czech | to last | 1 syl, CVC | fluid, calm | free | free | free | eliminated |
| Dal | Czech/Nordic | further / valley | 1 syl, CVC | fluid, calm | reg. 1994 | reg. | taken | eliminated |
| Prechod | Czech (přechod) | crossing, transition | 2 syl, CVCVC | fluid, calm | free | free | free | eliminated |
| Iter | Latin | journey, path | 2 syl, VCVC | fluid, calm | reg. 2000 | free | taken | eliminated |
| Itera | Latin | journeys | 3 syl, VCVCV | fluid, calm | reg. 1997 | reg. | taken | eliminated |
| Via | Latin | way | 1 syl, CV | fluid, calm | reg. 1992 | reg. | taken | eliminated |
| Viam | Latin | way (acc.) | 1 syl, CVC | fluid, calm | reg. 2002 | reg. | taken | eliminated |
| Transit | English | passage | 2 syl, CVCVC | fluid, calm | reg. 1998 | reg. | taken | eliminated |
| Passa | Italian | passes | 2 syl, CVCV | fluid, calm | reg. 2001 | reg. | taken | eliminated |
| Vado | Italian | I go | 2 syl, CVCV | fluid, calm | reg. 2001 | reg. | taken | eliminated |
| Strada | Italian | road | 2 syl, CVCV | fluid, calm | reg. 1999 | reg. | taken | eliminated |
| Andante | Italian | walking pace | 3 syl, VCVCV | fluid, calm | reg. 1999 | reg. | taken | eliminated |
| Rhoe | Greek | flow | 1 syl, CV | fluid, calm | reg. 2000 | reg. | taken | eliminated |
| Odos | Greek | road | 2 syl, VCVC | fluid, calm | reg. 2001 | reg. | taken | eliminated |
| Poros | Greek | passage, ford | 2 syl, CVCVC | fluid, calm | reg. 2000 | reg. | taken | eliminated |
| Diodos | Greek | passage | 2 syl, CVCVC | fluid, calm | reg. 2003 | free | taken | eliminated |
| Vind | Scandinavian | wind | 1 syl, CVC | fluid, calm | reg. 2000 | reg. | taken | eliminated |
| Ferja | Icelandic | ferry | 2 syl, CVCV | fluid, calm | reg. 2012 | free | taken | eliminated |
| Meander | English | wandering path | 2 syl, CVCVC | fluid, calm | reg. 1996 | reg. | taken | eliminated |
| Wend | English | go one's way | 1 syl, CVC | fluid, calm | reg. 1997 | reg. | taken | eliminated |
| Ford | English | river crossing | 1 syl, CVC | fluid, calm | reg. 1988 | reg. | taken | eliminated |
| Onward | English | forward | 2 syl, VCVC | fluid, calm | reg. 1995 | reg. | taken | eliminated |
| Rovia | coinage (rove + -ia) | roving paths | 2 syl, CVCV | fluid, calm | reg. 2005 | reg. | taken | **→ Top 20** |
| Rovi | coinage | rove | 2 syl, CVCV | fluid, calm | reg. 2000 | reg. | taken | eliminated |
| Rova | coinage | rove | 2 syl, CVCV | fluid, calm | reg. 1997 | reg. | taken | eliminated |
| Kintsu | Japanese (kintsugi) | golden joinery | 2 syl, CVCV | fluid, calm | reg. 2021 | reg. | taken | **→ Top 20** |
| Pelago | Italian | open sea | 3 syl, CVCVCV | fluid, calm | reg. 2002 | reg. | taken | eliminated |

### E. Invented / previous round (74)

| Name | Linguistic inspiration | Meaning | Phonetics | Personality | .com | .app | GitHub user | Screening |
|---|---|---|---|---|---|---|---|---|
| Nivora | coinage | none | 3 syl, CVCVCV | previous round | reg. 2010 | reg. | taken | **→ Top 20** |
| Arova | coinage | none | 3 syl, VCVCV | previous round | reg. 1997 | reg. | taken | eliminated |
| Avela | coinage | none | 3 syl, VCVCV | previous round | reg. 1996 | reg. | taken | eliminated |
| Elova | coinage | none | 3 syl, VCVCV | previous round | reg. 2016 | free | taken | eliminated |
| Nivra | coinage | none | 2 syl, CVCV | previous round | reg. 2011 | reg. | taken | eliminated |
| Oryva | coinage | none | 3 syl, VCVCV | previous round | reg. 2011 | reg. | taken | eliminated |
| Avren | coinage | none | 2 syl, VCVC | previous round | reg. 2013 | reg. | taken | **→ Top 20** |
| Relya | coinage (rely + -a) | rely | 2 syl, CVCV | previous round | reg. 2012 | reg. | taken | **→ Top 20** |
| Sora | Japanese | sky | 2 syl, CVCV | previous round | reg. 1995 | reg. | taken | prior-collision check |
| Vela | Latin | sails; constellation | 2 syl, CVCV | previous round | reg. 1994 | reg. | taken | prior-collision check |
| Aera | coinage | era/air | 2 syl, VCV | previous round | reg. 2011 | reg. | taken | prior-collision check |
| Nera | Italian | black (fem.) | 2 syl, CVCV | previous round | reg. 1994 | reg. | taken | prior-collision check |
| Elara | Greek myth / Jupiter moon | - | 3 syl, VCVCV | previous round | reg. 1996 | reg. | taken | prior-collision check |
| Elyra | coinage | - | 3 syl, VCVCV | previous round | reg. 2008 | reg. | taken | prior-collision check |
| Veyra | coinage | - | 2 syl, CVCV | previous round | reg. 2004 | reg. | taken | prior-collision check |
| Veyla | coinage | - | 2 syl, CVCV | previous round | reg. 2005 | reg. | taken | prior-collision check |
| Veyro | coinage | - | 2 syl, CVCV | previous round | reg. 2015 | reg. | taken | prior-collision check |
| Onera | coinage / FR acronym | - | 3 syl, VCVCV | previous round | reg. 2000 | reg. | taken | prior-collision check |
| Viora | coinage | - | 2 syl, CVCV | previous round | reg. 1999 | reg. | taken | prior-collision check |
| Aven | coinage | - | 2 syl, VCVC | previous round | reg. 1995 | reg. | taken | prior-collision check |
| Tavo | coinage | - | 2 syl, CVCV | neutral, abstract | reg. 2000 | reg. | taken | eliminated |
| Revo | coinage | revolution | 2 syl, CVCV | neutral, abstract | reg. 1995 | reg. | taken | eliminated |
| Moku | Japanese-like | - | 2 syl, CVCV | neutral, abstract | reg. 2004 | reg. | taken | eliminated |
| Talo | Finnish | house | 2 syl, CVCV | neutral, abstract | reg. 1999 | reg. | taken | eliminated |
| Kivi | Finnish | stone | 2 syl, CVCV | neutral, abstract | reg. 1998 | reg. | taken | eliminated |
| Koda | coinage | - | 2 syl, CVCV | neutral, abstract | reg. 1995 | reg. | taken | eliminated |
| Orvo | coinage | - | 2 syl, VCV | neutral, abstract | reg. 1999 | reg. | taken | eliminated |
| Kolo | Czech/Slavic | wheel, circle; Slavic round dance | 2 syl, CVCV | neutral, abstract | reg. 2000 | reg. | taken | eliminated |
| Ruka | Czech/Slavic | hand | 2 syl, CVCV | neutral, abstract | reg. 1996 | reg. | taken | eliminated |
| Dono | coinage/Japanese | - | 2 syl, CVCV | neutral, abstract | reg. 2001 | reg. | taken | eliminated |
| Teso | Italian/Spanish | taut / treasure-ish | 2 syl, CVCV | neutral, abstract | reg. 2001 | reg. | taken | eliminated |
| Varo | coinage | - | 2 syl, CVCV | neutral, abstract | reg. 2004 | reg. | taken | eliminated |
| Sobo | coinage | - | 2 syl, CVCV | neutral, abstract | reg. 1996 | reg. | taken | eliminated |
| Rodo | coinage | - | 2 syl, CVCV | neutral, abstract | reg. 1998 | reg. | taken | eliminated |
| Muvo | coinage | move | 2 syl, CVCV | neutral, abstract | reg. 2002 | reg. | taken | eliminated |
| Polo | Italian/English | - | 2 syl, CVCV | neutral, abstract | reg. 1998 | reg. | taken | eliminated |
| Tuvo | Spanish | he had | 2 syl, CVCV | neutral, abstract | reg. 2002 | reg. | taken | eliminated |
| Nuvo | coinage | new | 2 syl, CVCV | neutral, abstract | reg. 1994 | reg. | taken | eliminated |
| Zeno | Greek name | - | 2 syl, CVCV | neutral, abstract | reg. 1995 | reg. | taken | eliminated |
| Ludo | Latin | I play | 2 syl, CVCV | neutral, abstract | reg. 2003 | reg. | taken | eliminated |
| Pello | coinage | - | 2 syl, CVCV | neutral, abstract | reg. 1998 | reg. | taken | eliminated |
| Vimo | coinage | - | 2 syl, CVCV | neutral, abstract | reg. 2000 | reg. | taken | eliminated |
| Lumo | coinage | light | 2 syl, CVCV | neutral, abstract | reg. 1998 | reg. | taken | eliminated |
| Kavo | coinage | - | 2 syl, CVCV | neutral, abstract | reg. 1996 | reg. | taken | eliminated |
| Tero | Greek/Spanish name | - | 2 syl, CVCV | neutral, abstract | reg. 1997 | reg. | taken | **→ Top 20** |
| Savo | Finnish region | - | 2 syl, CVCV | neutral, abstract | reg. 1999 | reg. | taken | eliminated |
| Ovo | Latin/Italian | egg | 2 syl, VCV | neutral, abstract | reg. 1996 | reg. | taken | eliminated |
| Tarn | English | mountain lake | 1 syl, CVC | neutral, abstract | reg. 1996 | reg. | taken | eliminated |
| Orvan | coinage | - | 2 syl, VCVC | neutral, abstract | reg. 2015 | reg. | taken | eliminated |
| Kestrel | English | small falcon | 2 syl, CVCVC | neutral, abstract | reg. 1994 | reg. | taken | eliminated |
| Tovan | coinage | - | 2 syl, CVCVC | neutral, abstract | reg. 2002 | reg. | taken | eliminated |
| Varik | coinage | - | 2 syl, CVCVC | neutral, abstract | reg. 1998 | free | taken | eliminated |
| Ostrov | Slavic | island | 2 syl, VCVC | neutral, abstract | reg. 2001 | reg. | taken | **→ Top 20** |
| Morav | Czech (Morava) | Moravia | 2 syl, CVCVC | neutral, abstract | reg. 2003 | free | taken | eliminated |
| Halden | Norwegian town | - | 2 syl, CVCVC | neutral, abstract | reg. 1996 | reg. | taken | eliminated |
| Selvan | Tamil name / coinage | - | 2 syl, CVCVC | neutral, abstract | reg. 1999 | free | taken | eliminated |
| Kovan | coinage / Turkish | beehive (TR 'kovan') | 2 syl, CVCVC | neutral, abstract | reg. 1996 | reg. | taken | eliminated |
| Domik | Slavic | little house | 2 syl, CVCVC | neutral, abstract | reg. 2002 | reg. | taken | **→ Top 20** |
| Ambrel | coinage | - | 2 syl, VCVC | neutral, abstract | reg. 1999 | reg. | taken | eliminated |
| Solen | Scandinavian | the sun | 2 syl, CVCVC | neutral, abstract | reg. 2001 | reg. | taken | eliminated |
| Vardo | Romani / Norwegian | wagon / Vardø town | 2 syl, CVCV | neutral, abstract | reg. 2007 | reg. | taken | eliminated |
| Ruvik | coinage | - | 2 syl, CVCVC | neutral, abstract | reg. 2005 | free | taken | eliminated |
| Tolvan | Swedish | twelve-ish | 2 syl, CVCVC | neutral, abstract | reg. 2002 | free | taken | eliminated |
| Soso | Georgian name | - | 2 syl, CVCV | neutral, abstract | reg. 1998 | reg. | taken | eliminated |
| Mimo | Czech/Italian | outside / mime | 2 syl, CVCV | neutral, abstract | reg. 1995 | reg. | taken | eliminated |
| Ovivo | coinage | - | 3 syl, VCVCV | neutral, abstract | reg. 1999 | reg. | taken | eliminated |
| Tavat | coinage | - | 2 syl, CVCVC | neutral, abstract | reg. 2004 | reg. | taken | eliminated |
| Kokon | Czech/Slavic | cocoon | 2 syl, CVCVC | neutral, abstract | reg. 1998 | reg. | taken | eliminated |
| Nomo | coinage / Greek nomos | law | 2 syl, CVCV | neutral, abstract | reg. 1998 | reg. | taken | eliminated |
| Olo | coinage | - | 2 syl, VCV | neutral, abstract | reg. 1998 | reg. | taken | eliminated |
| Ono | Czech/Hawaiian | it / delicious | 2 syl, VCV | neutral, abstract | reg. 1995 | reg. | taken | eliminated |
| Aviva | Hebrew | spring | 3 syl, VCVCV | neutral, abstract | reg. 1996 | reg. | taken | eliminated |
| Holm | Nordic | islet | 1 syl, CVC | neutral, abstract | reg. 1996 | reg. | taken | eliminated |
| Kinu | Japanese | silk | 2 syl, CVCV | neutral, abstract | reg. 2003 | reg. | taken | eliminated |

---

## C. Elimination report

### C1. Previous-round collision claims, independently re-checked

| Name | Previous claim | Independent result (this session) |
|---|---|---|
| Sora | significant collision | CONFIRMED significant: OpenAI Sora video app, iOS+Android [verified] |
| Vela | significant collision | CONFIRMED: Vela Software (Constellation Software group) and others [verified] |
| Aera | significant collision | CONFIRMED: Aera Technology, decision-intelligence platform [verified]; fragrance device not verified |
| Nera | significant collision | NOT CONFIRMED: no software company found in this session |
| Elara | significant collision | CONFIRMED (moderate): Elara Digital, other Elara entities [verified] |
| Elyra | significant collision | CONFIRMED significant: IBM Elyra open-source JupyterLab toolkit [verified] |
| Veyra | significant collision | PARTLY CONFIRMED: Veyra Tarot app on OK.ru [verified]; minor |
| Veyla | significant collision | NOT CONFIRMED: nothing found in this session |
| Veyro | significant collision | NOT VERIFIED: not searched; .com registered |
| Onera | significant collision | NOT CONFIRMED as app; ONERA = French aerospace research agency [background] |
| Viora | significant collision | CONFIRMED significant: several apps incl. a macOS voice assistant 'Viora' [verified] |
| Aven | significant collision | PARTLY CONFIRMED: 'Aven' productivity app on App Store [verified]; Aven fintech [background] |

Result: 6 of 12 previous claims **confirmed** (Sora, Vela, Aera, Elara, Elyra, Viora), 2 **partly confirmed** (Veyra, Aven), 3 **not confirmed** (Nera, Veyla, Onera as an app; ONERA aerospace is background knowledge), 1 **not verified** (Veyro). The earlier round's conclusions were broadly right, but not all of its claims were evidenced.

### C2. Names eliminated during screening (162)

| Name | Reason for elimination |
|---|---|
| Svoj | harsh single syllable; spelling svoy/svoj; same Russian-connotation issue as Svoja without its softness |
| Svojo | reads as a grammatical form, not a name; GitHub user taken; kept only as a Svoja fallback |
| Moje | common pronoun in CZ/PL: unsearchable; EN 'MO-jee' unclear |
| Vlasta | a person's name; RU 'vlast' = power |
| Samo | heavily used word and name; .com/.app taken |
| Egen | Egen (egen.ai) - large cloud/data/AI services firm with GitHub org 'egen' (concourse-tutorial 871*) [verified] |
| Eget | reads as 'egg-et'/'get'; weak |
| Sjalv | unpronounceable for EN/CZ without diacritics |
| Oma | German 'Oma' = grandma; OMA standards body; 'OMA Online' app |
| Omaz | arbitrary suffix; no meaning carried |
| Sajat | diacritic lost; EN 'sa-JAT' unclear |
| Sui | Sui blockchain (Mysten Labs) - major crypto platform [background] |
| Meum | 'meum et tuum' is a legal phrase; EN 'MEE-um' weak, sounds like 'museum' |
| Propria | generic real-estate/'proprietary' feel |
| Idios | reads as 'idiot' (same root) |
| Autos | = cars in many languages |
| Sva | too short; reads as abbreviation |
| Swaraj | strong political/historical ownership by Indian independence movement |
| Svaro | Czech 'svár' = strife/discord - negative for a peer-harmony product |
| Allodia | longer, Alodia = medieval Nubian kingdom; Allod is stronger |
| Odal | Odal/Othala rune is an ADL-listed neo-Nazi hate symbol [verified] - disqualifying |
| Othal | same hate-symbol association |
| Dominus | means 'master' - contradicts 'no master device' |
| Sovren | Sovren = resume-parsing software (now Textkernel) [background] |
| Mio | Mio GPS/fitness brands [background]; too short to own |
| Proprio | common word; unsearchable |
| Eigen | Eigen C++ linear-algebra library (very large OSS) [background] |
| Volna | 'Volna' is the mobile brand of KTK Telecom in occupied Crimea [verified] + several Russian apps - reputational risk |
| Volny | diacritic lost; 'volny' looks like a typo |
| Svoboda | common surname + political parties; long |
| Wolna | 'w' pronounced 'v' only by Slavs; EN reads 'WOLL-na' |
| Fri | = Friday abbreviation; unsearchable |
| Fria | weak; Spanish 'fría' = cold |
| Frey | common surname; no product meaning |
| Vapaa | double 'aa' awkward in EN |
| Liber | crowded (Liberapay, Libera, LibreOffice); 'liber' also = book |
| Libera | many brands; Libera political org (IT) |
| Eleuthera | 5 syllables |
| Azad | political connotations (Azad Kashmir) |
| Vola | VOLA bathroom brand [background]; generic |
| Roam | crowded (Roam Research etc.) |
| Vandra | travel-brand feel; .com/.app taken |
| Fara | generic; RO 'fără' = without |
| Ferd | reads 'nerd/turd' |
| Leid | German 'Leid' = suffering |
| Parem | EN 'pa-REM' sounds like REM sleep; weaker than Pares |
| Pari | FR 'pari' = bet; gambling association |
| Paro | ES 'paro' = unemployment/strike |
| Isos | ISOs (disk images); reads as plural of ISO |
| Una | generic article in IT/ES |
| Mutua | Spanish insurance/health-mutual term |
| Simul | reads as 'simulation' |
| Comes | EN reads as verb 'comes' |
| Socia | reads as 'social' |
| Druh | awkward CZ connotation; EN unpronounceable 'h' |
| Parta | EN 'party'-like; Parta = Czech brands |
| Spolu | SPOLU = Czech political coalition (2021-) - strong political association [background] |
| Druzina | military connotation |
| Sobor | religious/political |
| Zadruga | 3 syllables, cooperative/agrarian feel |
| Kith | KITH fashion brand; 'th' |
| Kin | crowded (Kin crypto, Kin app) |
| Covey | search dominated by Stephen Covey/FranklinCovey (round 2) |
| Ami | crowded; AMI = abbreviation (BIOS vendor, etc.) |
| Amis | Amis = Taiwanese people; generic |
| Nakama | strong One Piece fandom ownership; Nakama = Heroic Labs game-server OSS [background] |
| Pamoja | 3 syllables; many NGO uses |
| Ubuntu | Ubuntu Linux - disqualifying |
| Whanau | culturally specific; 'wh' = 'f' |
| Lag | EN 'lag' = latency - fatal for a connectivity product |
| Felag | EN reads 'fee-lag'; 'lag' |
| Sammen | EN 'salmon/semen' mis-hearings |
| Tilsammans | too long (only free .com found - illustrative) |
| Yhdessa | unpronounceable for EN/CZ |
| Tok | TikTok; Toki Pona; too short |
| Proud | EN 'proud' - wrong meaning |
| Trvat | unpronounceable for EN ('trvt'); only free .com - illustrative |
| Dal | Dal = lentils (IN); unsearchable |
| Prechod | diacritics lost; = crosswalk |
| Iter | ITER fusion reactor; 'iterate' |
| Itera | sounds like 'iterate'; crowded |
| Via | VIA Technologies; generic |
| Viam | Viam robotics platform [background] |
| Transit | generic; Transit app |
| Passa | generic |
| Vado | weak; 'avocado' |
| Strada | crowded |
| Andante | musical term; 3 syllables |
| Rhoe | spelling unguessable |
| Odos | reads 'odious' |
| Poros | Greek island; 'porous' |
| Diodos | reads 'diodes' |
| Vind | Dutch 'vind' = find; weak |
| Ferja | transport metaphor (rejected in round 1) |
| Meander | aimless connotation |
| Wend | archaic, 'w' for CZ |
| Ford | Ford Motor |
| Onward | generic |
| Rovi | Rovi Corporation (TV guide data, now Xperi) [background] |
| Rova | close to Rovo/Rovio |
| Arova | generic -ova pattern; 'Arova Fitness' app [verified] |
| Avela | 5 App Store apps named Avela (pill reminder, couples, calorie coach) [verified] |
| Elova | 'Elova' period tracker app [verified]; generic pattern |
| Nivra | 8 exact GitHub repos incl. NivraLabs (on-chain arbitration) [verified] |
| Oryva | 6 exact GitHub repos (small) [verified]; 'Ory' = Ory identity OSS (major) [background] |
| Tavo | Mac App Store 'Tavo - AI Stories' + 'Tavo Pass' [verified]; Tavotto (654*) on GitHub |
| Revo | Revo Uninstaller and many brands [background] |
| Moku | Moku (Liquid Instruments test hardware) [background] |
| Talo | Talo = open-source game backend [background] |
| Kivi | homophone of Kivy (Python UI framework) [background] |
| Koda | Czech audience hears 'Škoda'; Koda = many brands |
| Orvo | no meaning; reads 'orvo' ~ 'Orbo' |
| Kolo | 7 App Store apps named Kolo (dating, home design...) [verified] |
| Ruka | Ruka = Finnish ski resort; Japanese 'ruka' |
| Dono | 'donation' feel |
| Teso | ES 'teso' = hill; slang |
| Varo | Varo Bank (US neobank) [background] |
| Sobo | childish |
| Rodo | Rodo = Spanish car-subscription brand [background]; 'rodeo' |
| Muvo | Creative MuVo MP3 players [background] |
| Polo | VW Polo, Ralph Lauren |
| Tuvo | Spanish verb form |
| Nuvo | Nuvo = many (NuVo audio) [background] |
| Zeno | Zeno (philosopher), Zenodo, Zeno fintech |
| Ludo | Ludo board game |
| Pello | Pello = Finnish town; weak |
| Vimo | no meaning; Vimeo proximity |
| Lumo | Proton Lumo AI assistant (2025) [background] - significant |
| Kavo | Kavo dental equipment [background]; CZ 'kafe' |
| Savo | region name |
| Ovo | OVO Energy, OVO Sound, OVO (ID payment app) |
| Tarn | EN 'tarn' unknown to most; 'darn' |
| Orvan | no meaning |
| Kestrel | Kestrel = .NET web server (Microsoft) [background] |
| Tovan | no meaning |
| Varik | no meaning; .app free but nothing to build on |
| Morav | regional name; .app free |
| Halden | Halden (prison, town) |
| Selvan | common Tamil name |
| Kovan | weak in EN/CZ |
| Ambrel | no meaning; 'umbrella' |
| Solen | Solen = razor clam; generic |
| Vardo | culturally specific |
| Ruvik | Ruvik = villain in 'The Evil Within' [background] |
| Tolvan | no meaning |
| Soso | 'so-so' = mediocre; Stalin's nickname |
| Mimo | Czech 'mimo' = 'out of / offline' - wrong for a connectivity product |
| Ovivo | Ovivo = water-treatment company [background] |
| Tavat | no meaning |
| Kokon | isolation connotation |
| Nomo | NOMO brands; 'no more' |
| Olo | Olo Inc. (NYSE, restaurant software) [background] |
| Ono | Czech pronoun 'ono' = 'it'; Yoko Ono |
| Aviva | Aviva insurance (major) |
| Kaveri | 7 App Store apps (Kaveri Gold, supermarket...) [verified]; Indian government 'KAVERI' system |
| Holm | Mac App Store 'Holm: Organize & Backup Media' [verified]; Holm Security [background] |
| Pelago | Pelago by Singapore Airlines app [verified] |
| Isono | 'ISO' prefix looks technical/standards |
| Ryo | pronunciation split (ree-oh/rye-oh); common JP name |
| Kinu | no conceptual link |
| Spolek | Czech-only; legal-entity term |
| Propra | 'Propra for Operators/Managers' B2B apps [verified] |

---

## D. Top 20

### Scoring method

Ten criteria, each 1–10. For *Collisions* and *Trademark risk*, 10 means
**low** risk. Weights follow the brief: **very high = 3, high = 2.** The
overall score is the weighted average. **All scores are subjective
judgments** that use the verified evidence as input. Per the brief, a
serious technology collision pulls the overall score down hard.

| Weight 3 | Weight 2 |
|---|---|
| Distinctiveness, Pronunciation (CZ+EN), Memorability, Platform potential, Collisions, Trademark risk | Personality, Conceptual relevance, Spelling, SEO |

| # | Name | Dist | Pron | Mem | Plat | Pers | Concept | Spell | Collis | SEO | TM | **Overall** |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| 1 | Svoja | 8 | 6 | 7 | 8 | 8 | 9 | 5 | 8 | 6 | 6 | **7.1** |
| 2 | Sodal | 7 | 7 | 6 | 7 | 6 | 8 | 7 | 8 | 6 | 6 | **6.8** |
| 3 | Kamo | 5 | 9 | 8 | 7 | 8 | 6 | 9 | 5 | 4 | 5 | **6.6** |
| 4 | Huru | 6 | 8 | 8 | 7 | 7 | 7 | 9 | 4 | 5 | 4 | **6.4** |
| 5 | Allod | 8 | 7 | 6 | 6 | 7 | 9 | 5 | 5 | 6 | 5 | **6.3** |
| 6 | Volno | 6 | 7 | 7 | 7 | 7 | 8 | 7 | 5 | 4 | 5 | **6.3** |
| 7 | Ostrov | 6 | 7 | 7 | 7 | 7 | 7 | 7 | 5 | 4 | 5 | **6.2** |
| 8 | Suum | 8 | 4 | 5 | 6 | 6 | 9 | 4 | 7 | 6 | 6 | **6.1** |
| 9 | Pares | 5 | 6 | 6 | 7 | 6 | 9 | 7 | 7 | 3 | 5 | **6.1** |
| 10 | Domik | 5 | 8 | 7 | 6 | 7 | 6 | 8 | 4 | 4 | 5 | **6.0** |
| 11 | Kintsu | 8 | 7 | 7 | 7 | 8 | 8 | 6 | 3 | 4 | 3 | **6.0** |
| 12 | Ambo | 4 | 9 | 8 | 6 | 6 | 7 | 9 | 3 | 3 | 4 | **5.8** |
| 13 | Kune | 8 | 5 | 6 | 7 | 6 | 8 | 7 | 3 | 5 | 4 | **5.8** |
| 14 | Avren | 5 | 7 | 6 | 7 | 5 | 2 | 6 | 6 | 6 | 5 | **5.6** |
| 15 | Relya | 4 | 6 | 5 | 7 | 5 | 4 | 5 | 6 | 6 | 5 | **5.3** |
| 16 | Tero | 3 | 9 | 7 | 6 | 5 | 2 | 9 | 4 | 3 | 4 | **5.3** |
| 17 | Brod | 5 | 6 | 7 | 5 | 6 | 6 | 7 | 4 | 3 | 4 | **5.3** |
| 18 | Selv | 5 | 5 | 6 | 6 | 6 | 8 | 5 | 4 | 3 | 4 | **5.2** |
| 19 | Rovia | 3 | 8 | 7 | 7 | 6 | 6 | 7 | 2 | 3 | 3 | **5.2** |
| 20 | Nivora | 2 | 8 | 5 | 7 | 4 | 2 | 7 | 2 | 4 | 3 | **4.4** |

Positions 14–20 are included mainly because the brief asked for the
previous-round favorites (Rovia, Nivora, Avren, Relya) to be evaluated
independently. They score low.

### Candidate cards

**1. Svoja**: *SVOY-ah* (CZ: "svo-ja"). An English reader may say *SVO-jah*; that's a risk.
- **Origin:** Slavic "one's own" (feminine). HR/SR/SL/SK *svoja*; CZ *svoje/svá*; PL *swoja*; RU *своя (svoya)*.
- **Personality:** quietly proud, grounded, personal. "Mine, on my terms."
- **Why it fits:** it states the philosophy ("my devices are mine") directly, in the founder's language family. It belongs to nobody's ecosystem.
- **Strengths:** distinctive in tech; a strong story; two syllables; works as "Svoja for macOS", "Svoja Core", "Svoja Share".
- **Weaknesses:** spelling after hearing in English (svoya / svoia / svoja); "sv-" onset unusual in English; a common adjective in several Slavic languages (search noise in those markets).
- **Existing usage:** no company or product found in web search [verified]; 0 iOS/macOS apps with that name [verified].
- **GitHub:** username `svoja` **free** [verified]; 21 repos match the substring, 1 exact "Svoja" repo with 0 stars [verified]: negligible.
- **Domains:** `svoja.app` **unregistered**, `svoja.dev` **unregistered** [verified]; `svoja.com` registered 2002, no HTTP response (use unknown); `svoja.cz` registered; `svoja.eu` registered [verified].
- **Collision/TM risk:** no obvious software conflict found. **Connotation risk:** in Russian, *svoi/svoya* ("our own people") has reportedly been used in pro-war messaging around the "SVO". I could **not verify** this in this session; it needs native-speaker review (RU, UA, PL, HR, SR, SL, SK, BG). Trademark not searched.
- **Overall: 7.1**

**2. Sodal**: *SOH-dal* (CZ identical).
- **Origin:** Latin *sodalis* (companion, comrade); English *sodality* (fellowship).
- **Personality:** loyal, collegial, slightly classical.
- **Why it fits:** devices as companions of equal standing.
- **Strengths:** short; same pronunciation in CZ and EN; no exact product found.
- **Weaknesses:** "soda" association; *sodality* has a Catholic-fellowship sense; the meaning is opaque without the story.
- **Existing usage:** no exact company/app found [verified]; 0 App Store apps [verified]; near: Sodales Solutions, Sodality Technologies (trademark owner of a social app called RLLY) [verified].
- **GitHub:** 0 exact repos; near: *sodalite* (rpm-ostree desktop, 208★) and *Sodalite* (Jellyfin client for Apple TV) [verified]; username taken.
- **Domains:** `.com` registered 2003 (empty page); `.app`, `.dev` registered; `sodal.cz` **unregistered** [verified].
- **Risk:** low to moderate. Trademark not searched.
- **Overall: 6.8**

**3. Kamo**: *KAH-mo*.
- **Origin:** Czech slang *kámo* ("buddy, mate").
- **Personality:** friendly, informal, approachable. Roku-like in sound.
- **Why it fits:** devices as mates of equal rank. Very easy everywhere.
- **Strengths:** the best pronunciation and spelling of all candidates; memorable.
- **Weaknesses:** the meaning is only Czech/Slovak. In **Japanese, *kamo* (鴨) = duck** [verified], and colloquially "an easy mark/sucker" [background]: risky for a privacy product. Kamo River (Kyoto) dominates search [verified]. The playful tone may undercut "native infrastructure".
- **Existing usage:** 3 small iOS apps ("Kamo" speed camera, "KAMO" game, "Kamo Photo") [verified]; KDE's webcam app *Kamoso* [verified, near].
- **GitHub:** no exact repo in the top results; *Kamon* (distributed tracing, 1426★) is a near-miss [verified]; username taken.
- **Domains:** `.com` registered 1998; `.app`, `.dev`, `.cz` registered [verified].
- **Overall: 6.6**

**4. Huru**: *HOO-roo*.
- **Origin:** Swahili "free" (cf. *Uhuru*, "freedom").
- **Personality:** energetic, optimistic.
- **Why it fits:** freedom from ecosystems.
- **Strengths:** very easy; distinctive sound; to Czech ears it echoes "hurá".
- **Weaknesses:** **two App Store apps**: "Huru: AI Mock Interview Prep" and "Huru: Zero Balance UAE Account" (fintech) [verified]; Code for Africa's *HURUmap* [verified]; borrowed-culture concern (a word without roots in the project).
- **GitHub:** no exact repo in the top results [verified]; username taken.
- **Domains:** `.com` registered 1999; `.app` registered [verified].
- **Overall: 6.4**

**5. Allod**: *AL-od* (CZ "alod", a historical term known in Czech).
- **Origin:** medieval law. An *allodium* is land held outright, with no lord above it.
- **Personality:** principled, independent, a little scholarly.
- **Why it fits:** the most precise metaphor in the pool. Your devices are allodial property, not fiefs of Apple or Google.
- **Strengths:** distinctive; a deep story.
- **Weaknesses:** most people don't know the word; double-L spelling; **near-homophone of *Allot Ltd.*, a NASDAQ network-intelligence and security vendor** [verified], i.e. the networking category; *Allods Online* game [verified].
- **GitHub:** 0 exact repos; Allods game projects [verified]; username taken.
- **Domains:** `.com` registered 2000; `.app` registered [verified].
- **Overall: 6.3**

**6. Volno**: *VOL-no*.
- **Origin:** Czech "free time / freely".
- **Personality:** relaxed, unforced.
- **Why it fits:** freedom without the political charge of "libre".
- **Weaknesses:** Russian *вольно* is the military command "at ease!" [background]; Slavic-only meaning; weak for SEO.
- **Existing usage:** nothing exact on the web [verified]; App Store [not verified].
- **GitHub:** 1 exact repo (0★); near: *volnoti* (Linux volume notifications) [verified].
- **Domains:** `.com` registered 2012; `.app` registered [verified].
- **Overall: 6.3**

**7. Ostrov**: *OS-trov*.
- **Origin:** Slavic "island". The archipelago metaphor: sovereign islands that trade freely.
- **Personality:** calm, independent, a little romantic.
- **Strengths:** a strong platform metaphor (each device an island); "OS" at the start is a happy accident.
- **Weaknesses:** Czech town Ostrov ("Ostrov v mobilu" app) plus a game [verified]; Russian-sounding; search noise.
- **GitHub:** [not verified] (rate limit).
- **Domains:** `.com` registered 2001; `.app` registered [verified].
- **Overall: 6.2**

**8. Suum**: *SOO-um*.
- **Origin:** Latin, "one's own" (*suum cuique*, "to each his own").
- **Strengths:** a perfect concept; rare.
- **Weaknesses:** the double "u" is unclear in both languages; poor spelling after hearing.
- **Existing usage:** 2 iOS apps (Suum Marketplace, a Thai app) [verified].
- **GitHub:** 1 exact repo (3★) [verified].
- **Domains:** `.com` registered 2003; `.app` registered [verified].
- **Overall: 6.1**

**9. Pares**: *PAH-res* (EN risk: "pairs").
- **Origin:** Latin "equals" (*primus inter pares*). No device is first.
- **Strengths:** the most exact expression of the peer architecture.
- **Weaknesses:** Spanish *pares* ("pairs, even numbers") floods search; **PARES AI** (a Y Combinator real-estate company) [verified]; reads as "two" again.
- **Existing usage:** 0 App Store apps [verified].
- **GitHub:** 0 exact repos [verified].
- **Domains:** `.com` registered 2010; `.app` registered [verified].
- **Overall: 6.1**

**10. Domik**: *DOH-mik*.
- **Origin:** Slavic "little house". A local-first home for devices.
- **Weaknesses:** 2 iOS apps ("Domik Tracker: Home Chores", "Domik: Reminders") [verified]; 2 small exact GitHub repos [verified]; a home-automation feel.
- **Domains:** `.com` registered 2002; `.app` registered [verified].
- **Overall: 6.0**

**11. Kintsu**: *KIN-tsoo*.
- **Origin:** Japanese *kintsugi*, mending broken pottery with gold. Joining separate ecosystems.
- **Strengths:** a beautiful concept.
- **Weaknesses / collision:** **Kintsu is a funded liquid-staking protocol on Monad ($4M seed)** [verified]. That's software and crypto, so it gets **disqualified despite a high concept score.**
- **Overall: 6.0**

**12. Ambo**: *AM-bo*.
- **Origin:** Latin "both".
- **Weaknesses:** 4 App Store apps (Catholic prayer, SFA, SID) [verified]; AmboVent (208★) on GitHub [verified]; Ambo mineral water (Ethiopia) [background]; "both" implies two.
- **Overall: 5.8**

**13. Kune**: *KOO-neh* (EN ambiguous).
- **Origin:** Esperanto "together".
- **Collision:** **`comunes/kune`, a free/open-source federated collaborative social network (138★)** [verified]. That's an exact-name OSS project in a neighboring space, which the brief rates as worse than an unrelated company. *Kunena* forum (1730★) is a near-miss.
- **Domains:** `.com` registered 2001; `.app` registered [verified].
- **Overall: 5.8**

**14. Avren**: no meaning (previous round).
- **Findings:** nothing on the web [verified]; 0 App Store apps [verified]; 8 tiny exact GitHub repos [verified]; `.com` registered 2013, `.app` registered.
- **Verdict:** clean but empty. Sounds like "oven/raven".
- **Overall: 5.6**

**15. Relya**: "rely" + a (previous round).
- **Findings:** App Store and GitHub [not verified] (errors/rate limits); `.com` registered 2012; `.app` registered.
- **Verdict:** the "-ya" ending reads as generic; "rely" is literal.
- **Overall: 5.3**

**16. Tero**:
- **Findings:** *abstracta/tero*, a "collaborative and secure AI agents platform" (125★) [verified]; TeroSubtitler (470★) [verified]; 2 App Store apps [verified].
- **Overall: 5.3**

**17. Brod**: Czech "ford" (crossing a river on your own feet).
- **Collision:** **`kafka4beam/brod`, the Apache Kafka client for Erlang/Elixir (687★)** [verified]: a well-known developer library. English readers hear "bro".
- **Overall: 5.3**

**18. Selv**: Nordic "self".
- **Findings:** "Selv-a" (AI self-reflection app) and "Selv Skin" [verified]; pronunciation is split (DA "sel" / EN "selv").
- **Overall: 5.2**

**19. Rovia**: previous favorite.
- **Collisions:** 4 App Store apps ("Rovia: Unlock your RSUs", "Rovia: Speed & Drive Tracker"...) [verified]; 8 exact GitHub repos incl. an "AI enterprise meeting platform" [verified]; Rovia travel company (Plano, TX) [verified]; sound-alikes **Rovio** (Angry Birds) and **Atlassian Rovo** (AI product) [verified].
- **Verdict:** eliminated on the brief's own rule.
- **Overall: 5.2**

**20. Nivora**: previous favorite.
- **Collisions:** Google Play developer "Nivora" [verified]; 4 App Store apps incl. **"NIVORA - Smart Ring"** (consumer hardware) [verified]; 5 exact GitHub repos incl. an Android AI workstation [verified].
- **Verdict:** typical of the -ora pattern the brief bans.
- **Overall: 4.4**

---

## E. Top 10 (rigorous shortlist)

| # | Name | Overall | Decisive factor |
|---|---|---|---|
| 1 | **Svoja** | 7.1 | Best concept fit; cleanest digital footprint (`.app`/`.dev` free, GitHub name free, 0 apps). Open: EN spelling, RU connotation. |
| 2 | **Sodal** | 6.8 | Clean and pronounced the same in both languages; meaning needs telling. |
| 3 | **Kamo** | 6.6 | Easiest to say; the Japanese "duck/sucker" meaning and weak SEO hold it back. |
| 4 | **Huru** | 6.4 | Energetic, but an existing UAE fintech app and an AI-interview app share the name. |
| 5 | **Allod** | 6.3 | Best metaphor for "no lord above your devices", but the word is obscure and sits next to Allot (networking). |
| 6 | Volno | 6.3 | Pleasant; Slavic-only meaning; Russian "at ease!". |
| 7 | Ostrov | 6.2 | Strong archipelago idea; town/Russian associations. |
| 8 | Suum | 6.1 | Perfect meaning, poor pronunciation. |
| 9 | Pares | 6.1 | Perfect meaning, Spanish-word SEO, YC company. |
| 10 | Domik | 6.0 | Home metaphor; existing small apps. |

Kintsu (6.0) is deliberately **excluded** from the Top 10 despite tying
Domik, because of its verified crypto-protocol collision.

## F. Top 5: why each deserves further work

1. **Svoja.** The only candidate where meaning, ownability (domains,
   GitHub, app stores) and founder authenticity line up. Two cheap tests
   could make it or kill it: English say/spell, and native-speaker
   connotation review.
2. **Sodal.** The safest of the meaningful names. It needs a story
   ("companions, not satellites") and a check that "soda" doesn't
   dominate first impressions.
3. **Kamo.** Has the most product-name *sound* (like Roku or Sonos). Worth
   testing only if a Japanese-speaker check finds the "kamo = easy mark"
   reading negligible.
4. **Huru.** Phonetically excellent. Only worth pursuing if trademark
   searches show the existing apps don't hold marks in classes 9/36/42.
5. **Allod.** Conceptually the sharpest (sovereign ownership without a
   lord), but it's more likely to be useful as **story vocabulary**
   ("allodial devices") than as the brand. Even if it isn't the name, keep
   the concept.

## G. Naming directions for the next round

1. **Slavic ownership/self vocabulary, spelled for the West.** Svoja proved
   the territory is open. Explore euphonic Slavic roots meaning "own",
   "self", "home-made" or "of us", spelled so English speakers say them
   right (e.g. test *Svoya* vs *Svoja*, and related roots), plus
   native-speaker connotation screens from the start.
2. **Latin and legal sovereignty roots, shortened.** *allodium, sodalis,
   pares, suum* all carry the exact philosophy but come out awkward.
   Develop short, ownable derivatives from these seeds (one seed, many
   forms), and screen against Allot/Sodalite/Spanish words.
3. **Archipelago / sovereign islands.** Each device is an island and the
   platform is the sea between them. Ostrov showed the metaphor's power;
   Holm and Pelago are taken. Search island and sea vocabulary in Nordic,
   Baltic, Greek and Slavic languages.
4. **Everyday companion words** (the *kámo* type) from other languages:
   short, warm CVCV words that mean "mate/buddy" somewhere, screened for
   bad meanings elsewhere (as Kamo's Japanese reading shows).
5. **Stop:** the -ora/-ela/-ova/-yra/-ia coinage family. This round
   verified heavy saturation (Avela 5 apps, Nivora 4 + Play developer,
   Viora, Elyra, Rovia).

---

## H. Final recommendation

**Most promising concept:** *ownership in the founder's own (Slavic)
voice*, meaning the devices are **yours**, not an ecosystem's. The
leading carrier is **Svoja**.

**This isn't a decision.** Svoja scores 7.1/10. That's the best of 194, but
not a clear winner, and below the bar the brief describes. Before adopting
it, these must happen, in this order (the cheapest kill-tests first):

1. **English say/spell test** (10+ native English speakers): hear "SVOY-ah"
   → write it; see "Svoja" → say it. If most write "Svoya" or say
   "SVO-jah", decide between the spelling *Svoya* and the original, or
   drop the name.
2. **Native-speaker connotation review:** Russian, Ukrainian, Polish,
   Croatian, Serbian, Slovenian, Slovak, Bulgarian. Especially, does
   *svoja/svoya* carry pro-war "svoi" connotations for Ukrainian or
   Russian speakers? (Not verified in this session.)
3. **Trademark knockout search:** ÚPV (CZ), EUIPO and national registers
   via TMview, USPTO, WIPO Global Brand Database. Classes **9** (software),
   **42** (SaaS/software services), **38** (data transmission). Include
   phonetic variants *Svoya, Svoia, Svoi*.
4. **Google Play** search (not done in this session) and company
   registers (CZ ARES, EU, UK Companies House).
5. **Reserve the open assets** if 1–3 pass: `svoja.app`, `svoja.dev`, the
   GitHub org `svoja` (all free on 2026-11-03), and ask about the
   registered `svoja.com`. *This is the owner's call. Nothing was
   registered.*
6. **Run Sodal through the same steps in parallel** as the fallback, so a
   failure of Svoja doesn't restart the process.

If Svoja fails steps 1–2, the recommendation is a **new round in
direction G1/G2**, not a fall back to the lower-scoring names.

---

## Sources (selection)

- Svoja web search: no matching entity (2026-11-03); GitHub API `search/repositories?q=svoja` (1 exact repo, 0★)
- Volna = KTK Telecom brand in Crimea: <https://www.comnews.ru/content/102525/2016-06-20/alternativnyy-poluostrov>, <https://novayagazeta.eu/en/articles/2022/06/08/the-wretched-connection>, <https://www.rustore.ru/catalog/app/com.iw_group.volna>
- Odal/Othala rune as hate symbol: <https://www.adl.org/resources/hate-symbol/othala-rune>, <https://en.wikipedia.org/wiki/Odal_(SS_rune)>
- Egen: <https://cuspera.com/products/egen-x-10209>
- Kintsu: <https://www.theblock.co/post/307487/brevan-howard-digital-monad-liquid-staking-protocol-kintsu-funding>, <https://defillama.com/protocol/kintsu>
- Kune (OSS): <https://github.com/comunes/kune>
- Brod (Kafka client): <https://github.com/kafka4beam/brod>
- Tero (AI agents platform): <https://github.com/abstracta/tero>
- Allot Ltd.: <https://en.wikipedia.org/wiki/Allot_Ltd.>
- Rovia: <https://publishersweekly.com/pw/print/20030106/24030-cyat-acquires-rovia.html>, <https://www.datanyze.com/companies/rovia/76989866>; Atlassian Rovo: <https://www.atlassian.com/software/rovo/rovo-waitlist>
- Nivora: <https://www.appbrain.com/dev/Nivora/>
- PARES AI: <https://www.ycombinator.com/companies/pares-ai/jobs>
- Huru: <https://gust.com/companies/milo-enterprises-inc>
- Kamo River / duck: <https://en.wikipedia.org/wiki/Kamo_River>; Kamoso: <https://apps.kde.org/da/kamoso>
- Pelago: <https://apps.apple.com/app/id6480498977>
- Previous-round checks: Sora <https://www.bloomberg.com/news/articles/2025-09-30/openai-releases-social-app-for-sharing-ai-videos-from-sora>; Elyra <https://developer.ibm.com/blogs/open-source-elyra-ai-toolkit-simplifies-data-model-development/>; Aera <https://www.lokad.com/review-of-aeratechnology-com>; Vela <https://craft.co/vela-software>; Elara <https://www.cbinsights.com/company/elara/financials>; Viora <https://apps.apple.com/app/id6760582814>; Veyra <https://ok.ru/app/512004700372>
- App Store data: `itunes.apple.com/search` (US, entity=software and macSoftware), 2026-11-03
- Domains: Verisign WHOIS, Google Registry RDAP, CZ.NIC and EURid WHOIS, 2026-11-03
- Trademarks: **not searched** (TMview rejected automated access)
