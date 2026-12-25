# Releasing Telun

The official Telun release policy. The code, package and repository are still called Telun; the
product and its version history are Telun's. Every release is cut with `./release.sh`
(`tools/release.py`); the Release workflow builds a signed Android APK and a macOS DMG from the tag.

## Source of truth

- **The chain of Telun tags `v<version>` is the release history.** A tag points at the commit that sets
  the version files.
- **`version.properties`** (repo root) is what the builds read: `VERSION_NAME` and `VERSION_CODE`.
  Android takes both from it (`android/app/build.gradle.kts`); macOS keeps the same values in
  `macos/Resources/Info.plist` and `macos/ShareExtension/Info.plist` (`CFBundleShortVersionString`,
  `CFBundleVersion`). `./release.sh` writes all three; never edit them by hand.
- `./release.sh check vX.Y.Z` verifies that the three files agree with each other and with the tag. The
  Release workflow runs it first and stops on a mismatch.

## Versions (SemVer)

`MAJOR.MINOR.PATCH`, with an optional prerelease `-dev.N` or `-rc.N` (N ≥ 1):

| Change | Bump | Example |
|---|---|---|
| bug fix only, no new behaviour | PATCH | 0.7.0 → 0.7.1 |
| new feature, compatible | MINOR | 0.7.1 → 0.8.0 |
| breaking change (wire protocol without fallback, removed feature, new pairing) or 1.0 | MAJOR | 0.9.0 → 1.0.0 |

Order: `0.8.0-dev.1 < 0.8.0-dev.2 < 0.8.0-rc.1 < 0.8.0-rc.2 < 0.8.0 < 0.8.1-dev.1`.

- **dev** — early test build for the owner or a few testers; anything can still change.
- **rc** — release candidate: feature-complete, only fixes from here on; validated on hardware.
- **stable** — an rc that passed validation, released unchanged except for the version.

A series must be finished: from `0.8.0-rc.2` the next step is `rc` (rc.3) or `stable` (0.8.0), never a
new `minor`; and `dev` never follows an `rc`. The tool refuses those steps.

## Android versionCode

- One counter for both platforms (also `CFBundleVersion` on macOS): **every tag takes the next integer**,
  dev, rc and stable alike. The first Telun tag gets **100**, then 101, 102, …
- The next code is `max(code of every Telun tag, code in version.properties if ≥ 100) + 1`: deterministic
  from the repository, strictly growing, never reused — not even for a deleted or failed tag.
- Why a plain counter and not a formula such as `MAJOR·10000 + MINOR·100 + PATCH`: Telun has one release
  line, a counter never runs out of room for a 10th RC, and Google Play only needs every upload to be
  higher than the last. Consequence: no releases on an older line after a newer one (no `0.7.2` after
  `0.8.0`); fix forward instead.
- Codes below 100 belong to the pre-Telun history and are never used as a base.

Debug builds append the commit as build metadata, e.g. `0.8.0-rc.1+g24d66ae` (versionCode unchanged), so
the diagnostics export and Settings show exactly which build a phone runs.

## Tags

`v` + the version: `v0.7.0-dev.1`, `v0.7.0-rc.2`, `v0.7.0`, `v1.0.0`. Always annotated, created only by
`./release.sh … --release`. A tag with a `-` is published as a GitHub prerelease. Other tags in the
repository (`backup/…`, `photo-sync-…`) are not Telun releases and are ignored.

## Labs: what a release build does not contain (REL-29)

KVM (control of the phone from the Mac) and screen share (and Remote Start) are not part of the official
release (owner decision 2026-12-20). They stay in the code and in test (debug) builds; the release does not
contain or offer them. BT call is only a spike (`docs/hfp-handsfree-spike.md`, no BTstack in any build) and SMB is deleted.

