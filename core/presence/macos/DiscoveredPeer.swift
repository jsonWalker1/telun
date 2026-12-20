import Foundation

/// A device seen on the network. Everything here is a hint from an unauthenticated advert: it picks whom to try, and
/// never proves who answers.
struct DiscoveredPeer: Identifiable, Equatable {
    let serviceName: String
    let deviceIDHint: String?
    let deviceNameHint: String
    let platformHint: String?
    /// Additive TXT `type` hint (computer/phone/tablet/...). Descriptive only, never identity.
    let deviceTypeHint: String?
    let protocolVersionHint: Int?
    var host: String?
    var port: Int?

    var id: String { serviceName }
}

/// Reads the TXT record of a `_bridgey._tcp` advert. Each value is bounded and checked; a value that fails its check
/// is simply absent.
enum DiscoveryTXTRecord {
    static func parse(serviceName: String, attributes: [String: Data]) -> DiscoveredPeer {
        let name = text(attributes["name"], limit: 64).flatMap { $0.isEmpty ? nil : $0 } ?? String(serviceName.prefix(64))
        return DiscoveredPeer(
            serviceName: serviceName,
            deviceIDHint: text(attributes["id"], limit: 36).flatMap { UUID(uuidString: $0) == nil ? nil : $0.lowercased() },
            deviceNameHint: name,
            platformHint: label(attributes["platform"]),
            deviceTypeHint: label(attributes["type"]),
            protocolVersionHint: text(attributes["version"], limit: 8).flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil },
            host: nil,
            port: nil
        )
    }

    /// UTF-8 text of 1...limit bytes.
    private static func text(_ data: Data?, limit: Int) -> String? {
        guard let data, !data.isEmpty, data.count <= limit else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// A short lowercase token: a letter, then up to 15 letters, digits or hyphens.
    private static func label(_ data: Data?) -> String? {
        text(data, limit: 16).flatMap { $0.range(of: "^[a-z][a-z0-9-]{0,15}$", options: .regularExpression) == nil ? nil : $0 }
    }
}
