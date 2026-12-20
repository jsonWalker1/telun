# KVM (keyboard, mouse and touchpad of the Mac on the phone)

Moved here from the platform folders on 2026-12-19, **file move only, no change of behaviour**. The feature is not yet described in full: its state is in
`KVM_*.md` at the repository root and in the `.md` files next to the sources.

| | Files |
|---|---|
| Android | `android/` — `KvmInputInjector`, `KvmCoordinateMapper`, `KvmCursorOverlay`, `KvmKeyboardSwitcher`, `ScrollGestureAccumulator`, `InputTransport`, `TcpInputTransport`, `BridgeyAccessibilityService`, `BridgeyInputMethodService` |
| macOS | `macos/` — `KvmGestureRecognizer`, `KvmKeyMapping`, `KvmPointerCalibration`, `InputTransport`, `TCPInputTransport` |

The message handlers are still in the coordinators. Dependencies: kvm → clipboard (paste), kvm → [screen-share](../screen-share/README.md) (`VideoContentGeometry`).
