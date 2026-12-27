#!/bin/sh
set -eu

SDK_PATH="${SDKROOT:-$(xcrun --sdk macosx --show-sdk-path)}"
CACHE_ROOT="${TMPDIR:-/private/tmp}/telun-swift-build"
CONFIGURATION="${CONFIGURATION:-debug}"
APP_PATH=".build/$CONFIGURATION/Telun.app"
# The SwiftPM package lives at the repository root (domain source tree); this script runs in macos/.
PACKAGE_ROOT=".."

env \
  SDKROOT="$SDK_PATH" \
  CLANG_MODULE_CACHE_PATH="$CACHE_ROOT/clang" \
  SWIFTPM_MODULECACHE_OVERRIDE="$CACHE_ROOT/swift" \
  swift build -c "$CONFIGURATION" --package-path "$PACKAGE_ROOT"

mkdir -p "$APP_PATH/Contents/MacOS"
mkdir -p "$APP_PATH/Contents/Resources"
# The process is "Telun" (Activity Monitor, logs); the SwiftPM target keeps its TelunMac name.
rm -f "$APP_PATH/Contents/MacOS/TelunMac"
cp "$PACKAGE_ROOT/.build/$CONFIGURATION/TelunMac" "$APP_PATH/Contents/MacOS/Telun"
# REL-15: a release binary ships without the symbol table (no function names for a reader of the binary).
[ "$CONFIGURATION" = "release" ] && strip -x "$APP_PATH/Contents/MacOS/Telun"
cp "Resources/Info.plist" "$APP_PATH/Contents/Info.plist"
# Diagnostics header: which commit a report comes from.
/usr/libexec/PlistBuddy -c "Delete :TelunBuildSha" "$APP_PATH/Contents/Info.plist" >/dev/null 2>&1 || true
/usr/libexec/PlistBuddy -c "Add :TelunBuildSha string $(git -C "$PACKAGE_ROOT" rev-parse --short HEAD 2>/dev/null || echo unknown)" "$APP_PATH/Contents/Info.plist"
for localization in Resources/*.lproj; do
  [ -d "$localization" ] || continue
  cp -R "$localization" "$APP_PATH/Contents/Resources/"
done
python3 ./create-icns.py \
  "Resources/AppIcon.iconset" \
  "$APP_PATH/Contents/Resources/Telun.icns"

# macOS 26 prefers an app icon compiled into Assets.car, while older releases
# still use Telun.icns. Build both from the same reviewed source images.
if xcrun --find actool >/dev/null 2>&1; then
  ASSET_CATALOG="$CACHE_ROOT/TelunAssets.xcassets"
  APP_ICON_SET="$ASSET_CATALOG/AppIcon.appiconset"
  rm -rf "$ASSET_CATALOG"
  mkdir -p "$APP_ICON_SET"
  cp Resources/AppIcon.iconset/*.png "$APP_ICON_SET/"
  cp Resources/AppIconContents.json "$APP_ICON_SET/Contents.json"
  xcrun actool "$ASSET_CATALOG" \
    --compile "$APP_PATH/Contents/Resources" \
    --platform macosx \
    --minimum-deployment-target 15.0 \
    --app-icon AppIcon \
    --output-partial-info-plist "$CACHE_ROOT/TelunAppIcon.plist"
  test -f "$APP_PATH/Contents/Resources/Assets.car"
else
  echo "warning: actool is unavailable; keeping the compatible Telun.icns icon only" >&2
fi
# Share ▸ Telun: the Share Extension (macos/ShareExtension), built with swiftc as an .appex inside
# the app. It only hands shared file URLs to Telun.app (see ShareViewController.swift).
APPEX_PATH="$APP_PATH/Contents/PlugIns/TelunShare.appex"
rm -rf "$APPEX_PATH"
mkdir -p "$APPEX_PATH/Contents/MacOS"
cp ShareExtension/Info.plist "$APPEX_PATH/Contents/Info.plist"
/usr/libexec/PlistBuddy \
  -c "Set :CFBundleShortVersionString $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)" \
  -c "Set :CFBundleVersion $(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' Resources/Info.plist)" \
  "$APPEX_PATH/Contents/Info.plist"
SWIFT_OPTIMIZE="-Onone"
[ "$CONFIGURATION" = "release" ] && SWIFT_OPTIMIZE="-O"
xcrun swiftc $SWIFT_OPTIMIZE -sdk "$SDK_PATH" -target "$(uname -m)-apple-macos15.0" \
  -module-name TelunShare -application-extension \
  -module-cache-path "$CACHE_ROOT/swift" \
  -Xlinker -e -Xlinker _NSExtensionMain \
  ShareExtension/ShareViewController.swift \
  -o "$APPEX_PATH/Contents/MacOS/TelunShare"

# PROD-57: Control Center controls (macos/ControlsExtension), a WidgetKit .appex for macOS 26+ (older
# macOS ignores it). swiftc emits the const values the App Intents metadata processor needs; Xcode would
# do both. Like Xcode, the entry point is _NSExtensionMain: with the bundle's own main the extension
# traps in ExtensionFoundation at launch. Skipped with a warning on an SDK without ControlWidget.
CONTROLS_PATH="$APP_PATH/Contents/PlugIns/TelunControls.appex"
rm -rf "$CONTROLS_PATH"
SDK_MAJOR="$(xcrun --sdk macosx --show-sdk-version | cut -d. -f1)"
build_controls() {
  CONTROLS_BUILD="$CACHE_ROOT/controls"
  rm -rf "$CONTROLS_BUILD"; mkdir -p "$CONTROLS_BUILD" "$CONTROLS_PATH/Contents/MacOS" "$CONTROLS_PATH/Contents/Resources"
  cp ControlsExtension/Info.plist "$CONTROLS_PATH/Contents/Info.plist"
  /usr/libexec/PlistBuddy \
    -c "Set :CFBundleShortVersionString $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)" \
    -c "Set :CFBundleVersion $(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' Resources/Info.plist)" \
    "$CONTROLS_PATH/Contents/Info.plist"
  xcrun swiftc -wmo $SWIFT_OPTIMIZE -sdk "$SDK_PATH" -target "$(uname -m)-apple-macos26.0" \
    -module-name TelunControls -application-extension -parse-as-library \
    -Xlinker -e -Xlinker _NSExtensionMain \
    -module-cache-path "$CACHE_ROOT/swift" \
    -emit-const-values-path "$CONTROLS_BUILD/TelunControls.swiftconstvalues" \
    -Xfrontend -const-gather-protocols-file -Xfrontend ControlsExtension/const-extract-protocols.json \
    ControlsExtension/TelunControls.swift \
    -o "$CONTROLS_PATH/Contents/MacOS/TelunControls"
  echo "$PWD/ControlsExtension/TelunControls.swift" > "$CONTROLS_BUILD/sources.txt"
  echo "$CONTROLS_BUILD/TelunControls.swiftconstvalues" > "$CONTROLS_BUILD/consts.txt"
  xcrun appintentsmetadataprocessor --quiet-warnings --output "$CONTROLS_PATH/Contents/Resources" \
    --toolchain-dir "$(dirname "$(dirname "$(dirname "$(xcrun --find swiftc)")")")" \
    --module-name TelunControls --sdk-root "$SDK_PATH" \
    --xcode-version "$(xcodebuild -version | sed -n 's/^Build version //p')" --platform-family macOS \
    --deployment-target 26.0 --target-triple "$(uname -m)-apple-macos26.0" \
    --source-file-list "$CONTROLS_BUILD/sources.txt" --swift-const-vals-list "$CONTROLS_BUILD/consts.txt" \
    --binary-file "$CONTROLS_PATH/Contents/MacOS/TelunControls" >/dev/null
  test -d "$CONTROLS_PATH/Contents/Resources/Metadata.appintents"
}
# Review F6: a failure here (no Xcode, a processor error) leaves the app without the controls, never without a build.
if [ "$SDK_MAJOR" -ge 26 ] && xcodebuild -version >/dev/null 2>&1; then
  # set -e is ignored inside `||`/`if`, so the step runs in its own subshell and its status is read afterwards.
  set +e; ( set -e; build_controls ); CONTROLS_STATUS=$?; set -e
  if [ "$CONTROLS_STATUS" -ne 0 ]; then
    echo "warning: Control Center controls failed to build; building without them" >&2
    rm -rf "$CONTROLS_PATH"
  fi
else
  echo "warning: no macOS 26 SDK with Xcode; building without Control Center controls" >&2
fi

# Telun Phone / Telun Messages: launcher apps (macos/Launchers) inside Telun's Resources; Settings ▸
# Labs copies them to ~/Applications. Each only opens telun://phone or telun://messages.
LAUNCHERS_PATH="$APP_PATH/Contents/Resources/Launchers"
rm -rf "$LAUNCHERS_PATH"
mkdir -p "$LAUNCHERS_PATH"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
for launcher in "Phone:phone:telun://phone" "Messages:messages:telun://messages"; do
  NAME="${launcher%%:*}"; REST="${launcher#*:}"; ID="${REST%%:*}"; LINK="${REST#*:}"
  BUNDLE="$LAUNCHERS_PATH/Telun $NAME.app"
  mkdir -p "$BUNDLE/Contents/MacOS" "$BUNDLE/Contents/Resources"
  cp "Resources/Launchers/$NAME.icns" "$BUNDLE/Contents/Resources/$NAME.icns"
  cat > "$BUNDLE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>dev.telun.mac.launcher.$ID</string>
  <key>CFBundleName</key><string>Telun $NAME</string>
  <key>CFBundleDisplayName</key><string>Telun $NAME</string>
  <key>CFBundleExecutable</key><string>TelunLauncher</string>
  <key>CFBundleIconFile</key><string>$NAME</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>TelunLink</key><string>$LINK</string>
</dict></plist>
PLIST
  xcrun swiftc $SWIFT_OPTIMIZE -sdk "$SDK_PATH" -target "$(uname -m)-apple-macos15.0" \
    -module-cache-path "$CACHE_ROOT/swift" Launchers/Launcher.swift -o "$BUNDLE/Contents/MacOS/TelunLauncher"
done

# Local development builds prefer a free "Apple Development" certificate when one exists in the
# keychain (create it once in Xcode → Settings → Accounts → Manage Certificates). Its Team ID gives
# every build the same code identity, so macOS stops asking for Keychain access after each update;
# ad-hoc signatures change identity on every build. Set TELUN_ADHOC_SIGNING=1 to opt out.
DEVELOPMENT_IDENTITY=""
if [ -z "${MACOS_SIGNING_IDENTITY:-}" ] && [ -z "${TELUN_ADHOC_SIGNING:-}" ]; then
  DEVELOPMENT_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
    | sed -n 's/.*"\(Apple Development: [^"]*\)".*/\1/p' | head -n 1)"
