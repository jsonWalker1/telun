import Foundation

// N4 follow-up: the coordination of Forget, Reset Identity and trust recovery, and the warnings it raises.
// PairingCoordinator cannot be unit-constructed, so this logic lives here with every side effect injected
// (`TrustLifecycle.Effects`); the coordinator is a thin wiring of it, and the tests drive it over a real
// `DeviceRegistry` and a fake Keychain boundary.

/// A warning about an UNRESOLVED trust operation. It is not the transient status line: connections, cancels or
/// other errors never clear or replace it. It lives until the operation it belongs to is resolved (the same
/// device is forgotten successfully, the removal is finished by a recovery, the registry becomes readable) or
/// the user dismisses it.
struct TrustWarning: Equatable, Identifiable {
    enum Kind: Equatable {
        /// Forget changed nothing: the device is still paired.
        case forgetNotStarted(deviceID: String)
        /// Forget is recorded and the device is blocked, but its removal is not finished.
        case forgetIncomplete(deviceID: String)
        /// Reset Identity was refused because the pairing list could not be read; nothing was changed.
        case resetIdentityRefused
        /// Reset Identity stopped before the identity was rotated because these devices are not fully removed
        /// (the Forget did not start, its removal is not finished, or a pin survived).
        case resetIdentityNotCompleted(notRemoved: [String])
        /// Reset Identity stopped before the identity was rotated because the removal could not be verified
        /// (the trust state or the revocation record could not be read).
        case resetIdentityNotVerified
    }

    let kind: Kind
    let message: String

    /// One warning per operation: one per device for Forget, one for Reset Identity.
    var id: String {
        switch kind {
        case let .forgetNotStarted(deviceID), let .forgetIncomplete(deviceID): "forget:\(deviceID.lowercased())"
        case .resetIdentityRefused, .resetIdentityNotCompleted, .resetIdentityNotVerified: "reset-identity"
        }
    }

    var title: String {
        switch kind {
        case .forgetNotStarted, .forgetIncomplete: "Couldn’t remove device"
        case .resetIdentityRefused, .resetIdentityNotCompleted, .resetIdentityNotVerified: "Couldn’t reset identity"
        }
    }

    var deviceID: String? {
        switch kind {
        case let .forgetNotStarted(deviceID), let .forgetIncomplete(deviceID): deviceID
        case .resetIdentityRefused, .resetIdentityNotCompleted, .resetIdentityNotVerified: nil
        }
    }
}

extension TrustWarning {
    /// One line for a space-limited surface (the notch). nil when there is nothing to report.
    static func compactSummary(_ warnings: [TrustWarning]) -> String? {
        switch warnings.count {
        case 0: nil
        case 1: warnings[0].title
        default: "\(warnings.count) trust problems need attention"
        }
    }
}

struct TrustWarnings: Equatable {
    private(set) var items: [TrustWarning] = []

    /// Adds the warning, or replaces the one of the same operation (never another device's).
    mutating func raise(_ warning: TrustWarning) {
        if let index = items.firstIndex(where: { $0.id == warning.id }) {
            items[index] = warning
        } else {
            items.append(warning)
        }
    }

    mutating func resolve(id: String) { items.removeAll { $0.id == id } }

    func contains(id: String) -> Bool { items.contains { $0.id == id } }

    /// A successful Forget of this device removes the warning of THIS device and no other.
    mutating func resolveForget(deviceID: String) {
        items.removeAll { $0.deviceID.map { MacTrustRegistry.sameDevice($0, deviceID) } == true }
    }

    /// Drops the warnings whose cause is gone. Called after a Forget and after a trust recovery; it never
    /// guesses while the registry is unreadable (then nothing can be concluded and nothing is dropped).
    mutating func reconcile(trustReadable: Bool, isTrusted: (String) -> Bool, isRevocationPending: (String) -> Bool) {
        guard trustReadable else { return }
        items.removeAll { warning in
            switch warning.kind {
            case let .forgetIncomplete(deviceID): !isTrusted(deviceID) && !isRevocationPending(deviceID) // the removal finished
            case let .forgetNotStarted(deviceID): !isTrusted(deviceID) // the device is gone after all
            case .resetIdentityRefused, .resetIdentityNotVerified: true // the trust state is readable again
            // Resolved when none of the devices that blocked the reset is paired any more; otherwise a new Reset
            // Identity or the user's Dismiss clears it.
            case let .resetIdentityNotCompleted(notRemoved):
                !notRemoved.contains(where: { isTrusted($0) || isRevocationPending($0) })
            }
        }
    }
}

