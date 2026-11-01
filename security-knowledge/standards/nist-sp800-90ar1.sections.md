# Section map: nist-sp800-90ar1

- Text file: `_cache/nist/NIST.SP.800-90Ar1.txt` (local cache, not in Git; fetch with `tools/fetch_cache.sh`)
- Text SHA-256: `4f93231efa7446c9376647d62ac8f1e472d62eb244d7fd575a1a8b2f3550dcef` (extracted with pypdf; `=== PDF page N ===` markers)
- PDF SHA-256: `d58e3dac4aaa5971c9a6a20a9bd5c13e2f1930cd1a199c0c00f768e7327355e2`
- Line numbers are valid only for this text SHA-256. PDF page = physical page in the PDF (not the printed page number).
- Only headings listed in the table of contents are mapped; unmatched TOC entries are listed at the end.

| § | Title | Lines | PDF pages |
|---|---|---|---|
| 1 | Introduction | 598–618 | 10–10 |
| 2 | Conformance Testing | 619–625 | 10–10 |
| 3 | Scope | 626–710 | 10–12 |
| 4 | Terms and Definitions | 711–1202 | 12–18 |
| 5 | Symbols and Abbreviated Terms | 1203–1275 | 18–19 |
| 6 | Document Organization | 1276–1327 | 19–20 |
| 7 | Functional Model of a DRBG | 1328–1335 | 20–20 |
| 7.1 | Entropy Input | 1336–1386 | 20–21 |
| 7.2 | Other Inputs | 1387–1401 | 21–21 |
| 7.3 | The Internal State | 1402–1406 | 21–21 |
| 7.4 | The DRBG Mechanism Functions | 1407–1457 | 21–22 |
| 8 | DRBG Mechanism Concepts and General Requirements | 1458–1458 | 22–22 |
| 8.1 | DRBG Mechanism Functions | 1459–1462 | 22–22 |
| 8.2 | DRBG Instantiations | 1463–1479 | 22–22 |
| 8.3 | Internal States | 1480–1534 | 22–23 |
| 8.4 | Security Strengths Supported by an Instantiation | 1535–1613 | 23–24 |
| 8.5 | DRBG Mechanism Boundaries | 1614–1718 | 24–26 |
| 8.6 | Seeds | 1719–1777 | 26–27 |
| 8.6.1 | Seed Construction for Instantiation | 1778–1801 | 27–27 |
| 8.6.2 | Seed Construction for Reseeding | 1802–1814 | 27–27 |
| 8.6.3 | Entropy Requirements for the Entropy Input | 1815–1866 | 27–28 |
| 8.6.4 | Seed Length | 1867–1870 | 28–28 |
| 8.6.5 | Randomness Source | 1871–1877 | 28–28 |
| 8.6.6 | Entropy Input and Seed Privacy | 1878–1888 | 28–28 |
| 8.6.7 | Nonce | 1889–1966 | 28–29 |
| 8.6.8 | Reseeding | 1967–2029 | 29–30 |
| 8.6.9 | Seed Use | 2030–2034 | 30–30 |
| 8.6.10 | Entropy Input and Seed Separation | 2035–2037 | 30–30 |
| 8.7 | Other Input to the DRBG Mechanism | 2038–2048 | 30–30 |
| 8.7.1 | Personalization String | 2049–2186 | 30–32 |
| 8.8 | Prediction Resistance and Backtracking Resistance | 2187–2327 | 32–34 |
| 9 | DRBG Mechanism Functions | 2328–2420 | 34–35 |
| 9.1 | Instantiating a DRBG | 2421–2667 | 35–38 |
| 9.2 | Reseeding a DRBG Instantiation | 2668–2857 | 38–40 |
| 9.3 | Generating Pseudorandom Bits Using a DRBG | 2858–2913 | 40–41 |
| 9.3.1 | The Generate Function | 2914–3160 | 41–44 |
| 9.3.2 | Reseeding at the End of the Seedlife | 3161–3187 | 44–44 |
| 9.3.3 | Handling Prediction Resistance Requests | 3188–3229 | 44–45 |
| 9.4 | Removing a DRBG Instantiation | 3230–3286 | 45–46 |
| 10 | DRBG Algorithm Specifications | 3287–3297 | 46–46 |
| 10.1 | DRBG Mechanisms Based on Hash Functions | 3298–3408 | 46–47 |
| 10.1.1 | Hash_DRBG | 3409–3461 | 47–48 |
| 10.1.1.1 | Hash_DRBG Internal State | 3462–3501 | 48–48 |
| 10.1.1.2 | Instantiation of Hash_DRBG | 3502–3575 | 48–49 |
| 10.1.1.3 | Reseeding a Hash_DRBG Instantiation | 3576–3641 | 49–50 |
| 10.1.1.4 | Generating Pseudorandom Bits Using Hash_DRBG | 3642–3793 | 50–52 |
| 10.1.2 | HMAC_DRBG | 3794–3816 | 52–52 |
| 10.1.2.1 | HMAC_DRBG Internal State | 3817–3907 | 52–53 |
| 10.1.2.2 | The HMAC_DRBG Update Function (Update) | 3908–3978 | 53–54 |
| 10.1.2.3 | Instantiation of HMAC_DRBG | 3979–4054 | 54–55 |
| 10.1.2.4 | Reseeding an HMAC_DRBG Instantiation | 4055–4077 | 55–55 |
| 10.1.2.5 | Generating Pseudorandom Bits Using HMAC_DRBG | 4078–4189 | 55–57 |
| 10.2 | DRBG Mechanism Based on Block Ciphers | 4190–4202 | 57–57 |
| 10.2.1 | CTR_DRBG | 4203–4410 | 57–59 |
| 10.2.1.1 | CTR_DRBG Internal State | 4411–4473 | 59–60 |
| 10.2.1.2 | The Update Function (CTR_DRBG_Update) | 4474–4549 | 60–61 |
| 10.2.1.3 | Instantiation of CTR_DRBG | 4550–4708 | 61–63 |
| 10.2.1.4 | Reseeding a CTR_DRBG Instantiation | 4709–4804 | 63–64 |
| 10.2.1.5 | Generating Pseudorandom Bits Using CTR_DRBG | 4805–5034 | 64–67 |
| 10.3 | Auxiliary Functions | 5035–5115 | 67–68 |
| 10.3.2 | Derivation Function Using a Block Cipher Algorithm (Block_Cipher_df) | 5116–5209 | 68–69 |
| 10.3.3 | BCC and Block_Encrypt | 5210–5316 | 69–71 |
| 11 | Assurance | 5317–5343 | 71–71 |
| 11.1 | Minimal Documentation Requirements | 5344–5414 | 71–72 |
| 11.2 | Implementation Validation Testing | 5415–5427 | 72–72 |
| 11.3 | Health Testing | 5428–5483 | 72–73 |
| 11.3.1 | Known Answer Testing | 5484–5496 | 73–73 |
| 11.3.2 | Testing the Instantiate Function | 5497–5506 | 73–73 |
| 11.3.3 | Testing the Generate Function | 5507–5558 | 73–74 |
| 11.3.4 | Testing the Reseed Function | 5559–5569 | 74–74 |
| 11.4 | Error Handling | 5570–5573 | 74–74 |
| 11.4.1 | Errors Encountered During Normal Operation | 5574–5586 | 74–74 |
| 11.4.2 | Errors Encountered During Health Testing | 5587–5657 | 74–76 |
| A.1 | Bitstring to an Integer | 5658–5676 | 76–76 |
| A.2 | Integer to a Bitstring | 5677–5732 | 76–77 |
| A.3 | Integer to a Byte String | 5733–5746 | 77–77 |
| A.4 | Byte String to an Integer | 5747–5757 | 77–77 |
| A.5 | Converting Random Bits into a Random Number | 5758–5817 | 77–78 |
| A.5.1 | The Simple Discard Method | 5818–5832 | 78–78 |
| A.5.2 | The Complex Discard Method | 5833–5883 | 78–79 |
| A.5.3 | The Simple Modular Method | 5884–5961 | 79–80 |
| B.1 | Hash_DRBG Example | 5962–6031 | 80–81 |
| B.1.1 | Instantiation of Hash_DRBG | 6032–6126 | 81–82 |
| B.1.2 | Reseeding a Hash_DRBG Instantiation | 6127–6200 | 82–83 |
| B.1.3 | Generating Pseudorandom Bits Using Hash_DRBG | 6201–6347 | 83–85 |
| B.2 | HMAC_DRBG Example | 6348–6416 | 85–86 |
| B.2.1 | Instantiation of HMAC_DRBG | 6417–6503 | 86–87 |
| B.2.2 | Generating Pseudorandom Bits Using HMAC_DRBG | 6504–6636 | 87–89 |
| B.3 | CTR_DRBG Example Using a Derivation Function | 6637–6669 | 89–89 |
| B.3.1 | The CTR_DRBG_Update Function | 6670–6726 | 89–90 |
| B.3.2 | Instantiation of CTR_ DRBG Using a Derivation Function | 6727–6818 | 90–91 |
| B.3.3 | Reseeding a CTR_DRBG Instantiation Using a Derivation Function | 6819–6946 | 91–93 |
| B.3.4 | Generating Pse udorandom Bits Using CTR_DRBG | 6947–7100 | 93–95 |
| B.4 | CTR_DRBG Example Without a Derivation Function | 7101–7115 | 95–95 |
| B.4.1 | The CTR_DRBG_Update Function | 7116–7117 | 95–95 |
| B.4.2 | Instantiation of CTR_DRBG Without a Derivation Function | 7118–7130 | 95–95 |
| B.4.3 | Reseeding a CTR_DRBG Instantiation Without a Derivation Func tion | 7131–7158 | 95–96 |
| B.4.4 | Generating Pseudorandom Bits Using CTR_DRBG | 7159–7241 | 96–97 |
| C.1 | Hash_DRBG | 7242–7316 | 97–98 |
| C.2 | HMAC_DRBG | 7317–7389 | 98–99 |
| C.3 | CTR_DRBG | 7390–7536 | 99–101 |
| C.4 | Summary for DRBG Selection | 7537–7595 | 101–102 |
| App. D | (Informative) References | 7596–7697 | 102–104 |
| App. E | (Informative) Revisions | 7698–8205 | 104–110 |

Unmatched TOC entries: App. A, App. C