fi
# PROD-57: Telun.app and the Control Center toggles share two files in the app group "<team>.dev.telun"; a
# team-prefixed group needs no provisioning profile on macOS. Without a signing team (ad-hoc) there is no group
# and the toggles show Telun as unavailable.
APP_ENTITLEMENTS=Resources/Telun.entitlements
CONTROLS_ENTITLEMENTS=ControlsExtension/ControlsExtension.entitlements
SIGNING_NAME="${MACOS_SIGNING_IDENTITY:-$DEVELOPMENT_IDENTITY}"
TEAM_ID=""
if [ -n "$SIGNING_NAME" ]; then
  TEAM_ID="$(security find-certificate -c "$SIGNING_NAME" -p 2>/dev/null \
    | openssl x509 -noout -subject -nameopt multiline 2>/dev/null \
    | sed -n 's/^ *organizationalUnitName *= *//p' | head -n 1)"
fi
if [ -n "$TEAM_ID" ] && [ -d "$CONTROLS_PATH" ]; then
  APP_GROUP="$TEAM_ID.dev.telun"
  mkdir -p "$CACHE_ROOT/entitlements"
  APP_ENTITLEMENTS="$CACHE_ROOT/entitlements/app.plist"
  CONTROLS_ENTITLEMENTS="$CACHE_ROOT/entitlements/controls.plist"
  cp Resources/Telun.entitlements "$APP_ENTITLEMENTS"
  cp ControlsExtension/ControlsExtension.entitlements "$CONTROLS_ENTITLEMENTS"
  for plist in "$APP_ENTITLEMENTS" "$CONTROLS_ENTITLEMENTS"; do
    /usr/libexec/PlistBuddy -c "Add :com.apple.security.application-groups array" \
      -c "Add :com.apple.security.application-groups:0 string $APP_GROUP" "$plist"
  done
  for plist in "$APP_PATH/Contents/Info.plist" "$CONTROLS_PATH/Contents/Info.plist"; do
    /usr/libexec/PlistBuddy -c "Delete :TelunAppGroup" "$plist" 2>/dev/null || true
    /usr/libexec/PlistBuddy -c "Add :TelunAppGroup string $APP_GROUP" "$plist"
  done
