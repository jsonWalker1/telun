# tls-exporter-spike

Throwaway spike, **not Telun**. It answers S3 and S4 of docs/architecture/security/tls13/: (S3) do macOS, Android and OpenSSL
export the same TLS 1.3 keying material for the same session (RFC 8446 section 7.5), including with mutual authentication; (S4)
can macOS hold a leaf `SecIdentity` in memory without writing anything to a keychain. The certificates in `certs/` are
30-day throwaway keys generated with openssl for the test only (the private keys are git-ignored). No Telun code, no Telun keys.
Mac: `mac/tlsspike.swift` (`serve <port>` / `dial <host> <port>`); Android: `android/` (own applicationId `dev.bridgey.tlsspike`).

## Contents and how to reproduce (added 2026-12-10)

| Path | What |
|---|---|
| `mac/tlsspike.swift` | Mac side: Network.framework TLS 1.3 server/client, in-memory leaf (hand-built X.509 and PKCS#12), `tls.auth` v2 (`wire.md` draft 1), data-transfer mode. Built with `swiftc -O tlsspike.swift -o tlsspike` |
| `android/` | Android side (`dev.bridgey.tlsspike`, minSdk 31): same protocol, Keystore identity key, software leaf in an in-memory `KeyStore`. Build with the JDK 21 from Homebrew: `JAVA_HOME=/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home ./gradlew assembleDebug` |
| `certs/` | throwaway certificates for the first S3/S4 runs (private keys are git-ignored) |
| `RESULTS.md` | every observation with the date; read this for the outcome |

Environment variables of `tlsspike` (Mac): `EPHEMERAL=p12mac` (leaf from the hand-built PKCS#12; `p12` without MAC is expected to **fail**,
unset = old PKCS#12 file from `certs/`), `AUTH=1` (acceptor) or `AUTH=<mode>` for the dialer (`normal|forged|replay|tamper`), `XFER=<MiB>` (data transfer after `ok`).
State (identity key blob, pin of the peer) is kept in `mac/state/` (git-ignored).

Android app intents (`adb shell am start -n dev.bridgey.tlsspike/.MainActivity ...`): `--es mode <normal|forged|replay|tamper|garbage|xfer|showkey>`,
`--es host <Mac IP>`, `--es claim <dialer id>`, `--es acceptorId <id>`, `--ez listen true` (phone = acceptor, one connection), `--es macpin <hex>`
(install the Mac identity public key), `--es revoked <id>` (simulate a pending revocation), `--ei mb <MiB>` (with `mode xfer`).

Procedure of the S-A v2 suite: (1) `rm -rf mac/state` and `adb shell pm clear dev.bridgey.tlsspike`; (2) start `AUTH=1 EPHEMERAL=p12mac ./tlsspike serve 42900`
and read the Mac `IK_PUB=` from its log; (3) `--es mode showkey` on the phone and read its `IK_PUB=` from logcat; (4) install the phone key on the Mac
(`xxd -r -p` into `mac/state/peer.pin`) and the Mac key on the phone (`--es macpin`); (5) run the cases of `RESULTS.md`; (6) for the reverse direction
start the phone with `--ez listen true` and run `AUTH=<mode> EPHEMERAL=p12mac ./tlsspike dial <phone IP> 42901` (the dial process does not exit by itself).
Phone must be unlocked and awake; the Mac's LAN address can change between runs, pass it explicitly. The spike is not production code and must not be copied into Telun.
