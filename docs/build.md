# Build and run

Telun is built from source until the first packaged release. Run the tests and checks CI runs as described in [CONTRIBUTING.md](../CONTRIBUTING.md).

### macOS (15+)

```bash
swift test                 # from the repository root
cd macos && ./build-app.sh # builds .build/debug/Telun.app
open .build/debug/Telun.app
```

Quit a running Telun before rebuilding. `build-app.sh` signs with an
"Apple Development" certificate when one is in the keychain (a free Apple ID is
enough), which keeps the app's identity stable so macOS does not ask for Keychain
access after every rebuild. If the certificate shows as not valid, import Apple's
intermediate [AppleWWDRCAG3.cer](https://www.apple.com/certificateauthority/AppleWWDRCAG3.cer).
Set `TELUN_ADHOC_SIGNING=1` to force ad-hoc signing.

### Android (12+)

Requires Android Studio's bundled JDK and Android SDK 36.

```bash
cd android
./gradlew :app:testDebugUnitTest :app:assembleDebug
adb install -r app/build/outputs/apk/debug/app-debug.apk
```

Never commit an Android keystore.


### Bluetooth link

Off until you turn it on, on both devices: in the setup guide or in Settings (Mac: **Setup → Bluetooth link**;
Android: the Bluetooth step). It keeps the phone connected to the Mac when there is no shared Wi-Fi.
The apps say what it means before you enable it: it is one more way for a device within radio range
to try to reach Telun, it uses the same pairing as Wi-Fi, and only devices you have already paired
can connect. The link is authenticated separately.

Over Bluetooth only small control messages travel (notifications, clipboard, calls, media and
similar); **file transfers need the network connection**.
