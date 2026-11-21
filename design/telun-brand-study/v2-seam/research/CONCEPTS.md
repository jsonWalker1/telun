# Concepts explored (v2)

The four concepts below answer the same question, *where does Telun live?*, with a
different interaction model each. Each is judged on seven fields. The critique and
the kill decisions are on board 04.

## A · Satellite (spatial / physical)
- **Core idea:** Each paired phone is a small physical object docked at a screen edge, like a second display in Displays › Arrangement. You throw files at it; its fill shows battery.
- **Why it fits Telun:** It makes the phone feel physically adjacent, and dragging toward an edge is easy to learn.
- **Visual language:** A black tab on the screen edge with vertical text.
- **Motion:** The tab slides in from the edge on arrival and nudges when a file hits it.
- **User perception:** "My phone is right there."
- **Technical reality:** An edge-docked NSPanel; a global mouse monitor (no Accessibility needed); drag destination. It conflicts with hot corners, Stage Manager and the Dock.
- **Weakness:** It is a permanent object, so it becomes clutter within a month, and three devices mean three objects. **Kept:** only the throw-to-edge gesture, as drag-to-seam.

## B · Aperture (expressive / island)
- **Core idea:** The notch becomes a Dynamic-Island-style surface with ears, artwork, rings and timers, and expands on hover.
- **Why it fits Telun:** Instant recognition and rich glanceable state.
- **Visual language:** A black pill that grows sideways.
- **Motion:** Springy morphs and constant small animations.
- **User perception:** "Cool…" for a week, then noise.
- **Technical reality:** A borderless panel that covers other apps' menu items; fragile in full screen.
- **Weakness:** A transplant of Apple's Dynamic Island, and the same thing every notch app (NotchNook, boring.notch) already does. It was also my previous proposal. **Killed.**

## C · Nothing (minimal / invisible)
- **Core idea:** No Telun UI. Everything goes to Now Playing, Notification Center, Control Center and the Share menu.
- **Why it fits Telun:** Perfectly native, with zero attention cost.
- **Visual language:** Apple's.
- **Motion:** Apple's.
- **User perception:** "It just works", but also "what is this app?".
- **Technical reality:** Standard APIs only; the Now Playing case without audio needs a spike.
- **Weakness:** No identity, no moment of recognition, and nowhere for pairing or failure to live. **Kept:** as the discipline. Anything that has a system home goes there.

## D · The Seam (edge / threshold) — selected
- **Core idea:** The edge of the screen is the boundary between the Mac and the phone. The notch is that edge's physical knot. Telun draws a 1.5 pt hairline along the notch outline when something crosses, lowers the notch a few points to speak, and opens a small black **Threshold** downward when you reach for it.
- **Why it fits Telun:** It is a capability *between* devices, so it lives on the boundary, not in a window. The metaphor belongs to no one, and the notch's own geometry becomes the brand.
- **Visual language:** Ink (true black, continuous with the housing) plus Filament (a warm off-white hairline). No glass, glow or gradient.
- **Motion:** The line draws (550 ms, ease-out), breaks, fills, marches and fades (400 ms). The notch lowers in 200 ms, critically damped, with no bounce.
- **User perception:** "Telun is here," without Telun asking for attention.
- **Technical reality:** A non-activating NSPanel framed from `safeAreaInsets` and the auxiliary areas. It expands downward only; hidden in full screen; a virtual seam on Macs without a notch. Details on board 11.
- **Weakness:** It is subtle and could be missed. The first week keeps the menu bar glyph visible, and arrival is also announced to VoiceOver.
