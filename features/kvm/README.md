# KVM (keyboard, mouse and touchpad of the Mac on the phone)

Moved here from the platform folders on 2026-12-19, **file move only, no change of behaviour**. It is a Labs feature (debug builds only, see [docs/releasing.md](../../docs/releasing.md)); the `.md` files next to the sources describe the parts.

| | Files |
|---|---|
| Android | `android/` — `KvmInputInjector`, `KvmCoordinateMapper`, `KvmCursorOverlay`, `KvmKeyboardSwitcher`, `ScrollGestureAccumulator`, `InputTransport`, `TcpInputTransport`, `TelunAccessibilityService`, `TelunInputMethodService` |
| macOS | `macos/` — `KvmGestureRecognizer`, `KvmKeyMapping`, `KvmPointerCalibration`, `InputTransport`, `TCPInputTransport` |

The message handlers are still in the coordinators. Dependencies: kvm → clipboard (paste), kvm → [screen-share](../screen-share/README.md) (`VideoContentGeometry`).
