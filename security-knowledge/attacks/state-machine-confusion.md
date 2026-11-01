# State-machine confusion

> Card = navigation aid, not an authority. Written 2026-10-31.

## 1. Summary
An implementation accepts a message in a state where it should not (skipped, repeated or
reordered messages), or acts on a message before all checks that should precede it.

## 2. Mechanism / property
- TLS 1.3 gives explicit client and server state machines. Headings verified: [RFC9846 App. A.1, rfc9846.txt:5466–5503; App. A.2, 5504–5546].
- Recipients MUST verify Finished and terminate on failure; data sent before the peer's Finished
  has no assurance of identity or liveness. Verified: [RFC9846 §4.5.3, rfc9846.txt:3109–3169].
- Implementation pitfalls list (fragmentation, unknown extensions, HRR handling, timing
  countermeasures). Verified: [RFC9846 App. C.3, rfc9846.txt:6102–6180].
- Error alerts and connection termination. Heading verified: [RFC9846 §6.2, rfc9846.txt:3888–4022].

## 3. Preconditions
Handlers dispatch on message type without checking the current state; error/legacy/debug paths
skip checks; state changes (persisting trust, unlocking features) happen before the last
authentication check; timers or concurrent sessions race.

## 4. Impact
Authentication bypass, session hijack, persistent trust from an unauthenticated peer, crashes.

## 5. Sources
RFC 9846 App. A, App. C.3, §4.5.3, §6.2. Not local: SMACK (Beurdouche et al., S&P 2015) — no local source.

## 6. Where to check in Bridgey
- QR spec §6 state tables vs. message handlers on both platforms: for each state, is every
  message kind outside the table rejected and the session failed?
- Ordering: is each persistent effect (pin write, identify, feature grant) placed **after** every
  check that should guard it (signature, Finished/Done MAC, user Accept)? Do goals (§1), state
  tables (§6) and per-message check lists (§4.3) agree on that order?
- Session mode (none/legacy/QR): fixed by the first message and enforced by the gate on both platforms?
- Bridgey history: commit `189462f` ("pairing: run the TCP handshake once per session") fixed
  handshake messages accepted on an already connected session — the same class.

## 7. Open questions
- A test that sends every message kind in every state (QR §11.2 negative tests)?
