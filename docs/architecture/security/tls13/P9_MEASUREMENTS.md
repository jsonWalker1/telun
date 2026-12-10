# P9 measurements, rounds 1 to 3 (2026-12-10)

**Status: CLOSED as a completed measurement (2026-12-10), with explicit limitations (section 12).** The values in sections 4, 8 and 11 are *starting values* for the implementation, configurable, not approved final limits. Scenarios that were not verified are tracked in the backlog (TLS-23 to TLS-27) and do **not** block the TLS work.

Purpose: replace the placeholders `[Pn]` of [wire.md](wire.md) §6 and §7 (signing budget, connection cap, delays, timeouts) with evidence. This is **round 1**:
one Mac (Mac16,13, macOS 27.0.1, Secure Enclave key), one Samsung S23 Ultra (API 37, Keystore TEE), one Wi-Fi network, one run per row unless stated. Everything
is [OBS] and **not** validated for other hardware or networks. The tool is the throwaway spike `experiments/tls-exporter-spike/` (commands `bench-sign`,
`flood`, `slowloris`, `--es mode bench`); raw outputs are in its `RESULTS.md`. Spike handshake = `wire.md` draft 1 with a budget and a reserved slice added for this test.

## 1. Cost of one operation

| Operation | Result |
|---|---|
| Secure Enclave signature (Mac), 300 sequential | p50 4.4 ms, p95 4.6 ms, max 4.8 ms, **227 signatures/s** |
| Keystore TEE signature (phone, `isInsideSecureHardware=true`), 200 sequential | p50 3.1 ms, p95 4.1 ms, max 8.1 ms, **305 signatures/s** |
| Throw-away leaf + hand-built PKCS#12 import (Mac), n=20 | p50 2.3 ms, p95 3.0 ms |
| Throw-away leaf + in-memory KeyStore + SSLContext (phone), n=20 | p50 0.9 ms, p95 1.1 ms |
| Whole connection phone → Mac: leaf, TCP, TLS 1.3, `hello`, two hardware signatures, `ok`; n=10 | p50 79.7 ms, p95 97.8 ms, max 102.8 ms (Wi-Fi, RSSI ≈ −72 dBm; no v1 baseline measured here) |

Reading: the cost of `tls.auth` per connection is a few milliseconds of hardware time on each side; a legitimate reconnect is not noticeable. The hardware is **not** the limit that a
budget must protect against wearing: it is the limit an attacker could drive to full utilisation (next row).

## 2. Listener capacity and the flood

