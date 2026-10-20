# Experiments

Research and proof-of-concept code. **Nothing here is part of a production build**, and
production code never depends on it. Results that graduate move into their real domain.

| Experiment | Status |
|---|---|
| smb-poc (planned move) | currently `SmbPoc*.kt` in the production app and manifest |
| ble-transport-poc | `ble-transport-poc/` - BLE + POC TCP transport experiment, compiled into **debug builds only** (Android `debug` source set, macOS `#if DEBUG`); see its README |
| kvm-gaming-udp-poc (planned move) | currently `GamingUdp*` (no production use) — basis for a future UDP auxiliary channel |
