import Foundation

// THE AVAILABILITY GATE of the TLS transport (phase-c-plan.md section 8, decision D-B1). The TLS transport needs macOS 15 or later (`kSecImportToMemoryOnly`, section 15.2 of
// interfaces.md); the application as a whole keeps its macOS 13 deployment target. Every other public declaration of this module is `@available(macOS 15.0, *)`, so code built for
// macOS 13 cannot use it without `#available`; this file is the one place that decides, and it imports no TLS API (only Foundation). A refusal is a typed value: no socket,
// no key and no fallback to another transport follow from it, and nothing here chooses an alternative.

/// The decision, as a value. `actualMajorVersion` is reported only so the caller can say why.
public enum TlsTransportAvailability: Equatable {
    case available
    case unavailable(minimumMajorVersion: Int, actualMajorVersion: Int)

    public static let minimumMajorVersion = 15

    /// Pure: depends only on the version argument.
    public static func evaluate(majorVersion: Int) -> TlsTransportAvailability {
        majorVersion >= minimumMajorVersion ? .available : .unavailable(minimumMajorVersion: minimumMajorVersion, actualMajorVersion: majorVersion)
    }

    /// The decision for the system that runs this process.
    public static func current() -> TlsTransportAvailability {
        evaluate(majorVersion: ProcessInfo.processInfo.operatingSystemVersion.majorVersion)
    }
}

public struct TlsTransportUnavailable: Error, Equatable {
    public let minimumMajorVersion: Int
    public let actualMajorVersion: Int
}

/// Proof that the gate passed. It exists only as the result of `TlsTransportGate.enter()`, so a later listener or dialer (all of them `@available(macOS 15.0, *)`) that takes an
/// entry as an argument cannot be created without the check. It holds no TLS API and no state, which is why it needs no availability itself and can be passed through
/// code built for macOS 13.
public struct TlsTransportEntry: Equatable {
    fileprivate init() {}
}

public enum TlsTransportGate {
    /// The single runtime check before the TLS layer is entered. `majorVersion` defaults to this system's. A refusal is a value, never a crash, and never a fallback.
    public static func enter(majorVersion: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion) -> Result<TlsTransportEntry, TlsTransportUnavailable> {
        switch TlsTransportAvailability.evaluate(majorVersion: majorVersion) {
        case .unavailable(let minimum, let actual):
            return .failure(TlsTransportUnavailable(minimumMajorVersion: minimum, actualMajorVersion: actual))
        case .available:
            // The compiler-visible half of the same decision: code after this check may use macOS 15 APIs. If the two ever disagreed the answer is a refusal.
            if #available(macOS 15.0, *) { return .success(TlsTransportEntry()) }
            return .failure(TlsTransportUnavailable(minimumMajorVersion: TlsTransportAvailability.minimumMajorVersion, actualMajorVersion: majorVersion))
        }
    }
}
