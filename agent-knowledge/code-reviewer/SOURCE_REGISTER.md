# code-reviewer source register

Stored = what this repository contains. No external text is copied; summaries are original.

| # | Title | Issuer / author | URL | Version / date | Licence | Stored | Why for Bridgey | Capability |
|---|---|---|---|---|---|---|---|---|
| CR-S1 | Best practices for coroutines in Android | Google | https://developer.android.com/kotlin/coroutines/coroutines-best-practices | updated 2026-09-24, read 2026-11-01 | Apache 2.0 | summary in KOTLIN_ANDROID.md | Android code mixes coroutines with blocking sockets | C1, C3, cancellation review |
| CR-S2 | Test Kotlin coroutines on Android | Google | https://developer.android.com/kotlin/coroutines/test | updated 2026-09-22, read | Apache 2.0 | summary | Suggesting deterministic tests for timers | Test-gap suggestions |
| CR-S3 | Optimize for Doze and App Standby | Google | https://developer.android.com/training/monitoring-device-state/doze-standby | updated 2026-10-22, read | Apache 2.0 | summary | Reconnect and timers under Doze | Lifecycle review |
| CR-S4 | Foreground service types | Google | https://developer.android.com/develop/background-work/services/fgs/service-types | updated 2026-10-28, read | Apache 2.0 | summary | Bridgey declares 3 FGS types | Background constraints |
| CR-S5 | Google Engineering Practices — code review guide | Google | https://github.com/google/eng-practices | repository, read 2026-11-01 | CC BY 3.0 | not stored (URL) | General review discipline: design, functionality, tests, complexity | Review method |
| CR-S6 | The Swift Programming Language — Concurrency | Apple / Swift project | https://docs.swift.org/swift-book/documentation/the-swift-programming-language/concurrency/ | current; page JS-rendered, **not read** | Apache 2.0 (swift-book repo, verified) | not stored | Swift concurrency semantics for new async code | C1 on macOS |
| CR-S7 | Swift 6 migration guide (data-race safety) | Swift project | https://www.swift.org/migration/documentation/migrationguide/ | **not read** (JS-rendered) | not verified | not stored | Path to strict concurrency; Bridgey is in Swift 5 mode | Future concurrency review |
| CR-S8 | Java Language Specification, Ch. 17 Threads and Locks | Oracle | https://docs.oracle.com/javase/specs/jls/se21/html/jls-17.html | SE 21; not read this session | Oracle copyright | not stored | Happens-before for Kotlin/JVM | C1 |
| CR-S9 | CWE-362 Race condition; CWE-367 TOCTOU; CWE-400 Uncontrolled resource consumption | MITRE | https://cwe.mitre.org/data/definitions/362.html (and /367, /400) | terms of use read 2026-11-01 | copy allowed with MITRE notice | IDs only | Naming defect classes consistently | C1, C11 |
| CR-S10 | Apple: NWConnection, MenuBarExtra, Keychain Services API docs | Apple | https://developer.apple.com/documentation/network/nwconnection · https://developer.apple.com/documentation/swiftui/menubarextra · https://developer.apple.com/documentation/security/keychain-services | current; not read this session | Apple copyright | URL only | Mac connection, panel and trust storage | macOS lifecycle |
