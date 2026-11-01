# Bridgey recurring defect checklist

Each item comes from a defect that review actually found in this codebase (2026-09 to 2026-10,
reviews of MD-1…MD-10, BLE B1, P5, the F12–F15 hotfix). Apply the items relevant to the change.

| ID | Class | Question | Real example |
|---|---|---|---|
| C1 | Thread confinement | Is state read or written from more than one thread/dispatcher? Is it `@Volatile`, atomic, under a lock, or confined (Mac: main queue)? | Android confirm flags written by a `Dispatchers.IO` coroutine and read by the socket read loop without synchronisation (F12–F15 hotfix review) |
| C2 | Timer evaluation point | Is a deadline only checked on a path that traffic can avoid (e.g. only in `catch SocketTimeoutException`)? Is it measured from a fixed point? | Android 120 s verification timeout bypassable by sending a byte every <10 s |
| C3 | Self-referencing jobs/timers | Does a coroutine/`DispatchWorkItem` check its own `isActive` or reschedule from inside itself? Is the delay computed from the earliest expiry? | Media grace refresh never rescheduled because the running job saw itself as active (P5) |
| C4 | Platform asymmetry | Is the same rule enforced at the same point with the same constants on Mac and Android? Do both test suites assert it? | Mac and Android graces starting at different events (P5); one-sided gate changes |
| C5 | Build reachability | Are symbols declared under `#if DEBUG` / debug source sets used from release code? Is a debug flag reachable in release? | BLE symbols under `#if DEBUG` used from non-debug code; release build would not compile (B1) |
| C6 | Lifecycle reset sites | Is a new per-session/per-device field reset at **every** teardown: disconnect, session end, forget, BLE link loss, sleep, feature disabled, app restart? | Refused-device list not cleared on forget/peersChanged → 10-minute BLE lockout (B1) |
| C7 | Counter consumption | Is a sequence number, nonce or request id consumed before an operation that can still fail? | `seal()` spent a sequence number before `QUEUE_FULL`; next frame rejected (B1) |
| C8 | Multi-device addressing | Does the change address a `deviceId`? Does it use `activePeer`/`activeSession` or the selection where the rule says it must not? | `ui/README.md` rule: actions never target the routed device |
| C9 | Unauthenticated control | Can a message that is plaintext or unauthenticated change session/trust state? | Plaintext `pairing.cancel` ending a connected session (SV2-F14) |
| C10 | Error path state | On every failure branch: is the socket closed, the slot released, the UI told, a reconnect scheduled or deliberately not? | Timeout path falling into "Pairing connection lost" message (hotfix review) |
| C11 | Resource bounds | Is every queue, cache, slot and buffer bounded before allocation? Is an unbounded peer input sized before decode? | 16 pending sockets cap, BLE 4 admission slots |
| C12 | Truthful status | Does UI or diagnostics claim a state (connected, delivered, verified) that was only assumed? | Media "verified" only when a state was **applied** (`docs/protocol.md`) |

Severity hints: C9 and C1 on handshake code are usually High+ (route to security-reviewer);
C5 is High (release build); C6/C7 are Medium unless they break a core flow.
