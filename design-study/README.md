# Bridgey — Design Study 2026 („Quiet Bridge“)

Samostatná UX/UI studie pro macOS a Android. **Nic z toho není implementace** —
produkční kód, protokol ani bezpečnostní logika nebyly změněny.

## Jak to prohlížet

| Co | Kde |
|---|---|
| Boardy jako JPG (11 ks, 2880 px šířka) | `renders/00-cover.jpg` … `renders/10-constraints-roadmap.jpg` |
| Interaktivní prototyp (Mac + Android vedle sebe) | `prototype/index.html` — otevřít v prohlížeči |
| Zdroj boardů (HTML) | `boards/*.html` |
| Sdílené komponenty a tokeny | `assets/components.js`, `assets/bridgey.css` |
| Znovu vyrenderovat JPG | `./render.sh` (nebo `./render.sh 04-mac-panel`) |

Render používá headless Chrome for Testing z cache Playwrightu
(`~/Library/Caches/ms-playwright/chromium-1243`); cestu lze přepsat proměnnou `CHROME`.
Fonty Roboto Flex a Material Symbols se načítají z Google Fonts.

## Boardy

| # | Obsah |
|---|---|
| 00 | Cover |
| 01 | Audit současného stavu — 9 nálezů ověřených v kódu (P0–P2) |
| 02 | UX koncept: Device · Link · Capabilities, IA obou platforem, 16 přepínačů → 7 schopností + Labs |
| 03 | Vizuální směr: barvy z ikony, M3 schéma ze seedu #1E6BFF, linka spojení, menu bar glyph |
| 04 | macOS panel — 8 stavů (Wi‑Fi, přenos, hovor, více zařízení, Bluetooth, offline, první spuštění, QR) |
| 05 | macOS v kontextu, Dark Mode, More menu, notifikace, schválení párování |
| 06 | macOS Settings — Devices master‑detail, Forget sheet, Privacy, Labs |
| 07 | Android — Devices, detail zařízení, Activity, Settings |
| 08 | Android — offline, Bluetooth only, oprávnění, notifikace + QS, Share sheet |
| 09 | Párovací cesta krok za krokem (podle `docs/QR_PAIRING_V1.md` rev. 2) + chybové stavy |
| 10 | Kde architektura omezuje UX + roadmapa ve 4 fázích |

## Poznámky

- Ikony na Macu jsou kreslené náhrady SF Symbols (SF Symbols nelze použít mimo Apple platformy).
- QR kód je ilustrace, ne platný payload.
- Jména zařízení, kontakty a obsah notifikací jsou smyšlené.
- Android schéma je ručně odvozené z M3 tonální logiky; pro produkci vygenerovat
  Material Theme Builderem ze seedu `#1E6BFF`.
