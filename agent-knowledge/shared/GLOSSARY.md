# Glossary

| Term | Meaning in Bridgey | Do not confuse with |
|---|---|---|
| Peer / device | Any Bridgey installation (Mac, Android phone/tablet) | "client", "server", "host", "main device" |
| Pairing | Deliberate first contact that pins the other device's identity key | connecting, discovering |
| Paired / trusted device | A device whose key is pinned locally | connected device |
| Connected | Has an authenticated session right now | paired, nearby |
| Nearby / discovered | Seen via Bonjour/NSD; an unauthenticated claim | trusted |
| Forget | Remove the pin and per-device settings **locally** (user-facing term on both platforms) | disconnect, unpair, revoke |
| Disconnect | End the current session; trust is kept | forget |
| Selected device | UI selection (`selectedDeviceId`) | preferred, routed |
| Preferred device | User's explicit choice for legacy single-peer features (`preferredDeviceID`) | selected, "primary" |
| Routed / active peer | Device the legacy routing seam uses today | selected |
| Session | One authenticated TCP connection to one peer | relationship, link |
| BLE link | Separate authenticated Bluetooth LE link to an already trusted device | session |
| Capability | "My software knows feature X" | permission/grant |
| Grant | "I allow you to use feature X" | capability |
| Context | Observed OS facts (Wi-Fi, lock, permissions) | Mode |
| Mode | User intent (preference, visibility); can only restrict | authorization |
| Peer State | A feature's local copy of a remote device's state, keyed by `deviceId` | Core state |
| SAS / verification code | The six-digit code compared during legacy pairing | PIN, password |
| HW test | A test on the real S23 + MacBook Air hardware | unit test |
| SV2-Fn, MD11-Fn | Finding IDs in `docs/SECURITY_STATUS.md` | — |
| MD-n, Pn | Multi-device and BLE/media work phases | priority levels P0–P3 |

User-facing wording rules: say "device" when it can be a Mac or a phone; say "Forget", never
"Unpair" or "Revoke"; never call a device "main" or "primary".
