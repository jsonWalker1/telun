# Telun v2: The Seam

*A design study, November 2026. It supersedes the notch "island" in v1 (the folder
above), which this study judges to be derivative. No production code, protocol,
identifiers or existing design work was changed, and nothing is committed.*

**Thesis: Telun is the line between your devices. You only see it when something crosses.**

| What | Where |
|---|---|
| 13 boards (JPG) | `screenshots/00-cover.jpg` … `12-thesis.jpg` |
| Interactive prototype | `prototype/index.html` (MacBook + Android; "This Mac" switch; events; real drag and drop) |
| Concepts in full | `research/CONCEPTS.md` |
| Research with sources | `research/RESEARCH.md` |
| Board sources | `boards/src/*.html` → `./build.sh` |
| Drawing primitives | `assets/seam.js`, `assets/seam.css` |

## Presentation order
1. **Product understanding.** What Telun does when you aren't thinking about it: nothing visible. (board 01)
2. **Research.** Liquid Glass layering, Dynamic Island principles, the notch's geometry and limits, menu bar overflow, pointer monitoring, Android edges. (board 02, `research/RESEARCH.md`)
3. **Principles.** These are built into boards 01, 05 and 06:
   - absence by default
   - downward only
   - one hairline
   - system homes first
   - no private APIs
4. **Four concepts.** Satellite, Aperture, Nothing, The Seam. (board 03, `research/CONCEPTS.md`)
5. **Self-critique.** Aperture (including my own v1 proposal) is killed as derivative. Satellite is killed as clutter. Nothing is kept as a discipline. (board 04)
6. **Selected direction.** The Seam. (boards 04, 06)
7. **Visual identity.**
   - the Thread mark: two points and a line that dips through a seam
   - Ink and Filament colours
   - Instrument Sans for the wordmark
   - one sound (the pairing latch) and one haptic
   - the brand voice
   (boards 05, 08)
8. **Notch interaction.** Eleven states of one line, and the Threshold. (board 06)
9. **macOS.** Three cases: a notched MacBook, a Mac without a notch or an external display (virtual seam), and full screen (nothing). Settings and pairing stay native. (board 09)
10. **Android.** The edge is the status bar: a Live Update chip, the Here screen, the CDM dialog and an ongoing notification. Material You colour. (board 10)
11. **Key flows as moments.** Connect, available, send, music, gone and back, three devices, and "I don't need Telun" (the last frame of every strip). (board 07)
12. **Notch feasibility.** Every question in the brief, with the design concept vs the implementation reality. (board 11)
13. **Prototype.** `prototype/index.html`.
14. **Implementation priorities.** (board 12)
15. **Explicit not-to-build list.** (board 12)
