import Foundation

/// Advertises this Mac as a `_telun._tcp` service and browses for the others, with Bonjour.
@MainActor
final class BonjourDiscovery: NSObject, ObservableObject {
    static let serviceType = "_telun._tcp."
    static let defaultPort: Int32 = 42_458
    /// A service is re-resolved on request at most this often.
    private static let refreshInterval: TimeInterval = 2

    @Published private(set) var peers: [DiscoveredPeer] = []

    private let browser = NetServiceBrowser()
    private var publishedService: NetService?
    private var services: [String: NetService] = [:]
    private var refreshedAt: [String: Date] = [:]
    private var isRunning = false
    /// Audit C-12: failed browses / publishes in a row (the restart backoff); a found service or a publish resets it.
    private var browseFailures = 0
    private var publishFailures = 0
    /// Audit C-12: services whose failed resolve was already retried once.
    private var resolveRetried: Set<String> = []
    private let deviceID: String
    private var deviceName: String
    private let platform: String
    private let deviceType: String
    private lazy var ownServiceName = "Telun-\(deviceID.prefix(8))"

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
        TelunLog.discovery("browsing started")
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        browser.stop()
        publishedService?.stop()
        publishedService = nil
        services.removeAll()
        peers.removeAll()
        TelunLog.discovery("browsing stopped")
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
        TelunLog.discovery("re-resolving service=\(serviceName)")
    }

    private func accept(_ service: NetService) {
        // Audit C-11: only the instance browsed now, while running. A resolve that ends after its service was removed (or
        // replaced, or discovery stopped) would otherwise bring the peer back with its old host, and nothing would remove it.
        guard isRunning, services[service.name] === service, service.name != ownServiceName else { return }
        let attributes = service.txtRecordData().map(NetService.dictionary(fromTXTRecord:)) ?? [:]
        var peer = DiscoveryTXTRecord.parse(serviceName: service.name, attributes: attributes)
        // Our own advert after an mDNS rename ("Telun-xxxx (2)") is recognised by deviceId.
        guard peer.deviceIDHint != deviceID.lowercased() else { return }
        resolveRetried.remove(service.name) // resolved: a later failure (after a wake) gets its one retry again (QA RR8)
        peer.host = service.hostName
        peer.port = service.port > 0 ? service.port : nil
        peers = (peers.filter { $0.id != peer.id } + [peer])
            .sorted { $0.deviceNameHint.localizedCaseInsensitiveCompare($1.deviceNameHint) == .orderedAscending }
        TelunLog.discovery("peer discovered service=\(service.name)")
    }
}

extension BonjourDiscovery: NetServiceBrowserDelegate {
    nonisolated func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        Task { @MainActor in
            guard isRunning, service.name != ownServiceName else { return }
            browseFailures = 0
            services[service.name]?.stop()
            services[service.name] = service
            service.delegate = self
            service.resolve(withTimeout: 5)
        }
    }

    nonisolated func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        Task { @MainActor in
            services.removeValue(forKey: service.name)?.stop() // C-11: a resolve still running ends here
            refreshedAt.removeValue(forKey: service.name)
            resolveRetried.remove(service.name)
            peers.removeAll { $0.serviceName == service.name }
            TelunLog.discovery("peer lost service=\(service.name)")
        }
    }

    /// Audit C-12: a failed browse is started again after the reconnect backoff (it used to stay failed for the whole run:
    /// no presence, no dial from discovery).
    nonisolated func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let delay = reconnectDelay(attempt: browseFailures)
            browseFailures += 1
            TelunLog.discovery("browse failed, again in \(Int(delay)) s")
            browser.stop()
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.isRunning else { return }
                self.browser.searchForServices(ofType: Self.serviceType, inDomain: "local.")
            }
        }
    }
}

extension BonjourDiscovery: NetServiceDelegate {
    nonisolated func netServiceDidResolveAddress(_ sender: NetService) {
        Task { @MainActor in accept(sender) }
    }

    /// Audit C-12: a failed resolve (often right after a wake or a network change) is tried once more; the service used to
    /// stay browsed but never became a peer.
    nonisolated func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            TelunLog.discovery("resolve failed service=\(sender.name)")
            guard isRunning, services[sender.name] === sender, resolveRetried.insert(sender.name).inserted else { return }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard let self, self.isRunning, self.services[sender.name] === sender else { return }
                sender.resolve(withTimeout: 5)
            }
        }
    }

    nonisolated func netServiceDidPublish(_ sender: NetService) {
        Task { @MainActor in publishFailures = 0 }
        TelunLog.discovery("service published name=\(sender.name)")
    }

    /// Audit C-12: a failed publish is tried again after the backoff (without the advert the phone never finds this Mac).
    nonisolated func netService(_ sender: NetService, didNotPublish errorDict: [String: NSNumber]) {
        Task { @MainActor [weak self] in
            guard let self, isRunning, publishedService === sender else { return }
            let delay = reconnectDelay(attempt: publishFailures)
            publishFailures += 1
            TelunLog.discovery("publish failed, again in \(Int(delay)) s")
            sender.stop()
            publishedService = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.isRunning, self.publishedService == nil else { return }
                self.publish()
            }
        }
    }
}

enum TelunLog {
    /// Discovery service names are untrusted hints; no payload or secret is logged.
    static func discovery(_ message: String) {
        NSLog("DISCOVERY %@", message)
    }
}