- **Android:** `BuildConfig.LABS` is `true` in debug and `false` in release (`LabsBuild.kt`). The services
  `TelunInputMethodService` and `ScreenCaptureService` and the permissions
  `FOREGROUND_SERVICE_MEDIA_PROJECTION`, `WRITE_SECURE_SETTINGS`, `SYSTEM_ALERT_WINDOW` and `ACCESS_NOTIFICATION_POLICY` are
  declared in `android/app/src/debug/AndroidManifest.xml` only. The release does not register the routes
  `kvm.switchKeyboard` and `screenshare.remote*`, answers `input.offer` with a reject, and `TelunSettings` never turns
  `REMOTE_SCREEN_SHARE` or `KVM_INPUT` on. The camera ring stays, and so does
  its `TelunAccessibilityService` (main manifest, with `canPerformGestures`: the ring's drag of files needs it). KVM input
  through it is still off in release, because the input channel is (`input.*` is rejected).
- **macOS:** `LabsBuild.enabled` is `#if DEBUG` (SwiftPM defines it for debug builds only; `macos/package-release.sh` builds
  `-c release`). The release has no Screen sharing and Remote Start settings, no Screen button, ignores `input.*` and refuses
  a non-camera video offer. The webcam keeps the video channel.
- **Enforced by:** `ManifestPermissionsTest` and `ci/check_invariants.py` (the main manifest names none of the Labs
  components; permissions are in `ci/security-baseline.json`), `LabsBuildTest` and `LabsBuildTests`.
- **Check a release APK by hand:** `aapt2 dump xmltree --file AndroidManifest.xml app-release.apk` must show none of
  `ScreenCapture`, `InputMethod`, `MEDIA_PROJECTION`, `WRITE_SECURE_SETTINGS`; `TelunAccessibilityService` is there (camera ring).

## Workflow

```
feature/fix → unit tests → debug build → hardware validation (by change type)
  → ./release.sh rc minor --release    (v0.8.0-rc.1)  → push → CI build → hardware/final validation
  → ./release.sh rc --release          (v0.8.0-rc.2, only if rc.1 needed fixes)
  → ./release.sh stable --release      (v0.8.0)       → push → GitHub Release
```

Branches: rc and dev tags are cut on `develop` (test builds); a stable release is cut on `main` after
`main` is fast-forwarded to the validated `develop` (the owner decides). A patch release for a bug fix
can go straight from a fixed, tested `main`: `./release.sh patch`.

1. Start clean: `./release.sh status` must say `worktree: clean`.
2. Plan: `./release.sh rc minor` (or `--prepare`). Nothing is written; it prints current → new version,
   current → new versionCode, the files it would change and the tag.
3. Release: the same command with `--release`. It writes the three version files, stages **exactly those
   files**, commits `release: vX (versionCode N)` and creates the annotated tag. Nothing is pushed.
4. Verify before publishing: `git show --stat HEAD` (three files only), `./release.sh check vX`, build
   (`android/gradlew -p android :app:assembleRelease`, `macos/build-app.sh`), install, smoke test.
5. Publish: `git push origin HEAD vX`. The Release workflow checks the tag, builds and attaches the files.

Commands:

| Command | Result after `v0.7.0` |
|---|---|
| `./release.sh patch` | 0.7.1 |
| `./release.sh minor` | 0.8.0 |
| `./release.sh major` | 1.0.0 |
| `./release.sh dev minor` / then `dev` | 0.8.0-dev.1 / 0.8.0-dev.2 |
| `./release.sh rc minor` / then `rc` | 0.8.0-rc.1 / 0.8.0-rc.2 (also `rc` after a dev series) |
| `./release.sh stable` | finishes the series: 0.8.0-rc.2 → 0.8.0 |
| `./release.sh status` · `./release.sh check [vX]` | state · consistency |

## Dirty worktree

`--release` refuses when **anything** is uncommitted or untracked, version files included, and lists the
paths. It never runs `git add .`, never stashes, resets or deletes anything. Commit or stash the work
yourself (or release from a clean worktree), then run the command again.

## Test builds (`./build.sh`)

Debug builds for hardware tests are made with `./build.sh android [--install]` or `./build.sh macos`
(`tools/build.py`, tests `tools/test_build.py`), never renamed by hand. Each lands in
`<builds>/<android|macos>/` as `Telun-<Android|macOS>-<branch>-debug-<YYYY-MM-DD>-<sha>[-dirty][-N]`
with a `<name>.json` manifest (version, branch, commit, date, commits since the previous build of that
platform and branch, `--note`, `--focus`, `--device`); `<builds>/README.md` is regenerated from the
manifests. `<builds>` is `$TELUN_BUILDS_DIR`, else `builds/` beside the folder that holds the
repository's main worktree. Nothing is overwritten or deleted. Release artifacts are not made here.

## Hardware validation

Before an rc becomes stable, test on the test devices ([project-handbook.md](project-handbook.md#testování); at least the S23 Ultra and the
MacBook; Android < 14 phones for discovery or BLE changes): pairing, reconnect after sleep and network
change, and the features the release touches. Record the
build (`versionName` incl. `+g<sha>` for debug builds) with each result.

## Rollback and recovery

- **Before pushing** (tag only local): `git tag -d vX` and `git reset --soft HEAD~1`, then
  `git restore --staged version.properties macos/Resources/Info.plist macos/ShareExtension/Info.plist` and
  `git restore` the same files. Do it by hand; the tool never does. The versionCode is free again only
  because nothing left the machine.
- **After pushing**: never delete, move or reuse a pushed tag or versionCode. Fix forward: a bad rc is
  followed by the next rc; a bad stable release by a patch release (or a new rc series). Mark a broken
  GitHub Release as such in its notes.
- **Version files out of sync** (`check` fails): find which file was edited by hand, restore it from the
  last tag (`git show vX:<file>`), never "fix" it by editing the code.

## Pre-Telun history

Upstream Telun versions (`0.1.0` … `0.6.0-rc.2`, versionCode 1–25) and this fork's `0.6.0-rc.3` /
versionCode 26 stay in the Git history untouched and are not Telun releases. Telun's own chain starts
with the first Telun tag: **0.7.0** (as `v0.7.0-rc.1`, versionCode 100). 0.7.0 is above every pre-Telun
version, so installed builds update cleanly, and 100 is above every pre-Telun code, which Android requires
for an update and Google Play for an upload. Releases are cut from this tool only from then on.

## Android signing

Create one long-lived release keystore and keep two offline backups. The same key must sign every
direct-download APK update.

Add these repository secrets under **Settings → Secrets and variables → Actions**:

- `ANDROID_KEYSTORE_BASE64`: base64 text of the `.jks` file
- `ANDROID_STORE_PASSWORD`
- `ANDROID_KEY_ALIAS`
- `ANDROID_KEY_PASSWORD`

Google Play is optional for GitHub releases. If Telun is later published on Google Play, enroll in Play
App Signing and keep a separate upload key.

## macOS signing and notarization

Enroll in the Apple Developer Program and create a **Developer ID Application** certificate. Export the
certificate and private key from Keychain Access as a password-protected `.p12` file.

Create an App Store Connect API key with access suitable for notarization, then add these repository
secrets:

- `MACOS_CERTIFICATE_BASE64`: base64 text of the `.p12`
- `MACOS_CERTIFICATE_PASSWORD`
- `MACOS_SIGNING_IDENTITY`: full `Developer ID Application: … (TEAMID)` name
- `APPLE_API_KEY_BASE64`: base64 text of the `AuthKey_….p8` file
- `APPLE_API_KEY_ID`
- `APPLE_API_ISSUER_ID`

The workflow imports the certificate into a temporary keychain, signs the app with Hardened Runtime and
a secure timestamp, submits the DMG through `notarytool`, staples the accepted ticket, and verifies it
with Gatekeeper.

## Release notes

`RELEASE_NOTES.md` is the body of the GitHub Release. Release notes should retain the acknowledgement:
“Built with the assistance of OpenAI Codex.”
