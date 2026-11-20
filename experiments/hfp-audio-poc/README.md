# HFP call audio experiments (parked until after release)

Can the Mac be the phone's Bluetooth hands-free unit, so a call's audio plays on the Mac speaker
and uses the Mac microphone? Results, constraints, kill criteria and the proposed architecture are
in [`docs/hfp-handsfree-spike.md`](../../docs/hfp-handsfree-spike.md). Status 2026-11-20: POC C
works on one Mac + S23 Ultra; the feature is postponed until after the first release.

Nothing here is part of Telun or its build. Nothing here touches Telun's protocol, pairing or
crypto. Do not ship any of it: see **Licensing**.

## What is here

| Path | What | Result |
|---|---|---|
| `HfpPoc.swift` | POC B: public `IOBluetoothHandsFreeDevice` API (phone paired with macOS) | Call control works, SCO audio fails (`kIOReturnUnsupported`) |
| `pocc/HfpDriver.swift` | POC C driver (our code): runs the helper over its socket protocol, bridges audio with AVAudioEngine | Answer on Mac, mSBC 16 kHz both ways |
| `pocc/build.sh` | Builds HFPilot's `skywalk-hfp` helper against BTstack with clang (no CMake) | — |
| `pocc/run.sh` | `run.sh pair` / `run.sh call` | — |

## Licensing (why the helper is not in the repo)

- **HFPilot** (`skywalk-hfp`, the Skywalk HCI transport) has **no licence file**: none of its code
  may be copied into Telun. It is only checked out next to this folder for the experiment.
- **BTstack** is free for **noncommercial use only**; a commercial Telun needs a BlueKitchen licence
  or another stack (e.g. Bumble, Apache 2.0) or our own.
- Productising means reimplementing the helper (see the spike doc's architecture section).

## Rebuilding POC C

Tested on MacBook Air M4 (Mac16,13, BCM4388), macOS 27.0.1, SIP on, Galaxy S23 Ultra.

1. Work tree outside the repo (default `~/hfp-pocc`, override with `POCC_WORK`):

   ```sh
   mkdir -p ~/hfp-pocc && cd ~/hfp-pocc
   git clone https://github.com/maratsarbasov/HFPilot.git
   git -C HFPilot checkout 90cf04ea144fa7bc2134994975a366e348a90aaf
   git clone https://github.com/bluekitchen/btstack.git
   git -C btstack checkout 9edb5d82ea6ec4466a393415d65030929330acdf
   ```

2. Build the helper: `sh experiments/hfp-audio-poc/pocc/build.sh`. It turns BTstack's synchronous
   flow control off in a copy of `hci.c` (SCO over Skywalk reports no completed packets) and links
   `~/hfp-pocc/build/skywalk-hfp`.
3. **Turn macOS Bluetooth off** (AirPods, BT keyboard/mouse and Telun's BLE link drop while the
   helper owns the controller; with Bluetooth on, the Skywalk channels return `EBUSY`).
4. Run it yourself in Terminal (it needs microphone access; Claude Code's permission check blocks
   building and running the helper, so the user runs these):
   - `sh experiments/hfp-audio-poc/pocc/run.sh pair` once: on the phone pair with **"HFPilot"**
     (numeric comparison). The phone's address is saved to `~/hfp-pocc/build/bond.tlv.addr`.
   - `sh experiments/hfp-audio-poc/pocc/run.sh call`: connects to the phone. Keys (stdin or the FIFO
     `bond.tlv.cmd`): `a` answer, `h` hang up, `q` quit.
5. Turn macOS Bluetooth back on.

Environment switches for the driver:

- `NOVP=1`: voice processing (echo cancellation) off. **Needed today**: with it on, the input
  reports 9 channels and the downmix is silence. Without it the far end can hear the speaker, so
  use wired headphones.
- `MICCH=<n>`: which input channel to use as the microphone (default 0).

Logs: `~/hfp-pocc/build/driver.log`, `helper-pair.log`, `helper-call.log`.

## If this is resumed (after release)

Start with the controller-ownership POC from the spike doc ("Next step if resumed"): turn
Bluetooth off and on programmatically, start/stop the helper 20 times, `kill -9` during the SLC,
and check that AirPods, the keyboard, Telun BLE and the phone's macOS pairing all come back. Only
then: the `HFPBackend` / `CallAudioBridge` split, "Answer on Mac (Bluetooth)" in the notch as a
Labs feature, AEC, and our own helper instead of HFPilot.
