# Telun: brand and product design study

*November 2026. A design study, not an implementation. No production code, protocol,
security logic, package identifiers or existing design work was changed. Nothing is
committed.*

**Thesis: Telun is not an app you open. It is your phone, present on your Mac.**

## How to view

| What | Where |
|---|---|
| 13 boards as JPG | `screenshots/00-cover.jpg` … `12-thesis.jpg` |
| Interactive prototype (MacBook with notch + Android) | `prototype/index.html`, opened in a browser |
| Research: product, brand, platform, feasibility | `research/PRODUCT.md` · `BRAND.md` · `PLATFORM.md` · `FEASIBILITY.md` |
| Board sources | `boards/src/*.html` → `./build.sh` (renders with headless Chrome for Testing) |
| Components | `assets/components.js` (from the earlier Quiet Bridge study) + `assets/telun.js`, `assets/telun.css` |

## The study in 15 points

1. **Understanding.** The engine is finished, the experience isn't. Bridgey has the features. It lacks one idea of *where* they appear. (board 01, `research/PRODUCT.md`)
2. **Research.** Telun is clean in every check made: .app/.dev/.ai/.io/.cz are free and no product uses the name. The one risk is Telus (Canadian telecom) in a trademark search. On the platforms:
   - Liquid Glass rewards standard controls.
   - macOS has no public API for UI in the notch.
   - Android 16 Live Updates and CompanionDeviceManager fit Telun well.
   (boards 02, 05, 06; `research/BRAND.md`, `PLATFORM.md`)
3. **Brand.** "Far, as one." Personality: calm, trustworthy, native, precise, slightly sci-fi only as an accent. The symbol is **the Pair**: two equal nodes and the line between them. The same mark draws Connected / Bluetooth only / Away. Brand line: **Quietly connected.** (boards 02–03)
4. **Philosophy.** Six principles, each traced through its UX, visual and technical consequence. (board 04)
5. **Apple-native strategy.** Put each job where macOS already shows it:
   - music → Now Playing
   - notifications → Notification Center, one thread per phone
   - files → Finder progress, drop on the glyph
   - quick actions → Control Center
   - Settings → the Settings scene
   (board 05)
6. **Notch.** **Presence** is a true-black island for transient moments: call, transfer, pairing, media. Hover expands it into a compact surface. Decision: the menu bar is the product and the notch is an optional event layer (Labs, built-in display only, with a fallback everywhere). (board 06)
7. **macOS.** One glyph, one panel, one window for trust (pairing). Screen/KVM shows an always-visible orange indicator. (boards 07–08)
8. **Android.** Same brand in Android's own places: the ongoing notification, the QS tile, the share sheet, Live Updates and the Companion dialog. Three destinations in the app. (board 09)
9. **Flows.** First launch, pairing, daily use, permissions, several phones, send, media, screen, failure, reconnection, forget, settings. (board 10)
10. **Mock-ups.** Boards 03–09.
11. **Prototype.** `prototype/index.html` covers six scenarios and has a notch on/off switch.
12. **Feasibility.** Every concept classified. Spikes needed for: Now Playing without audio, CDM with a LAN peer, drop on the glyph, notch. (board 11, `research/FEASIBILITY.md`)
13. **Build first:**
    1. Forget confirmation and copy fixes.
    2. The Settings scene, panel and glyph.
    3. The Now Playing spike.
    4. Notification threads.
    5. Drop, share and Finder progress.
    6. The Android system surfaces and a CDM spike.
    7. The QR pairing UI, after the crypto review.
14. **Not yet:**
    - the notch beyond a Labs spike
    - KVM/screen outside Labs
    - a dashboard window
    - Control Center controls before App Intents exist
    - other OS clients
    - cloud
    - Bluetooth beyond media
    - renaming identifiers before the name is final
15. **Recommendation.** Spend the next release on native surfaces and trust, not on new capabilities. The notch is the signature moment, but it earns its place only after the menu bar is excellent. (board 12)

## Evidence discipline
- **Research finding:** cited in `research/*.md` with links.
- **Design interpretation:** marked as such on the boards.
- **Feasibility assumption:** labelled "spike". No Apple guideline or API capability is claimed without a source; where none was found (e.g. HIG on the notch), the study says so.