fi
# The extension is signed first with its own (sandbox) entitlements; the app is then signed without
# --deep, which would give the extension the app's entitlements instead.
# The launchers are signed first too (no entitlements: they only open a URL).
for bundle in "$LAUNCHERS_PATH"/*.app; do
  codesign --force --options runtime --timestamp=none --sign "${MACOS_SIGNING_IDENTITY:-${DEVELOPMENT_IDENTITY:--}}" "$bundle"
done
if [ -d "$CONTROLS_PATH" ]; then
  codesign --force --options runtime --timestamp=none --entitlements "$CONTROLS_ENTITLEMENTS" \
    --sign "${MACOS_SIGNING_IDENTITY:-${DEVELOPMENT_IDENTITY:--}}" "$CONTROLS_PATH"
fi
if [ -n "${MACOS_SIGNING_IDENTITY:-}" ]; then
  codesign --force --options runtime --timestamp --entitlements ShareExtension/ShareExtension.entitlements --sign "$MACOS_SIGNING_IDENTITY" "$APPEX_PATH"
  codesign --force --options runtime --timestamp --entitlements "$APP_ENTITLEMENTS" --sign "$MACOS_SIGNING_IDENTITY" "$APP_PATH"
elif [ -n "$DEVELOPMENT_IDENTITY" ]; then
  echo "Signing with $DEVELOPMENT_IDENTITY" >&2
  codesign --force --options runtime --timestamp=none \
    --entitlements ShareExtension/ShareExtension.entitlements --sign "$DEVELOPMENT_IDENTITY" "$APPEX_PATH"
  codesign --force --options runtime --timestamp=none \
    --entitlements "$APP_ENTITLEMENTS" --sign "$DEVELOPMENT_IDENTITY" "$APP_PATH"
else
  codesign --force --sign - --entitlements ShareExtension/ShareExtension.entitlements \
    --requirements '=designated => identifier "dev.telun.mac.share"' "$APPEX_PATH"
  # Keep an explicit, stable designated requirement for ad-hoc builds. System
  # services such as Notification Center and Local Network privacy otherwise
  # see only a changing code hash after each update and can lose bundle metadata.
  codesign --force --sign - \
    --entitlements "$APP_ENTITLEMENTS" \
    --requirements '=designated => identifier "dev.telun.mac"' \
    "$APP_PATH"
fi

echo "$APP_PATH"
