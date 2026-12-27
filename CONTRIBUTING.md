# Contributing to Telun

Thank you for looking at Telun. It is a local-first bridge between Android and macOS, maintained by
one person, so changes are reviewed carefully and kept small. Open an issue before starting anything
large.

## Reporting bugs and security issues

- **Bugs and ideas:** open an issue. Say what you did, what you expected and what happened, the
  Android and macOS versions, and the Telun version. **Logs and diagnostics can contain device names and
  network addresses: read them and redact what you do not want public.** Do not paste notification or
  clipboard content.
- **Vulnerabilities:** do not open a public issue; follow [SECURITY.md](SECURITY.md).

## Build and test

macOS 13+ (the Telun app needs 15) with Xcode command line tools; Android Studio's JDK 21 and Android SDK 36.

```bash
swift test                              # macOS and shared Swift code, from the repository root
cd macos && ./build-app.sh              # builds .build/debug/Telun.app

cd android
./gradlew :app:testDebugUnitTest :core:tls-auth:testDebugUnitTest :app:assembleDebug
```

Also run the checks CI runs:

```bash
python3 ci/check_invariants.py          # exported components and permissions against ci/security-baseline.json
python3 tools/test_release.py           # release tooling
```

If you add an exported Android component or a permission, `ci/security-baseline.json` must change in
the same pull request, with the reason in the commit message.

Things that need real devices (networking, Bluetooth, pairing, sleep and restart behaviour, notifications,
calls) cannot be proven by unit tests. Say in the pull request what you tested on which devices.

## Pull requests

- Branch from `main`; one logical change per commit and per pull request, with its tests.
- Commit messages: `type(scope): what and why`, e.g. `fix(android): the camera ring asks for the photo
  permission when it is turned on`. Types in use: `feat`, `fix`, `docs`, `test`, `refactor`, `build`, `ci`, `chore`.
- New features define their messages, permissions, privacy impact and failure behaviour. They are gated
  by a feature switch, and experimental ones are available only in debug (Labs) builds: see
  [docs/releasing.md](docs/releasing.md#labs-what-a-release-build-does-not-contain-rel-29).
- Do not commit keystores, certificates with private keys, tokens, real device logs or personal data.
- Changes to the handshake, cryptography, pairing, trust or what may arrive over the network need
  extra care: describe the attacker model you considered.

## Where things are

[README.md](README.md) has the repository guide; [ARCHITECTURE.md](ARCHITECTURE.md) is the system contract;
[docs/protocol.md](docs/protocol.md) is the wire specification; the TLS design and threat model are in
[docs/architecture/security/tls13/](docs/architecture/security/tls13/README.md); releases are described in
[docs/releasing.md](docs/releasing.md).

## License

Contributions are licensed under the MIT License (see [LICENSE](LICENSE) and [NOTICE](NOTICE)).
