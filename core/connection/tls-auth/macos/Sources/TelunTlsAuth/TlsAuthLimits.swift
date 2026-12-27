import Foundation

/// Every limit of the tls.auth core as data. The defaults are the P9 starting values
/// (docs/architecture/security/tls13/P9_MEASUREMENTS.md section 11); they are configuration, not approved production limits.
public struct TlsAuthLimits: Equatable {
    /// The protocol version carried in `hello` and in the signed context.
    public static let protocolVersion: UInt8 = 1
    /// The purpose byte of the signed context (decisions.md "Účel spojení"): the first release has only the control connection.
    public static let purposeControl: UInt8 = 1

    public var knownPerSource = 10, unknownPerSource = 5
    public var window: TimeInterval = 10
    public var globalSignatures = 20, reservedForKnown = 10
    public var admissionPerUnknownSource = 20
    /// Finite on purpose: a known source is not exempt from admission (an assumption of this design, not measured).
    public var admissionPerKnownSource = 40
    public var maxPending = 64, maxPendingPerSource = 8
    /// Review L-1: pending slots of maxPending kept for sources that authenticated before.
    public var reservedPendingForKnown = 8
    public var helloTimeout: TimeInterval = 2, handshakeTimeout: TimeInterval = 5, silentCloseDeadline: TimeInterval = 0.3
    public var preAuthFrameCap = 1024
    public var knownSourceTTL: TimeInterval = 600
    public var minimumVersion: UInt8 = 1
    public var maxConsecutiveKeyFailures = 5
    public var endpointBlockDuration: TimeInterval = 60

    public init() {}
}
