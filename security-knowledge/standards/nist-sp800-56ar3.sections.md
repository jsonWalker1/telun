# Section map: nist-sp800-56ar3

- Text file: `_cache/nist/NIST.SP.800-56Ar3.txt` (local cache, not in Git; fetch with `tools/fetch_cache.sh`)
- Text SHA-256: `48b324f139daa744ff33955e4986bc73d444480787ee93789b00d8ff3e97ddcf` (extracted with pypdf; `=== PDF page N ===` markers)
- PDF SHA-256: `6b315e3a91012981f9a88ad62c97ea7d4b170a7746e713f34dd29538ee46f403`
- Line numbers are valid only for this text SHA-256. PDF page = physical page in the PDF (not the printed page number).
- Only headings listed in the table of contents are mapped; unmatched TOC entries are listed at the end.

| § | Title | Lines | PDF pages |
|---|---|---|---|
| 1 | Introduction | 411–432 | 12–12 |
| 2 | Scope and Purpose | 433–457 | 12–13 |
| 3 | Definitions, Symbols and Abbreviations | 458–458 | 13–13 |
| 3.1 | Definitions | 459–830 | 13–20 |
| 3.2 | Symbols and Abbreviations | 831–1039 | 20–25 |
| 4 | Overview of Key-Establishment Schemes | 1040–1103 | 25–26 |
| 4.1 | Key Establishment Preparations | 1104–1180 | 26–28 |
| 4.2 | Key-Agreement Process | 1181–1291 | 28–30 |
| 4.3 | DLC-based Key-Transport Process | 1292–1311 | 30–31 |
| 5 | Cryptographic Elements | 1312–1315 | 31–31 |
| 5.1 | Cryptographic Hash Functions | 1316–1319 | 31–31 |
| 5.2 | Message Authentication Code (MAC) Algorithm | 1320–1342 | 31–31 |
| 5.2.1 | MAC Tag Computation for Key Confirmation | 1343–1368 | 31–32 |
| 5.2.2 | MAC Tag Verification for Key Confirmation | 1369–1374 | 32–32 |
| 5.3 | Random Number Generation | 1375–1379 | 32–32 |
| 5.4 | Nonce | 1380–1447 | 32–34 |
| 5.5 | Domain Parameters | 1448–1462 | 34–34 |
| 5.5.1 | Domain-Parameter Selection/Generation | 1463–1463 | 34–34 |
| 5.5.1.1 | FFC Domain Parameter Selection/Generation | 1464–1522 | 34–35 |
| 5.5.1.2 | ECC Domain-Parameter Selection | 1523–1593 | 35–37 |
| 5.5.2 | Assurances of Domain-Parameter Validity | 1594–1621 | 37–37 |
| 5.5.3 | Domain Parameter Management | 1622–1639 | 37–38 |
| 5.6 | Key-Establishment Key Pairs | 1640–1644 | 38–38 |
| 5.6.1 | Key-Pair Generation | 1645–1649 | 38–38 |
| 5.6.1.1 | FFC Key-Pair Generation | 1650–1653 | 38–38 |
| 5.6.1.1.1 | Using the Approved Safe-Prime Groups | 1654–1663 | 38–38 |
| 5.6.1.1.2 | Using the FIPS 186-Type FFC Parameter-size Sets | 1664–1674 | 38–38 |
| 5.6.1.1.3 | Key-Pair Generation Using Extra Random Bits | 1675–1733 | 38–40 |
| 5.6.1.1.4 | Key-Pair Generation by Testing Candidates | 1734–1783 | 40–41 |
| 5.6.1.2 | ECC Key-Pair Generation | 1784–1794 | 41–41 |
| 5.6.1.2.1 | Key Pair Generation Using Extra Random Bits | 1795–1840 | 41–42 |
| 5.6.1.2.2 | Key Pair Generation by Testing Candidates | 1841–1888 | 42–43 |
| 5.6.2 | Required Assurances | 1889–1934 | 43–44 |
| 5.6.2.1 | Assurances Required by the Key Pair Owner | 1935–2026 | 44–46 |
| 5.6.2.1.1 | Owner Assurance of Correct Generation | 2027–2039 | 46–46 |
| 5.6.2.1.2 | Owner Assurance of Private-Key Validity | 2040–2076 | 46–47 |
| 5.6.2.1.3 | Owner Assurance of Public-Key Validity | 2077–2101 | 47–47 |
| 5.6.2.1.4 | Owner Assurance of Pair-wise Consistency | 2102–2134 | 47–48 |
| 5.6.2.1.5 | Owner Assurance of Possession of the Private Key | 2135–2147 | 48–48 |
| 5.6.2.2 | Assurances Required by a Public Key Recipient | 2148–2232 | 48–50 |
| 5.6.2.2.1 | Recipient Assurance of Static Public-Key Validity | 2233–2242 | 50–50 |
| 5.6.2.2.2 | Recipient Assurance of Ephemeral Public-Key Validity | 2243–2269 | 50–51 |
| 5.6.2.2.3 | Recipient Assurance of the Owner’s Possession of a Static Private Key | 2270–2363 | 51–53 |
| 5.6.2.2.4 | Recipient Assurance of the Owner’s Possession of an Ephemeral Private Key | 2364–2420 | 53–54 |
| 5.6.2.3 | Public Key Validation Routines | 2421–2426 | 54–54 |
| 5.6.2.3.1 | FFC Full Public-Key Validation Routine | 2427–2458 | 54–55 |
| 5.6.2.3.2 | FFC Partial Public-Key Validation Routine | 2459–2476 | 55–55 |
| 5.6.2.3.3 | ECC Full Public-Key Validation Routine | 2477–2513 | 55–56 |
| 5.6.2.3.4 | ECC Partial Public-Key Validation Routine | 2514–2556 | 56–57 |
| 5.6.3 | Key Pair Management | 2557–2557 | 57–57 |
| 5.6.3.1 | Common Requirements on Static and Ephemeral Key Pairs | 2558–2570 | 57–57 |
| 5.6.3.2 | Specific Requirements on Static Key Pairs | 2571–2612 | 57–58 |
| 5.6.3.3 | Specific Requirements on Ephemeral Key Pairs | 2613–2642 | 58–59 |
| 5.7 | DLC Primitives | 2643–2663 | 59–59 |
| 5.7.1 | Diffie-Hellman Primitives | 2664–2664 | 59–59 |
| 5.7.1.1 | Finite Field Cryptography Diffie-Hellman (FFC DH) Primitive | 2665–2693 | 59–60 |
| 5.7.1.2 | Elliptic Curve Cryptography Cofactor Diffie-Hellman (ECC CDH) Primitive | 2694–2724 | 60–61 |
| 5.7.2 | MQV Primitives | 2725–2725 | 61–61 |
| 5.7.2.1 | Finite Field Cryptography MQV (FFC MQV) Primitive | 2726–2773 | 61–62 |
| 5.7.2.1.1 | MQV2 Form of the FFC MQV Primitive | 2774–2782 | 62–62 |
| 5.7.2.1.2 | MQV1 Form of the FFC MQV Primitive | 2783–2793 | 62–62 |
| 5.7.2.2 | ECC MQV Associate Value Function | 2794–2822 | 62–63 |
| 5.7.2.3 | Elliptic Curve Cryptography MQV (ECC MQV) Primitive | 2823–2845 | 63–63 |
| 5.7.2.3.1 | Full MQV Form of the ECC MQV Primitive | 2846–2865 | 63–64 |
| 5.7.2.3.2 | One-Pass Form of the ECC MQV Primitive | 2866–2876 | 64–64 |
| 5.8 | Key-Derivation Methods for Key-Agreement Schemes | 2877–2896 | 64–64 |
| 5.8.1 | Performing the Key Derivation | 2897–2921 | 64–65 |
| 5.8.2 | FixedInfo | 2922–2970 | 65–66 |
| 5.8.2.1 | One-step Key Derivation | 2971–3012 | 66–67 |
| 5.8.2.1.1 | The Concatenation Format for FixedInfo | 3013–3060 | 67–68 |
| 5.8.2.1.2 | The ASN.1 Format for FixedInfo | 3061–3073 | 68–68 |
| 5.8.2.2 | Two-step Key-Derivation (Extraction-then-Expansion) | 3074–3087 | 68–68 |
| 5.8.2.3 | Other Formats for FixedInfo | 3088–3100 | 68–69 |
| 5.9 | Key Confirmation | 3101–3125 | 69–69 |
| 5.9.1 | Unilateral Key Confirmation for Key-Agreement Schemes | 3126–3251 | 69–72 |
| 5.9.2 | Bilateral Key Confirmation for Key-Agreement Schemes | 3252–3291 | 72–73 |
| 5.9.3 | Selecting the MAC and Other Key-Confirmation Parameters | 3292–3368 | 73–75 |
| 6 | Key Agreement Schemes | 3369–3491 | 75–77 |
| 6.1 | Schemes Using Two Ephemeral Key Pairs, C(2e) | 3492–3505 | 77–78 |
| 6.1.1 | C(2e, 2s) Schemes | 3506–3569 | 78–79 |
| 6.1.1.1 | dhHybrid1, C(2e, 2s, FFC DH) Scheme | 3570–3657 | 79–81 |
| 6.1.1.2 | (Cofactor) Full Unified Model, C(2e, 2s, ECC CDH) Scheme | 3658–3720 | 81–82 |
| 6.1.1.3 | MQV2, C(2e, 2s, FFC MQV) Scheme | 3721–3816 | 82–84 |
| 6.1.1.4 | Full MQV, C(2e, 2s, ECC MQV) Scheme | 3817–3886 | 84–85 |
| 6.1.1.5 | Incorporating Key Confirmation into a C(2e, 2s) Scheme | 3887–3927 | 85–86 |
| 6.1.1.5.1 | C(2e, 2s) Scheme with Unilateral Key Confirmation Provided by Party U to Party V | 3928–3975 | 86–87 |
| 6.1.1.5.2 | C(2e, 2s) Scheme with Unilateral Key Confirmation Provided by Party V to Party U | 3976–4029 | 87–88 |
| 6.1.1.5.3 | C(2e, 2s) Scheme with Bilateral Key Confirmation | 4030–4084 | 88–89 |
| 6.1.2 | C(2e, 0s) Schemes | 4085–4120 | 89–90 |
| 6.1.2.1 | dhEphem, C(2e, 0s, FFC DH) Scheme | 4121–4227 | 90–92 |
| 6.1.2.3 | Key Confirmation for C(2e, 0s) Schemes | 4228–4261 | 92–93 |
| 6.2 | Schemes Using One Ephemeral Key Pair, C(1e) Schemes | 4262–4268 | 93–93 |
| 6.2.1 | C(1e, 2s) Schemes | 4269–4330 | 93–94 |
| 6.2.1.1 | dhHybridOneFlow, C(1e, 2s, FFC DH) Scheme | 4331–4568 | 94–99 |
| 6.2.1.3 | MQV1, C(1e, 2s, FFC MQV) Scheme | 4569–4660 | 99–101 |
| 6.2.1.4 | One-Pass MQV, C(1e, 2s, ECC MQV) Scheme | 4661–4771 | 101–103 |
| 6.2.1.5 | Incorporating Key Confirmation into a C(1e, 2s) Scheme | 4772–4785 | 103–103 |
| 6.2.1.5.1 | C(1e, 2s) Scheme with Unilateral Key Confirmation Provided by Party U to Party V | 4786–4846 | 103–105 |
| 6.2.1.5.2 | C(1e, 2s) Scheme with Unilateral Key Confirmation Provided by Party V to Party U | 4847–4890 | 105–106 |
| 6.2.1.5.3 | C(1e, 2s) Scheme with Bilateral Key Confirmation | 4891–4948 | 106–107 |
| 6.2.2 | C(1e, 1s) Schemes | 4949–5011 | 107–108 |
| 6.2.2.1 | dhOneFlow, C(1e, 1s, FFC DH) Scheme | 5012–5168 | 108–112 |
| 6.2.2.3 | Incorporating Key Confirmation into a C(1e, 1s) Scheme | 5169–5178 | 112–112 |
| 6.2.2.3.1 | C(1e, 1s) Scheme with Unilateral Key Confirmation Provided by Party V to Party U | 5179–5230 | 112–113 |
| 6.3 | C(0e, 2s) Schemes | 5231–5311 | 113–115 |
| 6.3.1 | dhStatic, C(0e, 2s, FFC DH) Scheme | 5312–5387 | 115–116 |
| 6.3.2 | (Cofactor) Static Unified Model, C(0e, 2s, ECC CDH) Scheme | 5388–5470 | 116–118 |
| 6.3.3 | Incorporating Key Confirmation into a C(0e, 2s) Scheme | 5471–5484 | 118–118 |
| 6.3.3.1 | C(0e, 2s) Scheme with Unilateral Key Confirmation Provided by Party U to Party V | 5485–5485 | 118–118 |
| U | to Party V | 5486–5542 | 118–120 |
| 6.3.3.2 | C(0e, 2s) Scheme with Unilateral Key Confirmation Provided by Party V to Party U | 5543–5543 | 120–120 |
| V | to Party U | 5544–5586 | 120–121 |
| 6.3.3.3 | C(0e, 2s) Scheme with Bilateral Key Confirmation | 5587–5652 | 121–123 |
| 7 | Rationale for Selecting a Specific Scheme | 5653–5703 | 123–124 |
| 7.1 | Rationale for Choosing a C(2e, 2s) Scheme | 5704–5779 | 124–125 |
| 7.2 | Rationale for Choosing a C(2e, 0s) Scheme | 5780–5805 | 125–126 |
| 7.3 | Rationale for Choosing a C(1e, 2s) Scheme | 5806–5891 | 126–127 |
| 7.4 | Rationale for Choosing a C(1e, 1s) Scheme | 5892–5963 | 127–129 |
| 7.5 | Rationale for Choosing a C(0e, 2s) Scheme | 5964–6035 | 129–130 |
| 7.6 | Summary of Assurances Associated with Key-Agreement Schemes | 6036–6152 | 130–133 |
| 8 | Key Recovery | 6153–6182 | 133–134 |
| 9 | Implementation Validation | 6183–6240 | 134–136 |
| App. A | References | 6241–6241 | 136–136 |
| A.1 | Normative References | 6242–6353 | 136–138 |
| A.2 | Informative References | 6354–6431 | 138–141 |
| App. C | Data Conversions (Normative) | 6432–6432 | 141–141 |
| C.1 | Integer-to-Byte String Conversion | 6433–6448 | 141–141 |
| C.2 | Field-Element-to-Byte String Conversion | 6449–6470 | 141–142 |
| C.3 | Field-Element-to-Integer Conversion | 6471–6477 | 142–142 |
| C.4 | Conversion of a Bit String to an Integer | 6478–6504 | 142–143 |
| App. D | Approved ECC Curves and FFC Safe-prime Groups | 6505–6585 | 143–145 |
| App. E | Revisions (Informative) | 6586–6937 | 145–152 |
