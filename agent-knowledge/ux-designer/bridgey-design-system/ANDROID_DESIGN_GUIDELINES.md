# Android design guidelines

Target: minSdk 26 (Android 8.0), targetSdk 36, Jetpack Compose, Material 3. Sources: Android
Developers pages in `../SOURCE_REGISTER.md` (Apache 2.0; read 2026-11-01).

## 1. What an Android user expects
- Material 3 components and behaviour; system back works everywhere; predictable navigation.
- The app respects system dark theme, font size and, on Android 12+, wallpaper-based colour.
- Background work is visible as a persistent notification when it runs as a foreground service.

## 2. Material 3 in Compose (UX-G1)
- Use `MaterialTheme` colour, typography and shape roles; don't hard-code colours in components.
- Pair containers with their on-colours (`primaryContainer` + `onPrimaryContainer`) for contrast.
- **Dynamic colour** (`dynamicLightColorScheme` / `dynamicDarkColorScheme`) is available on API 31+.
  Proposal: enable it with the existing purple scheme as fallback below API 31 (open decision: brand vs
  personalisation).
- Navigation: with ≤5 destinations on a phone, a `NavigationBar`; today Bridgey is one screen with
  sections, which is acceptable while the content stays short.

## 3. Edge-to-edge and insets (UX-G2)
Edge-to-edge is enforced for apps targeting SDK 35+ on Android 15+, and Bridgey targets 36. Every screen
must handle system bar, display cutout and gesture insets (`Scaffold` content padding,
`WindowInsets.safeDrawing`). Verify no content or button sits under the status or navigation bar.

## 4. Lists, cards and actions
- Paired devices: one card per device with name, platform, status line and feature switches. Secondary
  actions (Forget) go into an overflow menu (⋮) or an error-coloured text button at the bottom of the
  card, never next to an unrelated destructive action ("Turn off Bridgey").
- Use `ListItem`/cards with consistent padding (tokens §4); touch targets ≥ 48 dp.

## 5. Dialogs and confirmations
- Material `AlertDialog`: title as a question naming the object ("Forget MacBook Air?"), supporting
  text with the consequence, confirm button with the verb ("Forget") in the error colour for destructive
  actions, dismiss button "Cancel".
- After a completed destructive action, a `Snackbar` confirms it. **No Undo** for Forget (undo would
  re-pin a key silently; security decision).

## 6. Runtime permissions (UX-G3)
- Request only when the user starts a feature that needs it.
- If `shouldShowRequestPermissionRationale` is true, show in-context educational UI first, with a way to
  decline and continue.
- On denial, disable only that feature, say which feature is unavailable and why; don't nag, don't
  block the UI. After repeated denial the system stops asking: show a quiet state with a route to
  system settings only when the user taps the feature again.
- Special access (notification listener, accessibility service, battery optimisation exemption,
  overlay) needs its own explanation screen: what Bridgey does with it, what it never does.

## 7. Notifications and foreground service
- The connectivity foreground service notification (`connectedDevice`) states what Bridgey is doing in
  plain words ("Connected to MacBook Air") and offers one relevant action; use a low-importance channel.
- Use separate notification channels per purpose (connection status, incoming files, calls) so users can
  tune them.
- Respect `POST_NOTIFICATIONS` (Android 13+): ask in context.

## 8. Localisation
All user-visible strings in `strings.xml` (with `values-ru/` maintained). Today most strings in
`MainActivity.kt` are hard-coded; new UI must not add more.

## 9. Writing
Sentence case for buttons and titles (Material convention), action verbs, no "OK" for confirmations,
glossary terms ("Forget", "device").
