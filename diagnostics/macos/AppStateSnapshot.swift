import Foundation

/// What the system lets this process do right now, for the events where "why did it go quiet" is the
/// question (heartbeat timeout, session lost, app start). Categories only: no names, no addresses.
enum AppStateSnapshot {
    static func facts() -> [String: Any?] {
        let info = ProcessInfo.processInfo
        return [
            "lowPowerMode": info.isLowPowerModeEnabled,
            "thermal": thermalToken(info.thermalState),
            "processUptimeMs": Int64(info.systemUptime * 1000) - startedAtMonotonicMs,
        ]
    }

    /// Device header for the start event: the Mac model identifier is hardware, not a person.
    static func device() -> [String: Any?] {
        [
            "model": sysctlString("hw.model"),
            "osVersion": ProcessInfo.processInfo.operatingSystemVersionString,
            "buildSha": Bundle.main.object(forInfoDictionaryKey: "TelunBuildSha") as? String ?? "unknown",
            "locale": Locale.current.identifier,
        ]
    }

    static func thermalToken(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }

    private static let startedAtMonotonicMs = Int64(ProcessInfo.processInfo.systemUptime * 1000)

    private static func sysctlString(_ name: String) -> String {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "unknown" }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return "unknown" }
        return String(cString: buffer)
    }
}
