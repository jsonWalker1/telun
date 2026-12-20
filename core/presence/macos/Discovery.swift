import Foundation

/// Advertises this Mac as a `_bridgey._tcp` service and browses for the others, with Bonjour.
@MainActor
final class BonjourDiscovery: NSObject, ObservableObject {
    static let serviceType = "_bridgey._tcp."
    static let defaultPort: Int32 = 42_458
    /// A service is re-resolved on request at most this often.
    private static let refreshInterval: TimeInterval = 2

    @Published private(set) var peers: [DiscoveredPeer] = []

    private let browser = NetServiceBrowser()
    private var publishedService: NetService?
    private var services: [String: NetService] = [:]
    private var refreshedAt: [String: Date] = [:]
    private var isRunning = false
    private let deviceID: String
    private var deviceName: String
    private let platform: String
    private let deviceType: String
    private lazy var ownServiceName = "Bridgey-\(deviceID.prefix(8))"

    var localDeviceID: String { deviceID }
    var localDeviceName: String { deviceName }

    /// The advert belongs to the LocalDevice: its deviceId is the identity hint peers match on.
    init(local: LocalDevice) {
        deviceID = local.deviceID
        deviceName = local.name
        platform = local.platform
        deviceType = local.deviceType
        super.init()
        browser.delegate = self
        start()
    }

    /// Renames the advert: stops, and starts again shortly after so the old name is withdrawn first.
    func updateDeviceName(_ value: String) {
        let name = String(value.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
        guard !name.isEmpty, name != deviceName else { return }
        let wasRunning = isRunning
        if wasRunning { stop() }
        deviceName = name
        if wasRunning { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.start() } }
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        publish()
        browser.searchForServices(ofType: Self.serviceType, inDomain: "local.")
        BridgeyLog.discovery("browsing started")
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        browser.stop()
        publishedService?.stop()
        publishedService = nil
        services.removeAll()
        peers.removeAll()
        BridgeyLog.discovery("browsing stopped")
    }

    private func publish() {
        let service = NetService(domain: "local.", type: Self.serviceType, name: ownServiceName, port: Self.defaultPort)
        service.delegate = self
        service.setTXTRecord(NetService.data(fromTXTRecord: [
            "id": Data(deviceID.utf8),
            "name": Data(deviceName.prefix(64).utf8),
            "version": Data("1".utf8),
            "platform": Data(platform.utf8),
            "type": Data(deviceType.utf8), // additive hint; older peers ignore unknown keys
        ]))
        service.publish()
        publishedService = service
    }

    /// Resolves an already discovered service again. A resolved NetService keeps the host it had when it was found;
    /// when the peer comes back with a new mDNS hostname under the same service name (Android picks a new random
    /// hostname after a network change) the browser reports nothing, so a caller whose connect attempt failed asks
    /// for a fresh resolution. A no-op for a service that is not currently browsed, and at most once per service
    /// every `refreshInterval`.
    func refresh(serviceName: String) {
        guard let service = services[serviceName] else { return }
        if let last = refreshedAt[serviceName], Date().timeIntervalSince(last) < Self.refreshInterval { return }
        refreshedAt[serviceName] = Date()
        service.stop()
        service.resolve(withTimeout: 5)
        BridgeyLog.discovery("re-resolving service=\(serviceName)")
    }

    private func accept(_ service: NetService) {
        guard service.name != ownServiceName else { return }
        let attributes = service.txtRecordData().map(NetService.dictionary(fromTXTRecord:)) ?? [:]
        var peer = DiscoveryTXTRecord.parse(serviceName: service.name, attributes: attributes)
        // Our own advert after an mDNS rename ("Bridgey-xxxx (2)") is recognised by deviceId.
        guard peer.deviceIDHint != deviceID.lowercased() else { return }
        peer.host = service.hostName
        peer.port = service.port > 0 ? service.port : nil
        peers = (peers.filter { $0.id != peer.id } + [peer])
            .sorted { $0.deviceNameHint.localizedCaseInsensitiveCompare($1.deviceNameHint) == .orderedAscending }
        BridgeyLog.discovery("peer discovered service=\(service.name)")
    }
}

extension BonjourDiscovery: NetServiceBrowserDelegate {
    nonisolated func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        Task { @MainActor in
            guard service.name != ownServiceName else { return }
            services[service.name] = service
            service.delegate = self
            service.resolve(withTimeout: 5)
        }
    }

    nonisolated func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        Task { @MainActor in
            services.removeValue(forKey: service.name)
            refreshedAt.removeValue(forKey: service.name)
            peers.removeAll { $0.serviceName == service.name }
            BridgeyLog.discovery("peer lost service=\(service.name)")
        }
    }

    nonisolated func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        BridgeyLog.discovery("browse failed")
    }
}

extension BonjourDiscovery: NetServiceDelegate {
    nonisolated func netServiceDidResolveAddress(_ sender: NetService) {
        Task { @MainActor in accept(sender) }
    }

    nonisolated func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        BridgeyLog.discovery("resolve failed service=\(sender.name)")
    }

    nonisolated func netServiceDidPublish(_ sender: NetService) {
        BridgeyLog.discovery("service published name=\(sender.name)")
    }
}

enum BridgeyLog {
    /// Discovery service names are untrusted hints; no payload or secret is logged.
    static func discovery(_ message: String) {
        NSLog("DISCOVERY %@", message)
    }
}