final class TrustLifecycle {
    /// Everything PairingCoordinator does around the decisions, injected so that the decisions can be tested.
    struct Effects {
        /// Ends a QR repair offer for the device (runs before the registry decides, as before).
        var qrDeviceForgotten: (String) -> Void = { _ in }
        /// The device's other per-device state back to defaults (BLE, notifications, grants, queues…).
        var resetDeviceState: (String) -> Void = { _ in }
        /// Ends the device's session, if it has one, without a reconnect.
        var endSession: (String) -> Void = { _ in }
        var invalidateQrOffers: () -> Void = {}
        /// Ends EVERY TLS handshake and session (recovery of the revocation record removes every pin).
        var endAllTlsSessions: () -> Void = {}
        /// Replaces this Mac's lost key. False when it could not.
        var rotateIdentity: () -> Bool = { true }
        var identityRotationFailed: () -> Void = {}
        var identityRecovered: () -> Void = {}
        /// Names to pair again, after a Reset Identity (only devices that really were removed).
        var devicesToPairAgain: ([String]) -> Void = { _ in }
        /// `trustedDeviceIDs` published to the UI changed.
        var trustedSetChanged: () -> Void = {}
        /// The consumers skipped while the trust state was unreadable (prune, migrations).
        var runDeferredConsumers: () -> Void = {}
        /// BLE-only peers are reconsidered.
        var bleReconsider: () -> Void = {}
        /// The transient "paired devices can't be read" status is no longer true.
        var trustReadable: () -> Void = {}
        var refresh: () -> Void = {}
    }

    enum ResetResult: Equatable {
        /// The pairing list could not be read: nothing changed.
        case refused
        /// Some device could not be removed: the identity was NOT rotated. Names of those devices.
        case notCompleted(notRemoved: [String])
        /// The removal could not be verified (the trust state or the ledger could not be read): NOT rotated.
        case notVerified
        /// Every pairing is removed and verified but the new key could not be created.
        case rotationFailed
        case completed

        /// For logs: the case and a count only, never a device name.
        var logDescription: String {
            switch self {
            case .refused: "refused"
            case .notVerified: "notVerified"
            case let .notCompleted(notRemoved): "notCompleted(notRemoved=\(notRemoved.count))"
            case .rotationFailed: "rotationFailed"
            case .completed: "completed"
            }
        }
    }

    let registry: DeviceRegistry
    let productName: String
    private let effects: Effects

    /// Devices removed by Reset Identity (id -> name), cumulative across attempts until the user dismisses the list.
    private var pairAgain: [String: String] = [:]
    /// Devices a Reset Identity attempted to remove and could not finish (id -> name). A later attempt that finds
    /// them gone (the pending removal finished during its verification) lists them as removed by the reset; a
    /// device that was forgotten by the user earlier is never listed.
    private var attemptedByReset: [String: String] = [:]

    private(set) var warnings = TrustWarnings() {
        didSet { if warnings != oldValue { onWarningsChanged?(warnings.items) } }
    }
    /// Called whenever the set of warnings changes (the coordinator publishes it to the UI).
    var onWarningsChanged: (([TrustWarning]) -> Void)?

    init(registry: DeviceRegistry, productName: String, effects: Effects) {
        self.registry = registry
        self.productName = productName
        self.effects = effects
    }

    // MARK: Forget

    /// Forgets a device and reports what really happened. Only an outcome that took effect ends the device's QR
    /// offer, resets its state and ends its session; `.notStarted` changes nothing and keeps all of it (the same
    /// rule as the phone, where the QR repair is cancelled only when the Forget took effect). The revocation is
    /// recorded before the QR offer ends, so a QR write that is still in flight meets the pending revocation.
    @discardableResult
    func forget(_ deviceID: String) -> ForgetOutcome {
        let name = registry.device(deviceID)?.name ?? "This device"
        let outcome = registry.forget(deviceID)
        if outcome.tookEffect { effects.qrDeviceForgotten(deviceID) }
        effects.trustedSetChanged()
        if outcome.tookEffect {
            effects.resetDeviceState(deviceID)
            effects.endSession(deviceID)
        }
        switch outcome {
        case .completed:
            warnings.resolveForget(deviceID: deviceID)
        case .incomplete:
            warnings.raise(TrustWarning(kind: .forgetIncomplete(deviceID: deviceID),
                                        message: outcome.message(deviceName: name, productName: productName) ?? ""))
        case .notStarted:
            warnings.raise(TrustWarning(kind: .forgetNotStarted(deviceID: deviceID),
                                        message: outcome.message(deviceName: name, productName: productName) ?? ""))
        }
        reconcileWarnings()
        effects.refresh()
        return outcome
    }

    // MARK: Recovery from a lost revocation record

