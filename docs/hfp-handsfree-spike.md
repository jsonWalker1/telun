# HFP hands-free spike (Mac call audio), 2026-11-17

Status: **parked**. The approach works on hardware. It would ship only as an
experimental, opt-in feature, and it is not in scope for the first Telun
release. No product code exists; the POC lives outside the repo.

Full write-up with diagrams: https://claude.ai/artifact/3aNCtp957ZoRKCdFjNaw47

## Question

Can a call be answered on the Mac, with call audio on the Mac speaker and the
Mac microphone sent to the call, the way an iPhone does it with a Mac?

## What was tried

| Attempt | Path | Result |
| --- | --- | --- |
| Answer with speaker on the phone | Bridgey on Android sets the call audio route | Fails for carrier calls. Telecom's CallAudioRouteController overrides `setCommunicationDevice` (returns true, route stays EARPIECE). Only the default dialer or an InCallService can change it. It never worked, not even on `main`. |
| POC B: Mac as hands-free through the public API | `IOBluetoothHandsFreeDevice` | Service-level connection and answering work. SCO fails with `kIOReturnUnsupported` (-536870201), so there is no audio. |
| **POC C: Mac as hands-free through BTstack** | BTstack drives the built-in controller over the private Skywalk interface (approach from HFPilot) | **Works both ways.** |

## POC C result

Hardware: MacBook Air M4 (Mac16,13, BCM4388, PCIe), macOS 27.0.1 with SIP on,
and a Galaxy S23 Ultra.

- The controller opens from userspace with no root and no entitlement. The
  three Skywalk channels (`hci`, `acl`, `sco`) return `EBUSY` while macOS owns
  the controller.
- HCI is working within 1 s of start, and the service-level connection is up
  within 1 s of `connect`.
- Pairing uses SSP numeric comparison. The phone pairs with "HFPilot" at the
  Mac's own Bluetooth address.
- Answering from the Mac works: `ATA`, then the `+CIEV` call indicators.
- Audio runs over eSCO transparent mode with mSBC at 16 kHz (60 B packets,
  7.5 ms interval).
- Phone to Mac: more than 4,700 frames of 20 ms with no dropout.
- Mac to phone: 2,079 of 2,079 credited frames were sent and the far end heard
  the voice.
- Mac voice processing (AEC) fails. With it on, the input reports 9 channels
  (48 kHz Float32) and the `AVAudioConverter` downmix produced pure silence.
  The POC passed with voice processing off (`NOVP=1`). Without AEC the far end
  can hear the Mac speaker echo.

Not proven:

- another Mac or phone
- turning macOS Bluetooth off and on programmatically
- how bonds behave when macOS and the helper own the same address
- outgoing calls
- calls longer than about 95 s

## Hard constraints

1. **macOS Bluetooth must be off for the whole call.** AirPods, Bluetooth
   keyboards and mice, and the Telun BLE link all drop.
2. **The Skywalk interface is private.** Any macOS update can break it, and it
   rules out the Mac App Store (Developer ID only).
3. **Licensing:**
   - BTstack is free for noncommercial use only (clause 4). A commercial Telun
     needs a BlueKitchen licence or a different stack, such as Bumble
     (Apache 2.0) or our own.
   - HFPilot has no licence file, so none of its code may be used. Only public
     facts were taken from it: IOKit names `AppleConvergedIPCRTIInterface`,
     `ACIPCInterfaceProtocol` and `IOSkywalkNexusUUID`, the `os_channel_*`
     symbols, and the fact that SCO delivers no completed-packet events, so
     synchronous flow control is off.
4. The Claude Code permission classifier blocks building and running the
   helper, so the user has to run it.

## Proposed architecture (if resumed)

- The Telun core sees only an `HFPBackend` protocol (start, stop, pair, accept
  and end a call, start and stop audio, microphone frames sent within credits,
  call and link state events) and a `CallAudioBridge` (AVAudioEngine and AEC).
- A separate helper process holds the controller. It contains our own C code
  (Skywalk HCI transport, HF control, mSBC/CVSD codec glue, IPC, watchdog) and
  an unmodified BTstack (HCI, L2CAP, SDP, RFCOMM, HFP HF).
- IPC: an inherited Unix datagram socketpair with JSON control and binary
  20 ms PCM frames under credit flow control. Every command carries the call
  generation, so stale commands are dropped.
- Lifecycle: feature off by default, with an explicit warning when enabled.
  Per call, after "Answer on Mac":
  1. macOS Bluetooth off
  2. helper start
  3. SLC
  4. `ATA`
  5. eSCO and streaming
  6. hang up
  7. eSCO and SLC teardown
  8. helper stop
  9. macOS Bluetooth back on

  Any failure falls back to the existing Calls behaviour, with audio on the
  phone.
- Estimate: 3–4 weeks of work plus at least 1 week of interop testing, on 3–5
  phones and 2 Macs.

## Kill criteria

- The controller cannot be handed back to macOS reliably (20 cycles without a
  reboot).
- Skywalk channels start to need an entitlement, root or SIP off.
- It works on only one chip or Mac model.
- The phone loses its Classic pairing with macOS after the helper has run.
- Echo on the built-in speakers stays unusable after AEC work.
- The BTstack licence is unacceptable for a commercial Telun.
- More than 5 s pass from "Answer on Mac" to audible audio.

## Next step if resumed

Run a **controller ownership POC**, with no audio and no Telun code:

1. Turn macOS Bluetooth off programmatically.
2. Start the helper and wait for the SLC.
3. Stop the helper and turn macOS Bluetooth back on.
4. Check that AirPods, the keyboard and Telun BLE come back, and that the
   phone still works with macOS.

Repeat 20 times, plus a `kill -9` of the helper during the SLC, and time every
step. Estimate: 1–2 days.

## Artifacts

- POC B (public API): `experiments/hfp-audio-poc/HfpPoc.swift` (uncommitted).
- POC C driver and build script: copied 2026-11-20 to `experiments/hfp-audio-poc/pocc/`
  (`HfpDriver.swift`, `build.sh`, `run.sh`; our own code only), with rebuild steps in
  `experiments/hfp-audio-poc/README.md`. HFPilot and BTstack are not in the repo; the scripts expect
  them in `~/hfp-pocc` (`POCC_WORK`). They were
  a Swift driver for the helper's socket protocol, AVAudioEngine bridging, and
  a clang build of HFPilot's `skywalk-hfp` against BTstack
  `9edb5d82ea6ec4466a393415d65030929330acdf`.
