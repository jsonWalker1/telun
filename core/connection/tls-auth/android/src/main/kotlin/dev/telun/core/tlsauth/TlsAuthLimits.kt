package dev.telun.core.tlsauth

/**
 * Every limit of the tls.auth core as data. The defaults are the P9 starting values
 * (docs/architecture/security/tls13/P9_MEASUREMENTS.md section 11); they are configuration, not approved production limits.
 */
class TlsAuthLimits {
    var knownPerSource = 10
    var unknownPerSource = 5
    var windowSeconds = 10.0
    var globalSignatures = 20
    var reservedForKnown = 10
    var admissionPerUnknownSource = 20
    /** Finite on purpose: a known source is not exempt from admission (an assumption of this design, not measured). */
    var admissionPerKnownSource = 40
    var maxPending = 64
    var maxPendingPerSource = 8
    /** Review L-1: pending slots of maxPending kept for sources that authenticated before. */
    var reservedPendingForKnown = 8
    var helloTimeoutSeconds = 2.0
    var handshakeTimeoutSeconds = 5.0
    var silentCloseDeadlineSeconds = 0.3
    var preAuthFrameCap = 1024
    var knownSourceTtlSeconds = 600.0
    var minimumVersion = 1
    var maxConsecutiveKeyFailures = 5
    var endpointBlockDurationSeconds = 60.0

    companion object {
        /** The protocol version carried in `hello` and in the signed context. */
        const val PROTOCOL_VERSION = 1
        /** The purpose byte of the signed context (decisions.md "Účel spojení"): the first release has only the control connection. */
        const val PURPOSE_CONTROL = 1
    }
}
