# Naming Decision (working)

*2026-11-06. Working decision by the product owner. Not final, and not
trademark-cleared.*

**Working name: Telun**

## Why (the owner's reasons)

- Not Slavic, so it doesn't read as a Russian or Eastern-bloc app.
- No "dž" sound in English, unlike Svoja or Haltija.
- Short, soft, product-like sound that the owner likes.
- `telun.app` and `telun.dev` are unregistered; there are no App Store or
  Google Play apps and no company with this name [verified 2026-11-05].

## Known risks (from Rounds 4–6)

- **TELUS** (a large Canadian telecom) is one letter away, in the
  connectivity space. This is the main trademark-confusion question.
- "Tel-" suggests telecom or "remote", the opposite of local-first.
- No inherent meaning; the story has to come from the product.
- `telun.com` is registered (2008, Chinese registrar, expires 2027-07-10);
  GitHub username `telun` is taken; `telungit/TelunKey` (a small Mac
  window-management utility, 10★) exists.

## Reserve candidates

1. **Selun**: the same sound family without the TELUS risk; `.app`/`.dev`
   free.
2. **Barycen**: a sci-fi concept (shared centre, no master device); every
   domain free, including `.com`.
3. **Sodal**: not Slavic, no "dž", meaning "companion".

## Before the first public release

1. A 20-minute trademark self-check (TMview, USPTO, WIPO; classes 9 and
   38): "TELUN" and similar marks, especially TELUS.
2. Register `telun.app` (the owner's decision).
3. Only then fix the permanent identifiers: Android `applicationId`, macOS
   bundle ID, Bonjour service type, keychain service names and protocol
   strings. Ideally do this together with the planned core rewrite (F0),
   in a neutral internal namespace.

Until then: Telun is the **display/working name only**. No code,
identifiers or assets are renamed.

## Brand-story material to keep (any name)

- Fides' clasped right hands as the pairing symbol (Round 5).
- The barycentre: devices orbit a shared centre and none is the master
  (Round 6).
- Cat vocabulary for internal code names: *Nine Lives* (reconnect),
  *Whiskers* (local discovery), *Purr* (background) (Round 6).

History: RESEARCH.md → ROUND2 … ROUND6 in this folder.