    /// The explicit recovery (C2.8, F3), with Forget's effects for EVERY device it removed: the QR offer ends, per-device state resets, the V1 and TLS sessions end, and every TLS
    /// handshake ends. The registry has already moved every trust generation, so the use gate refuses an old session before these effects run. The effects run when pins were
    /// (or may have been) destroyed, `.completed` or `.failed`; a recovery that destroyed nothing (`.notRecovered`) changes nothing. Not wired to a UI (a product decision).
    @discardableResult
    func recoverLostRevocations() -> MacTrustRegistry.Recovery {
        let outcome = registry.recoverLostRevocations()
        let removed: Set<String>
        switch outcome {
        case .notRecovered: return outcome
        case let .failed(ids), let .completed(ids): removed = ids
        }
        effects.endAllTlsSessions()
        for id in removed.sorted() {
            effects.qrDeviceForgotten(id)
            effects.resetDeviceState(id)
            effects.endSession(id)
        }
        effects.trustedSetChanged()
        if case .completed = outcome { effects.trustReadable(); effects.runDeferredConsumers() }
        reconcileWarnings()
        effects.refresh()
        return outcome
    }

    // MARK: Reset Identity

    /// Removes every pairing and then replaces this Mac's lost key. The key is rotated ONLY when all of this holds
    /// after the Forgets: the trust state was read again and is readable, the revocation record is readable and
    /// empty (no removal is merely "blocked"), and the registry confirms no paired device. Anything else, or
    /// anything ambiguous, stops the reset with the key untouched. An unreadable pairing list refuses the whole
    /// operation before anything changes. Warnings raised by the Forgets stay: a successful reset never clears them.
    func resetIdentity() -> ResetResult {
        switch ResetIdentityGate.decide(known: registry.knownTrustedDeviceIDs) {
        case let .refuse(message):
            warnings.raise(TrustWarning(kind: .resetIdentityRefused, message: message))
            effects.refresh()
            return .refused
        case let .proceed(paired):
            warnings.resolve(id: "reset-identity") // a previous refusal or stop no longer applies
            effects.invalidateQrOffers()
            var names = Dictionary(uniqueKeysWithValues: paired.map { ($0, registry.device($0)?.name ?? "Unknown device") })
            names.merge(attemptedByReset) { current, _ in current }
            let candidates = paired.union(attemptedByReset.keys)
            var notStarted: Set<String> = []
            for id in paired.sorted() where forget(id) == .notStarted { notStarted.insert(id) }

            // A-1: read everything again, let the registry finish what is pending, and only then decide.
            let verification = verifyAllRemoved()
            // F-2: removals the verification just finished no longer deserve their "unfinished" warning. The existing
            // reconcile drops only warnings whose cause is gone (and nothing while the state is unreadable); the
            // reset's own warning is raised below, after this.
            reconcileWarnings()
            let blocked: Set<String>
            switch verification {
            case .unverifiable:
                // Nothing is claimed about which devices are gone; those whose Forget took effect are blocked at
                // least, and are listed so the user knows what to pair again.
                recordPairAgain(paired.subtracting(notStarted), names: names)
                for id in candidates.subtracting(paired.subtracting(notStarted)) { attemptedByReset[id] = names[id] }
                warnings.raise(TrustWarning(kind: .resetIdentityNotVerified,
                    message: "This Mac’s identity was not reset: the removal of the paired devices could not be verified because the Keychain or its revocation record couldn't be read. Try again once it is readable."))
                effects.refresh()
                return .notVerified
            case let .remaining(survivors):
                blocked = notStarted.union(survivors)
            case .clean:
                blocked = notStarted
            }
            let verifiedRemoved = candidates.subtracting(blocked)
            recordPairAgain(verifiedRemoved, names: names) // only devices verified as removed
            for id in verifiedRemoved { attemptedByReset[id] = nil }
            for id in blocked where candidates.contains(id) { attemptedByReset[id] = names[id] }
            guard blocked.isEmpty else {
                let blockedNames = blocked.map { names[$0] ?? registry.device($0)?.name ?? "Unknown device" }.sorted()
                warnings.raise(TrustWarning(kind: .resetIdentityNotCompleted(notRemoved: blocked.sorted()),
                                            message: Self.notCompletedMessage(removed: verifiedRemoved.count, notRemoved: blockedNames)))
                effects.refresh()
                return .notCompleted(notRemoved: blockedNames)
            }
            guard effects.rotateIdentity() else {
                effects.identityRotationFailed()
                effects.refresh()
                return .rotationFailed
            }
            effects.identityRecovered()
            warnings.resolve(id: "reset-identity")
            effects.refresh()
            return .completed
        }
    }

    private enum Verification { case clean, remaining(Set<String>), unverifiable }

