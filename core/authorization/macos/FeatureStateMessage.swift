import Foundation

/// A peer's `features.update`, classified the way Android classifies it (`receiveFeatureState`). Negotiation is the one
/// message a session cannot do without, so unlike other kinds a broken one is not just dropped (docs/protocol.md,
/// "A message that fails its checks"):
/// - `valid`: version 1, a `features` object, every feature a legacy peer always sends present and a boolean;
/// - `unknownVersion`: a newer peer; ignored, so the two can still talk with what they negotiated before;
/// - `broken`: not JSON, no `features` object, a required feature missing, or any known feature that is not a boolean.
///   The session ends.
enum FeatureStateMessage: Equatable {
    case valid([String: Bool])
    case unknownVersion
    case broken

    static func parse(_ plaintext: Data) -> FeatureStateMessage {
        guard let object = (try? JSONSerialization.jsonObject(with: plaintext)) as? [String: Any],
              let values = object["features"] as? [String: Any] else { return .broken }
        guard let version = object["version"], !isBoolean(version), (version as? Int) == 1 else { return .unknownVersion }
        var capabilities: [String: Bool] = [:]
        for feature in BridgeyFeature.allCases {
            guard let value = values[feature.rawValue] else {
                if featureEnabledByLegacyPeer(feature) { return .broken }
                capabilities[feature.rawValue] = false
                continue
            }
            guard isBoolean(value), let flag = value as? Bool else { return .broken }
            capabilities[feature.rawValue] = flag
        }
        return .valid(capabilities)
    }

    /// JSON `true`/`false`, not the numbers 1 and 0 (both bridge to Bool through NSNumber).
    private static func isBoolean(_ value: Any) -> Bool {
        CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID()
    }
}