| Test | Result |
|---|---|
| Acceptor without any budget, flood of 600 `hello` claiming a pinned id from one source, 8 in flight | **215 connections/s, all 600 signed** (p50 36.7 ms from connect to `auth_acceptor`): an unbudgeted listener lets one LAN host keep the Secure Enclave nearly saturated (≈ 227/s is the hardware ceiling) |
| Same acceptor with the draft budget (3 per source, 6 global, per 10 s), two flooding sources (127.0.0.1 and the Mac's LAN address, 4 in flight each, ≈ 40 s) | accepted 415, **signed 19**, silent closes 414: the hardware is used ≈ 0.5 times per second instead of 215 |
| Real phone dials during that flood, **no reserved slice** | **4 of 4 dials refused** (acceptor closed without a reply): two sources exhaust the global budget and block the real peer. The DoS of audit A2 / reviewer F3 is real |
| The same with **2 of the 6 global slots reserved** for sources that completed `tls.auth` in the last 10 minutes | **4 of 4 dials succeeded**; signatures stayed at 15 during the flood |

Limits of this evidence: the reservation was keyed by source address, the attacker could not spoof the phone's address (TCP) and the two attacking sources were on the same host;
**IPv6 /64 grouping, NAT (several phones behind one address) and a distributed attacker were not tested**. A flooder that shares the phone's own address would exhaust the phone's own
per-source budget.

## 3. Idle pre-authentication connections (slowloris)

300 TLS connections that complete the handshake and send nothing: the spike acceptor accepted all 300, held them for the full 20 s **with no timeout**, and grew by
≈ 20 MB of resident memory (**≈ 68 KB per pending connection**: 11.7 MB → 32.1 MB). A real phone dial during that period still succeeded. Consequence: without a first-frame timeout and a cap on
pending connections the acceptor's memory and file descriptors are an attacker's resource; `wire.md` §6 now requires both, this fixes the order of magnitude.

## 4. Proposed starting values for `wire.md` (not decided, not validated)

Derived from the rows above; to be confirmed by round 2 and approved by the owner. A legitimate dialer under the existing backoff (`min(2^n, 30) s`) makes about 4 attempts in 10 s in its worst burst.

| Parameter | Proposal | Basis |
|---|---|---|
| Per-source signatures | 5 per 10 s, **budget key `p64known`** (round 2): a source that completed `tls.auth` in the last 10 minutes is keyed by its full address, every other source by its /64 prefix (IPv4: full address) | covers the worst legitimate burst; plain /64 keying blocked the real phone, plain per-address keying lets one host rotate addresses (section 6). 3 was enough in the spike but leaves no margin for two phones behind one NAT (section 9) |
| Global signatures | 20 per 10 s | ≈ 2 signatures/s of ≈ 227–305/s available: < 1 % of the hardware |
| Reserved slice | 10 of the 20 for sources that completed `tls.auth` within 10 minutes | the test needed ≥ 2 of 6; keeps the reservation a third or more of the pool |
| Pending pre-auth connections | 64 total, 8 per source | ≈ 4.4 MB at 68 KB each |
| First-frame (`hello`) timeout | 2 s after TLS ready | a legitimate `hello` follows the handshake by one round trip (≈ 15–100 ms observed) |
| Handshake timeout | 5 s | |
| Silent-close delay | 300 ms, deadline measured from `accept()` | the observed refusal times varied 536–645 ms with a 500 ms delay, so the delay hides little; keep it short to hold fewer sockets |

## 5. Not measured in round 1 (see round 2 below)

CPU use of the acceptor under flood; battery cost on the phone as acceptor; IPv6 and NAT behaviour; many real peers; Android API 31/32 and other vendors; a Mac under load from other apps;
v1 handshake baseline for the same network; timing leakage of refusals. The budget numbers above are therefore **starting values**, to be revised.

## 6. Round 2: IPv6, keying of the per-source budget (2026-12-10)

Setup: the Mac has three global IPv6 addresses in one /64 (`2a02:8308:6092:1c00::/64`), the phone is in the same /64. Three flooding sources (the Mac's three addresses, 4 connections in
flight each, ≈ 45 s) and 4 real dials from the phone over IPv6 after a warm-up dial. Budget: 5 per source, 20 global, 10 reserved for known sources, per 10 s. The same budget with three keying modes:

| Budget key | Real phone, 4 dials | Server counters at the end (accepted / signed / silent / ok) | Reading |
|---|---|---|---|
| full address (`addr`) | **4 of 4 succeeded** | 609 / 33 / 604 / 5 | 28 signatures went to the attacker (3 addresses × 5 per window); a host with many addresses (privacy extensions, a whole /64) multiplies this |
| /64 prefix for everyone (`p64`, the reviewer's F3 wording) | **0 of 4: refused** | 596 / 16 / 595 / 1 | on a home LAN every device is in the same /64, so one flooding host shares its per-source budget with the real peer and blocks it |
| full address for known sources, /64 for the rest (`p64known`) | **4 of 4 succeeded** | 608 / 20 / 603 / 5 | attackers are bounded by one shared budget (≈ 15 signatures) and the known peer keeps its own |

Conclusion (round 1 data, n=1 per row): **do not key on the /64 alone**. Key known peers by their address and everything else by the /64. Limitation: the known set is held in memory and keyed by source address, so a peer that has never connected from
this address, a restarted Mac, or a peer whose address changed is "unknown" and shares the /64 budget with an attacker until it completes `tls.auth` once; an attacker cannot join the known set without a pinned identity key.

## 7. Round 2: CPU

Percent of one core. The Mac has 10 cores, the phone shows 6 online cores in `nproc`.

| Acceptor | Flood | CPU of the acceptor process |
|---|---|---|
| Mac | unbudgeted, 8 in flight (≈ 215 signed connections/s) | 20–24 % of one core, 22–25 MB |
| Mac | defended (5 per source, 20 global, reserve 10, `p64known`) | ≈ 3 % of one core, ≈ 6.7 MB |
| Phone (S23 Ultra) | unbudgeted, 8 in flight from the Mac over Wi-Fi (≈ 55 signed connections/s, 829 of 831 signed in 15 s) | **64–74 % of one core**, 142–156 MB RSS |
| Phone | defended (3 per source, 6 global): 6 of 198 connections signed in the same period | **10–18 % of one core**, ≈ 135 MB RSS |

Reading: the budget removes almost all signature work, but each refused connection still costs a full TLS handshake plus the delay, so a flood still keeps a phone core partly busy (10–18 % in this run).
The budget cannot reduce that: only a **connection-rate limit before the TLS handshake** (accept-queue and per-source rate limit) and the pending-connection cap of §4 can. Energy was not measured (CPU time is the only proxy); the measurements of `batterystats`
and `cpuinfo` for the spike app did not change during the test and were discarded.

## 8. Added or changed starting values

| Parameter | Change after round 2 |
|---|---|
| Budget key | `p64known` (section 6) instead of "IPv6: /64" |
| New: connection rate before the handshake | a per-source limit on new TCP connections and an accept-queue cap, **value to be set in round 3**: the budget does not bound handshake CPU (section 7) |

## 9. Not done in round 2, and why

- **NAT (several phones behind one address):** only one phone is available. Reasoning only: a worst-case legitimate reconnect burst is about 4 attempts in 10 s per device; two devices behind one address make 8 > 5, so the second device would be refused. Options for round 3: a per-source limit of 8–10, or a sub-budget per claimed deviceId.
- **Second Android vendor, API 31/32:** no device; the Xiaomi runs API 29 and is below `minSdk` 31.
- **Battery energy:** not measured (section 7).
- **v1 handshake baseline on the same Wi-Fi:** not measured, so no statement about the relative cost of `tls.auth`.
- **Distributed attackers and spoofed sources:** not tested; TCP prevents blind spoofing, a large botnet is out of scope for a LAN threat model.

## 10. Round 3: admission before the TLS handshake (2026-12-10)

The spike now refuses a new TCP connection **before any TLS work**: Mac `newConnectionHandler` cancels the unstarted `NWConnection`, Android closes the accepted socket before `startHandshake`. Rules tested:
per source at most 20 new connections per 10 s window (a source keyed like the budget, section 6) and at most 64 connections in flight in total; a **known** source (completed `tls.auth` in the last 10 minutes) is not limited here.

| Where | Flood (8 in flight on the Mac, loopback client, 0.3 s client timeout) | Result |
|---|---|---|
| Mac acceptor, budget only | 221 handshakes accepted in ≈ 6 s | CPU of the server 4.9–5.5 % of one core, 8.0–8.4 MB |
| Mac acceptor, budget + admission | 20 accepted, **201 refused before TLS** | CPU **0.8–0.9 %**, 7.5–7.8 MB |
| Phone acceptor (flood over Wi-Fi, 48 in flight, 1.5 s client timeout) unbudgeted / budget only / budget + admission | accepted 146 / 99 / **20**; signed 109 / 3 / 3; refused before TLS 0 / 0 / **48** | CPU **not measured reliably**: the Wi-Fi link (RSSI ≈ −72 dBm) and the flood client's own timeouts kept the phone's CPU near 0 % at the sampling moments, so no phone CPU figure is claimed; the evidence is the number of handshakes that reached the phone |

Reading: admission removes the handshake work for a flood from an unknown source on the Mac (CPU from ≈ 5 % to < 1 % of a core at ≈ 35–50 attempts per second) and cut the handshakes reaching the phone by about 5× in the same period. A refused connection still
costs a TCP accept. **Not shown:** that a real peer is unaffected by admission while a flood runs on the phone (the phone does not accept inbound IPv6 TCP from the Mac in this network, so the legitimate dialer and the flood could not be given different source addresses; a known-source exemption was therefore only exercised
on the Mac side in sections 2 and 6, not through the admission limiter).

### NAT burst (two devices behind one address)

A real phone (screen unlocked, app in the foreground) did **8 sequential dials in about 8 s** (gap 1 s) from one source address, which is the worst-case reconnect of two devices behind one NAT (about 4 attempts each under the backoff). The Mac acceptor used a per-source limit of 5, 8 and 10 per 10 s (global 100, no reserve), one run each:

| Per-source limit per 10 s | Dials authenticated |
|---|---|
| 5 | **5 of 8** (the 6th to 8th were refused) |
| 8 | 8 of 8 |
| 10 | 8 of 8 |

So a limit of 5 refuses a legitimate second device behind the same NAT; 8 is just enough for exactly this burst and leaves no margin. (An earlier attempt with a locked screen stalled after 3–4 dials because Android restricts the background app's network; that attempt produced no figure and is not counted.)

## 11. Updated starting values after round 3

| Parameter | Value |
|---|---|
| Per-source signatures | **known sources 10 per 10 s** (keyed by full address: covers two devices behind one NAT with margin over the measured burst of 8), **unknown sources 5 per 10 s** (keyed by the /64, section 6) |
| Global signatures | 20 per 10 s, of which 10 reserved for known sources |
| Pre-handshake admission, unknown sources | 20 new connections per 10 s per source key, 64 in flight in total, known sources exempt (to be validated with a real peer during a flood) |
| Everything else | as in sections 4 and 8 |

Still open: a flood measured against a real peer on the phone (inbound IPv6 to the phone did not work here), energy, a second vendor and API 31/32, the v1 baseline, three or more devices behind one NAT.

## 12. Closure of P9 and explicit limitations

What P9 established ([OBS], one Mac Mac16,13 / macOS 27.0.1, one Samsung S23 Ultra / API 37, one Wi-Fi network, one run per row unless stated):
the cost of a hardware signature and of a throw-away leaf (section 1); that an unbudgeted listener is a hardware-saturation lever (215 signed connections/s); that a budget without a reserved slice lets two flooding sources block a real peer and a reserved slice prevents it; that idle pre-authentication connections cost ≈ 68 KB each and need a cap and a timeout; that keying the per-source budget by the /64 alone blocks the real peer on a home LAN and a known-by-address / unknown-by-/64 key does not; that admission before the TLS handshake removes the handshake cost of a flood on the Mac; and that a per-source limit of 5 refuses a legitimate second device behind one NAT while 8 and 10 do not.

**Limitations of this evidence (stated, not hidden):**

| Limitation | Consequence |
|---|---|
| One Mac, one phone, one network, one run per row | no confidence interval; every number is a starting value to be re-measured on the first implementation |
| Phone CPU under a flood not measured (weak Wi-Fi, −72 dBm throttled the flood) | only the number of handshakes reaching the phone is evidence; no CPU or energy figure for the phone |
| No flood against a real peer on the phone (inbound IPv6 TCP to the phone failed in this network, so attacker and peer shared a source) | the known-source exemption was verified on the Mac only |
| NAT tested with one device simulating two (a burst of 8 dials) | three or more devices behind one address are not covered |
| No second Android vendor, no API 31/32, no second Mac | `minSdk` 31 behaviour of Conscrypt and Secure Enclave versus software key are not covered |
| No v1 handshake baseline on the same network | no statement about the relative cost of `tls.auth` |
| Energy not measured | CPU time only as a proxy, and only on the Mac |
| The spike handshake is `wire.md` draft 1 plus a budget and an admission limiter added for the tests | the measured code is not the production code |

Follow-up scenarios are in the backlog as TLS-23 to TLS-27. None of them is a precondition for starting the implementation; the limits are configuration (see [interfaces.md](interfaces.md)).
