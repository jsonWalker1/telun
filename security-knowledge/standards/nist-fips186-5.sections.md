# Section map: nist-fips186-5

- Text file: `_cache/nist/NIST.FIPS.186-5.txt` (local cache, not in Git; fetch with `tools/fetch_cache.sh`)
- Text SHA-256: `eaaebb883ffc0591b6b7dad1f7f53b3581e69eb7b2644fdd695641ffd591f78b` (extracted with pypdf; `=== PDF page N ===` markers)
- PDF SHA-256: `fbb9c7c2ba442f03c57b63b43c888311903c9d0f29f89b06efdebd9b619140c5`
- Line numbers are valid only for this text SHA-256. PDF page = physical page in the PDF (not the printed page number).
- Only headings listed in the table of contents are mapped; unmatched TOC entries are listed at the end.

| § | Title | Lines | PDF pages |
|---|---|---|---|
| 1 | INTRODUCTION | 288–324 | 10–11 |
| 2 | GLOSSARY OF TERMS, ACRONYMS, AND MATHEMATICAL SYMBOLS | 325–325 | 11–11 |
| 2.1 | TERMS AND DEFINITIONS | 326–481 | 11–14 |
| 2.2 | ACRONYMS | 482–504 | 14–15 |
| 2.3 | MATHEMATICAL SYMBOLS | 505–580 | 15–18 |
| 3 | GENERAL DISCUSSION | 581–666 | 18–20 |
| 3.1 | INITIAL SETUP | 667–699 | 20–21 |
| 3.2 | DIGITAL SIGNATURE GENERATION | 700–722 | 21–22 |
| 3.3 | DIGITAL SIGNATURE VERIFICATION AND VALIDATION | 723–799 | 22–25 |
| 4 | THE DIGITAL SIGNATURE ALGORITHM (DSA) | 800–804 | 25–25 |
| 5 | THE RSA DIGITAL SIGNATURE ALGORITHM | 805–809 | 25–25 |
| 5.1 | RSA KEY PAIR GENERATION | 810–863 | 25–26 |
| 5.2 | RSA KEY PAIR MANAGEMENT | 864–890 | 26–27 |
| 5.3 | ASSURANCES | 891–893 | 27–27 |
| 5.4 | PKCS #1 | 894–951 | 27–28 |
| 5.4.1 | Mask Generation Functions in RSASSA-PSS | 952–969 | 28–29 |
| 6 | THE ELLIPTIC CURVE DIGITAL SIGNATURE ALGORITHM (ECDSA) | 970–992 | 29–29 |
| 6.1 | ECDSA DOMAIN PARAMETERS | 993–1004 | 29–29 |
| 6.1.1 | Domain Parameter Generation | 1005–1042 | 29–30 |
| 6.1.2 | Domain Parameter Management | 1043–1054 | 30–31 |
| 6.2 | PRIVATE/PUBLIC KEYS | 1055–1064 | 31–31 |
| 6.2.1 | Key Pair Generation | 1065–1068 | 31–31 |
| 6.2.2 | Key Pair Management | 1069–1078 | 31–31 |
| 6.3 | ECDSA PER-MESSAGE SECRET NUMBER GENERATION | 1079–1089 | 31–31 |
| 6.3.1 | Generation of Per-Message Secret Number for ECDSA | 1090–1096 | 31–32 |
| 6.3.2 | Generation of the Per-Message Secret Number for Deterministic ECDSA | 1097–1106 | 32–32 |
| 6.4 | ECDSA DIGITAL SIGNATURE GENERATION AND VERIFICATION | 1107–1141 | 32–33 |
| 6.4.1 | ECDSA Signature Generation Algorithm | 1142–1181 | 33–34 |
| 6.4.2 | ECDSA Signature Verification Algorithm | 1182–1207 | 34–34 |
| 6.5 | ASSURANCES | 1208–1214 | 34–35 |
| 7 | THE EDWARDS-CURVE DIGITAL SIGNATURE ALGORITHM (EDDSA) | 1215–1221 | 35–35 |
| 7.1 | EDDSA PARAMETERS | 1222–1248 | 35–35 |
| 7.2 | ENCODING | 1249–1264 | 35–36 |
| 7.3 | DECODING | 1265–1290 | 36–36 |
| 7.4 | EDDSA KEY PAIR GENERATION | 1291–1300 | 36–37 |
| 7.5 | KEY PAIR MANAGEMENT | 1301–1304 | 37–37 |
| 7.6 | EDDSA SIGNATURE GENERATION | 1305–1347 | 37–38 |
| 7.7 | EDDSA SIGNATURE VERIFICATION | 1348–1370 | 38–38 |
| 7.8 | THE PREHASH EDWARDS-CURVE DIGITAL SIGNATURE ALGORITHM (HASHEDDSA) | 1371–1383 | 38–39 |
| 7.8.1 | HashEdDSA Signature Generation | 1384–1428 | 39–40 |
| 7.8.2 | HashEdDSA Signature Verification | 1429–1453 | 40–40 |
| 7.8.3 | Differences between EdDSA and HashEdDSA | 1454–1472 | 40–42 |
| App. A | KEY PAIR GENERATION | 1473–1487 | 42–42 |
| A.1 | IFC KEY PAIR GENERATION | 1488–1488 | 42–42 |
| A.1.1 | Criteria for IFC Key Pairs | 1489–1580 | 42–44 |
| A.1.2 | Generation of Random Primes that are Provably Prime | 1581–1644 | 44–46 |
| A.1.3 | Generation of Random Primes that are Probably Prime | 1645–1896 | 46–52 |
| A.2 | ECC KEY PAIR GENERATION | 1897–1916 | 52–53 |
| A.2.1 | ECDSA Key Pair Generation using Extra Random Bits | 1917–1968 | 53–54 |
| A.2.2 | ECDSA Key Pair Generation by Rejection Sampling | 1969–2005 | 54–55 |
| A.2.3 | EdDSA Key Pair Generation | 2006–2042 | 55–56 |
| A.3 | ECDSA PER-MESSAGE SECRET NUMBER GENERATION | 2043–2056 | 56–56 |
| A.3.1 | Per-Message Secret Number Generation Using Extra Random Bits | 2057–2086 | 56–57 |
| A.3.2 | Per-Message Secret Number Generation of Private Keys by Rejection Sampling | 2087–2119 | 57–58 |
| A.3.3 | Per-Message Secret Number Generation for Deterministic ECDSA | 2120–2177 | 58–59 |
| A.4 | RANDOM VALUES MOD N | 2178–2193 | 59–60 |
| A.4.1 | Conversion of a Bit String to an Integer mod n via Modular Reduction | 2194–2216 | 60–60 |
| A.4.2 | Conversion of a Bit String to an Integer mod n via the Discard Method | 2217–2244 | 60–62 |
| App. B | GENERATION OF OTHER QUANTITIES | 2245–2261 | 62–62 |
| B.1 | COMPUTATION OF THE INVERSE VALUE | 2262–2287 | 62–63 |
| B.2 | CONVERSION BETWEEN BIT STRINGS, INTEGERS, AND OCTET STRINGS | 2288–2288 | 63–63 |
| B.2.1 | Conversion of a Bit String to an Integer | 2289–2307 | 63–63 |
| B.2.2 | Conversion of an Integer to a Bit String | 2308–2334 | 63–64 |
| B.2.3 | Conversion of an Integer to an Octet String | 2335–2346 | 64–64 |
| B.2.4 | Conversion of a Bit String to an Octet String | 2347–2373 | 64–65 |
| B.3 | PROBABILISTIC PRIMALITY TESTS | 2374–2442 | 65–66 |
| B.3.1 | Miller-Rabin Probabilistic Primality Test | 2443–2473 | 66–67 |
| B.3.2 | Enhanced Miller-Rabin Probabilistic Primality Test | 2474–2520 | 67–68 |
| B.3.3 | (General) Lucas Probabilistic Primality Test | 2521–2565 | 68–69 |
| B.4 | CHECKING FOR A PERFECT SQUARE | 2566–2603 | 69–70 |
| B.5 | JACOBI SYMBOL ALGORITHM | 2604–2655 | 70–72 |
| B.6 | SHAWE-TAYLOR RANDOM_PRIME ROUTINE | 2656–2737 | 72–74 |
| B.7 | TRIAL DIVISION | 2738–2750 | 74–74 |
| B.8 | SIEVE PROCEDURE | 2751–2791 | 74–75 |
| B.9 | COMPUTE A PROBABLE PRIME FACTOR BASED ON AUXILIARY PRIMES | 2792–2853 | 75–77 |
| B.10 | CONSTRUCT A PROVABLE PRIME (POSSIBLY WITH CONDITIONS) BASED ON CONTEMPORANEOUSLY CONSTRUCTED AUXILIARY PROVABLE PRIMES | 2854–2972 | 77–81 |
| C.1 | THE REQUIRED NUMBER OF ROUNDS OF THE MILLER-RABIN PRIMALITY TESTS | 2973–3015 | 81–82 |
| C.2 | GENERATING PRIMES FOR RSA SIGNATURES | 3016–3053 | 82–83 |
| App. D | REFERENCES | 3054–3156 | 83–86 |
| App. E | REVISIONS (INFORMATIVE) | 3157–3182 | 86–86 |
