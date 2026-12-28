# Security testing

Telun is a pair of native LAN applications, not an HTTP service. Traditional
web DAST scanners such as OWASP ZAP would only report that there is no web
endpoint and would not exercise the encrypted Telun protocol.

The project therefore uses layered checks:

- Android Lint, Kotlin/JVM unit tests, Swift tests, compiler warnings as errors,
  script syntax checks, and metadata validation on every pull request and push;
- CodeQL `security-extended` analysis for Kotlin/Java and Swift on pull requests,
  pushes to `main`, and a weekly schedule;
- GitHub Dependency Review on pull requests and weekly Dependabot checks for
  Gradle, SwiftPM, and GitHub Actions;
- negative tests for untrusted discovery fields, settings policy, manifest
  permissions, and protocol boundary behavior;
- shared deterministic Android/macOS vectors: the Bluetooth link crypto (P-256 ECDH,
  HKDF keys, check codes, confirmation proofs, AES-GCM), the `tls.auth` signed context
  and `pair-v1`, with negative cases. Both native implementations must match the
  same fixture;
- bounded-frame and malformed-message tests, deterministic reconnect-backoff
  tests, and interrupted-transfer recovery tests on both clients;
- diagnostics tests that ensure exported reports contain aggregate state but
  exclude file names and protocol identifiers.

## 0.6 review

- CodeQL SARIF is checked after upload on every analyzed branch/PR: High/Critical
  security findings or error-level quality results fail the job. A successful
  scan alone is no longer enough. Missing/failed reports fail closed. The gate
  has its own unit tests and does not suppress results or disable queries.
  The only exceptions are listed in `ci/codeql-accepted.json`: each names one rule, one file and the exact source
  line, with a reason, and covers at most `count` findings. An entry that no longer matches a finding fails the
  gate, and an invalid file is an input error.

- Resolved CodeQL `java/android/implicit-pendingintents`: the immutable call
  confirmation PendingIntent now targets a private, explicit Telun activity.
  Only the local tap launches ACTION_DIAL; the fallback does not place a call.
- Added manifest regression coverage for the private confirmation activity and
  permission-protected Quick Settings service. No new Android uses-permission.
- Added URL scheme/credential/length validation tests on both platforms,
  per-session encrypted request-sequence replay tests, and Swift tests for the
  media command allowlist, integer bounds and malformed/oversized artwork.
- Mac automation is opt-in, restricted to locally selected Music/Spotify,
  serialized off the UI thread and time/output bounded. No Accessibility,
  remote shell, browser scripting, artwork URL fetch or media-library scanning.
- Dependency PRs #12, #13 and #14 were reviewed with green Build, CodeQL and
  Dependency Review checks: setup-java v6 and matching AGP 9.4.0 plugins.

Green CodeQL is not a full protocol audit. The control connection is TLS 1.3 with
its own authentication step; the Bluetooth link is a separate custom channel.
Neither has had an independent cryptographic review (see SECURITY.md).
Device/OEM acceptance is tested on real devices before each release.

Future device-level dynamic coverage should extend the interoperability harness
to run both UI applications, mutate authenticated protocol frames, and interrupt
live file streams. It should run in isolated Android emulator and macOS runner
instances with generated identities and no production trust data.
