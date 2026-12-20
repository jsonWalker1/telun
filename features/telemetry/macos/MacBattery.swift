import Foundation
import IOKit.ps

/// The Mac's battery as the phone's card shows it.
struct LocalBatteryStatus: Equatable {
    let level: Int
    let isCharging: Bool

    /// A percentage from the power source's capacities; nil when they make no sense. A reading above the maximum is 100 %.
    init?(current: Int, maximum: Int, isCharging: Bool) {
        guard current >= 0, maximum > 0 else { return nil }
        let percent = (Double(current) / Double(maximum) * 100).rounded()
        level = Int(min(max(percent, 0), 100))
        self.isCharging = isCharging
    }
}

func normalizedBatteryStatus(current: Int, maximum: Int, isCharging: Bool) -> LocalBatteryStatus? {
    LocalBatteryStatus(current: current, maximum: maximum, isCharging: isCharging)
}

/// The first power source that reports a usable capacity (a desktop Mac has none).
func currentMacBatteryStatus() -> LocalBatteryStatus? {
    let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
    let sources = IOPSCopyPowerSourcesList(info).takeRetainedValue() as [CFTypeRef]
    for source in sources {
        guard let details = IOPSGetPowerSourceDescription(info, source).takeUnretainedValue() as? [String: Any],
              let current = details[kIOPSCurrentCapacityKey] as? Int,
              let maximum = details[kIOPSMaxCapacityKey] as? Int,
              let status = LocalBatteryStatus(current: current, maximum: maximum,
                                              isCharging: details[kIOPSIsChargingKey] as? Bool ?? false) else { continue }
        return status
    }
    return nil
}