    /// Re-reads the trust blob and the revocation record (which also finishes pending removals) and reports what
    /// is left. Fail closed: any failure to read, a locked registry, or an unreadable ledger is `unverifiable`.
    private func verifyAllRemoved() -> Verification {
        guard registry.retryTrustLoad() else { return .unverifiable }
        effects.trustedSetChanged()
        guard let trusted = registry.knownTrustedDeviceIDs else { return .unverifiable }
        switch registry.revocationState() {
        case .unreadable: return .unverifiable
        case .empty: return trusted.isEmpty ? .clean : .remaining(trusted)
        case let .ids(pending): return .remaining(trusted.union(pending))
        }
    }

    private func recordPairAgain(_ ids: Set<String>, names: [String: String]) {
        for id in ids { pairAgain[id] = names[id] ?? "Unknown device" }
        effects.devicesToPairAgain(pairAgain.values.sorted())
    }

    /// A device that was paired again no longer needs to be listed.
    func pairedAgain(deviceID: String) {
        let before = pairAgain.count
        pairAgain = pairAgain.filter { !MacTrustRegistry.sameDevice($0.key, deviceID) }
        if pairAgain.count != before { effects.devicesToPairAgain(pairAgain.values.sorted()) }
    }

    /// What really happened, in words: how many devices were removed or blocked, which were not, and that the
    /// identity was not touched. It never says "nothing else changed" when devices were removed.
    static func notCompletedMessage(removed: Int, notRemoved: [String]) -> String {
        let list = notRemoved.map { "“\($0)”" }.joined(separator: ", ")
        let notRemovedText = notRemoved.count == 1 ? "\(list) is not fully removed (its removal wasn't done or isn't finished)."
                                                   : "\(list) are not fully removed (their removal wasn't done or isn't finished)."
        guard removed > 0 else {
            return "This Mac’s identity was not reset. \(notRemovedText) No device was verified as removed. Try again."
        }
        let removedText = removed == 1 ? "1 other device was removed and must be paired again."
                                       : "\(removed) other devices were removed and must be paired again."
        return "This Mac’s identity was not reset. \(removedText) \(notRemovedText) Try again."
    }

    /// The user dismissed the "pair again" list: the next Reset Identity starts a fresh one.
    func clearPairAgain() { pairAgain = [:]; attemptedByReset = [:] }

    // MARK: Recovery

    /// Retries the trust read only while locked. After a successful read, in this order: the published trusted
    /// set, the consumers that were skipped, BLE, the warnings whose cause is gone, the transient status.
    /// A failed retry changes nothing, in particular no warning.
    @discardableResult
    func recoverTrustIfLocked() -> TrustRetry {
        registry.recoverTrustIfLocked(onRecovered: {
            effects.trustedSetChanged()
            effects.runDeferredConsumers()
            effects.bleReconsider()
            reconcileWarnings()
            deriveWarningsFromLedger() // A-2: a removal still pending after the recovery is shown now, not next launch
            effects.trustReadable()
            effects.refresh()
        })
    }

    /// After a launch: the Forgets that began and still are not verified complete (the revocation ledger is the
    /// only source of truth, no second store). Each becomes a `.forgetIncomplete` warning without a name, because
    /// the ledger holds ids only. Nothing is raised when the ledger is empty or unreadable, and `.notStarted`
    /// is not reconstructed: nothing was recorded for it. The same warning is resolved by `forget`/`reconcile`
    /// once the removal completes.
    func deriveWarningsFromLedger() {
        guard registry.trustLock == nil else { return }
        for deviceID in registry.pendingRevocations().sorted() where registry.identityKey(for: deviceID) == nil {
            // Never replace a warning that already exists for the device (it may carry the name).
            guard !warnings.contains(id: "forget:\(deviceID.lowercased())") else { continue }
            warnings.raise(TrustWarning(kind: .forgetIncomplete(deviceID: deviceID),
                                        message: ForgetOutcome.incomplete.message(deviceName: nil, productName: productName) ?? ""))
        }
        effects.refresh()
    }

    /// The user's explicit Dismiss of one warning.
    func dismissWarning(id: String) {
        warnings.resolve(id: id)
        effects.refresh()
    }

    private func reconcileWarnings() {
        // L5: "readable" means BOTH the trust state and the revocation record can be read. While the ledger is
        // unreadable (even with an unlocked registry) nothing can be concluded: no warning is dropped, in
        // particular not "could not verify", whose cause is exactly that.
        warnings.reconcile(trustReadable: registry.trustLock == nil && registry.revocationState() != .unreadable,
                           isTrusted: { [registry] in registry.identityKey(for: $0) != nil },
                           isRevocationPending: { [registry] in registry.isRevocationPending($0) })
    }
}
