import Foundation
@testable import BridgeyMac

/// A marker stored by a test fake (C2.7: the production state is `TlsRotationMarkerState`).
struct TlsRotationMarkerStub { let oldPublicKey: Data? }

extension TlsIdentityLifecycle {
    /// Tests that do not model the signing round-trip: the new key is accepted as proven. The production `rotate` requires `prove`.
    func rotate(abortSessions: @escaping () -> Void, replace: @escaping () -> IdentityRead, publish: @escaping (Data) -> Void = { _ in }) -> Result {
        rotate(abortSessions: abortSessions, replace: replace, prove: { _ in true }, publish: publish)
    }
}
