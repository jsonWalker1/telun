# code-reviewer knowledge base

Purpose: make reviews of Bridgey changes find the defect classes this codebase actually has
(concurrency across threads, timers and lifecycle reset sites, platform asymmetry, build
configuration), detect regressions against the diff, and always report test gaps.

Start with `INDEX.md`. Read `../shared/QUALITY_STANDARD.md` first on every review.

## What is here
- `REVIEW_WORKFLOW.md` — the step-by-step review method, including diff handling and test-gap mapping.
- `BRIDGEY_DEFECT_CHECKLIST.md` — recurring defect classes from Bridgey's own review history.
- `KOTLIN_ANDROID.md` — coroutines, threading, lifecycle and background rules applied to Bridgey's Android code.
- `SWIFT_MACOS.md` — Dispatch/main-queue, Swift concurrency status, macOS lifecycle and build-config rules.
- `ARCHITECTURE_CONFORMANCE.md` — checkable rules from `ARCHITECTURE.md`.
- `TEST_GAPS.md` — where tests live, how to verify a test exists, test-weakening patterns.
- `SOURCE_REGISTER.md` — external sources.

## Known limitations and outdated references
- The agent has no Bash: it cannot run `git diff`, builds or tests. It depends on the review request
  (diff file path, test results). If those are missing, it must say so in the first lines.
- Concurrency facts about specific classes (e.g. which thread runs `PairingCoordinator.handle`) were
  true on 2026-11-01. Re-verify in the code before citing them.
- The Swift package builds in Swift 5 language mode (`Package.swift: swiftLanguageVersions: [.v5]`).
  Swift 6 strict concurrency checking is **not** enforced, so the compiler does not catch data races.
- Apple's Swift concurrency documentation pages are JavaScript-rendered; they were not fetched for
  this base. Content about them comes from the register summary, not a fresh read.
