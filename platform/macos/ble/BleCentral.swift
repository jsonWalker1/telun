import AppKit
import CoreBluetooth
import Foundation

/// What BleCentral may read from the rest of the app. Every closure is called on the BLE queue and
/// must be safe there (PairingCoordinator hops to the main thread; the main thread never waits for
/// the BLE queue, so this cannot deadlock).
struct BleCentralContext {
    let identity: BleIdentity
    /// The pinned identity key of a trusted ANDROID device, nil otherwise.
    let trustedKey: (String) -> String?
    /// Trusted Android deviceIDs (the phones that should have a link).
    let trustedAndroidIDs: () -> Set<String>
    /// Diagnostics, category "ble" (delivered to the main thread in order by the caller).
    let record: (_ event: String, _ outcome: String, _ peer: String?, _ session: String?, _ durationMs: Int64?, _ data: [String: Any?]) -> Void
    /// P5: kinds this Mac accepts from a phone over a link (the BLE table of PeerDelivery).
    var acceptedMessageKinds: Set<String> = []
    /// P5: an accepted application message from an authenticated phone (called on the BLE queue).
    var onMessage: (_ deviceID: String, _ kind: String, _ plaintext: Data, _ session: String) -> Void = { _, _, _, _ in }
    /// P5: a phone's link became ready (true) or ended (false) (called on the BLE queue).
    var onLinkChanged: (_ deviceID: String, _ up: Bool) -> Void = { _, _ in }
}

/// BLE TRANSPORT (Phase B1, off by default): the Mac as BLE central. Finds trusted phones advertising
/// the Telun BLE service, authenticates each link (BleTransport.swift) and keeps at most one link
/// per trusted deviceID, with reconnect (BleLinkAcquisition), Bluetooth and sleep/wake lifecycle.
///
/// It never touches sessions, pairing, features or routing: TCP behaves exactly the same whether this
/// runs or not, and nothing routes production traffic to it yet (B1). The only application messages
/// are the link ping (liveness every 5 s) and the explicit link test.
///
/// Threading: everything runs on `queue` (also the CoreBluetooth delegate queue). Invariant: the
/// main thread never waits for `queue` (every public method is async) - the context closures wait
/// for the main thread. Diagnostics never
/// carry a Bluetooth identifier, address or payload: `session` is the first 8 characters of the link
/// id, `peer` the trusted deviceID.
final class BleCentral: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private final class Link {
        let peripheral: CBPeripheral
        let generation: Int
        let openedAt = Date()
        var rx: CBCharacteristic?
        var writes: [Data] = []
        var queueFullReported = false
        var decoder = BleFrameDecoder()
        var handshake: BleInitiatorHandshake?
        var linkID: String?
        var cipher: BleLinkCipher?
        var deviceID: String?
        var readyAt: Date?
        var lastReceived = Date()
        var nextPing: UInt64 = 0
        var pings: [UInt64: Date] = [:]
        var unknownReported = false
        /// Liveness pings of the current stats window (bounded: one window is 12 pings).
        var statsSent = 0
        /// Write-path observability (BleWriteDiagnostics.swift).
        var writeStats = BleWriteStats()
        var statsRtts: [Int] = []
        var statsTicks = 0
        var session: String? { linkID.map { String($0.prefix(8)) } }

        init(peripheral: CBPeripheral, generation: Int) {
            self.peripheral = peripheral
            self.generation = generation
        }
    }

    static let pingInterval: TimeInterval = 5
    /// Three missed pongs.
    static let silenceLimit: TimeInterval = 15
    /// Bounded outgoing chunks per link (~64 KB): a frame is queued whole or refused.
    static let maxQueuedChunks = 128
    /// A peripheral that is not a trusted phone (we refused it) is not tried again for this long.
    static let untrustedPeripheralPause: TimeInterval = 600
    /// A phone that closed the connection during the handshake (it may not trust this Mac - or a
    /// transient: its auth timeout, its app paused) is retried after this pause.
    static let closedDuringAuthPause: TimeInterval = 60

    private let context: BleCentralContext
    private let queue = DispatchQueue(label: "dev.telun.ble")
    private var central: CBCentralManager?
    private let book = BleLinkBook<CBPeripheral>()
    private var attempt: Link?
    private var links: [String: Link] = [:]
    /// Peripherals (by CoreBluetooth identifier, never recorded) not to try again until the date.
    private var refused: [UUID: Date] = [:]
    private var heartbeat: DispatchSourceTimer?
    private var observers: [NSObjectProtocol] = []
    private var running = false
    /// Explicit link tests, keyed by deviceID + ping number (ping numbers are per link).
    private var tests: [String: Date] = [:]
    private var testResults: [String: Int] = [:]
    /// Bluetooth state changes while the Mac sleeps (dark wakes toggle it every ~10 s: measured 288
    /// in 1 h 46 min): counted, written as one summary at wake.
    private var sleepToggles = 0
    /// P2 read-only snapshot (any thread): published from `queue` whenever links or the radio change.
    private let statusLock = NSLock()
    private var status: (running: Bool, bluetoothOn: Bool?, links: [String: BleLinkStatus]) = (false, nil, [:])

    /// What the BLE side knows now, for PeerReachability. Never blocks on `queue`.
    func statusSnapshot() -> (running: Bool, bluetoothOn: Bool?, links: [String: BleLinkStatus]) {
        statusLock.lock()
        defer { statusLock.unlock() }
        return status
    }

    /// P5: hands one application message to the authenticated link of `deviceID` (async, on the BLE
    /// queue). False when that phone has no link now or the message is too large - never another phone.
    /// PROD-57: devices whose link is muted (Disconnected): only the control kinds go over it. Any thread.
    private let muteLock = NSLock()
    private var mutedDeviceIDs: Set<String> = []

    func setMuted(_ deviceIDs: Set<String>) { muteLock.lock(); mutedDeviceIDs = deviceIDs; muteLock.unlock() }

    func sendMessage(to deviceID: String, kind: String, plaintext: Data) -> Bool {
        muteLock.lock(); let muted = mutedDeviceIDs.contains(deviceID); muteLock.unlock()
        guard !muted || ConnectionModeSync.linkControlKinds.contains(kind) else { return false }
        guard statusSnapshot().links[deviceID] != nil, let message = BleWire.appMessage(kind: kind, plaintext: plaintext) else { return false }
        queue.async { [self] in
            guard let link = links[deviceID], link.readyAt != nil, let cipher = link.cipher else {
                record("message_not_sent", "no_link", peer: deviceID, data: ["kind": kind])
                return
            }
            guard let frame = cipher.seal(message), enqueue(link, frame) else {
                record("message_not_sent", "queue_full", peer: deviceID, session: link.session, data: ["kind": kind])
                return close(link, reason: "queue_full") // a sealed frame used up a sequence number
            }
        }
        return true
    }

    private func publishStatus() {
        let snapshot: [String: BleLinkStatus] = links.reduce(into: [:]) { result, item in
            guard let readyAt = item.value.readyAt, let session = item.value.session else { return }
            result[item.key] = BleLinkStatus(session: session, authenticatedAt: readyAt, lastReceivedAt: item.value.lastReceived)
        }
        let radio: Bool?
        switch central?.state {
        case .poweredOn: radio = true
        case nil, .unknown, .resetting: radio = nil
        default: radio = false // off, unauthorized, unsupported
        }
        statusLock.lock()
        status = (running, radio, snapshot)
        statusLock.unlock()
    }

    private lazy var acquisition: BleLinkAcquisition = {
        let acquisition = BleLinkAcquisition(schedule: { [queue] delay, work in
            let item = DispatchWorkItem(block: work)
            queue.asyncAfter(deadline: .now() + delay, execute: item)
            return { item.cancel() }
        })
        acquisition.needsLink = { [weak self] in
            guard let self else { return false }
            return !self.context.trustedAndroidIDs().subtracting(self.links.keys).isEmpty
        }
        acquisition.onAttempt = { [weak self] in self?.startAttempt($0) }
        acquisition.onAbort = { [weak self] in self?.abortAttempt($0) }
        acquisition.onEvent = { [weak self] event, data in self?.record(event, data: data) }
        return acquisition
    }()

    init(context: BleCentralContext) {
        self.context = context
        super.init()
    }

    private func record(_ event: String, _ outcome: String = "ok", peer: String? = nil, session: String? = nil,
                        durationMs: Int64? = nil, data: [String: Any?] = [:]) {
        context.record(event, outcome, peer, session, durationMs, data)
    }

    // MARK: - Public API (any thread; never blocks)

    func start() {
        queue.async { [self] in
            guard !running else { return }
            running = true
            record("started")
            if central == nil { central = CBCentralManager(delegate: self, queue: queue) }
            let center = NSWorkspace.shared.notificationCenter
            observers = [
                center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) { [weak self] _ in
                    self?.queue.async { self?.systemWillSleep() }
                },
                center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { [weak self] _ in
                    self?.queue.async { self?.systemDidWake() }
                },
            ]
            startHeartbeat()
            acquisition.start()
            if central?.state == .poweredOn { acquisition.bluetoothAvailable(true) }
            publishStatus()
        }
    }

    /// Ends everything BLE; TCP is not affected.
    func stop() {
        queue.async { [self] in
            guard running else { return }
            running = false
            observers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
            observers = []
            heartbeat?.cancel()
            heartbeat = nil
            acquisition.stop()
            dropEverything(reason: "stopped")
            publishStatus()
            record("stopped")
        }
    }

    /// The device was forgotten (unpaired): its link ends now.
    func closeDevice(_ deviceID: String) {
        queue.async { [self] in
            if let link = links[deviceID] { close(link, reason: "forgotten") }
            refused.removeAll() // trust changed: an identifier set aside may now be accepted
            acquisition.peersChanged()
        }
    }

    /// Audit C-13: a phone's TCP session ended or this Mac's network changed: a missing link is looked for now (BleLinkLifecycle.lookNow).
    func lookNow(reason: String) {
        queue.async { [self] in acquisition.lookNow(reason: reason) }
    }

    /// Trust changed (a phone paired): look for its link.
    func peersChanged() {
        queue.async { [self] in
            refused.removeAll() // trust changed: a phone refused before may trust this Mac now
            acquisition.peersChanged()
        }
    }

    /// The explicit test path: one ping per link; `completion` (main thread) gets each linked phone's
    /// round trip in ms, or nil when no pong arrived within 3 s. An empty result means no link.
    func testLinks(completion: @escaping ([(deviceID: String, rttMs: Int?)]) -> Void) {
        queue.async { [self] in
            var sent: [String] = []
            for (deviceID, link) in links where link.readyAt != nil {
                let n = link.nextPing
                if sendPing(link) {
                    tests["\(deviceID)#\(n)"] = Date()
                    sent.append(deviceID)
                }
            }
            queue.asyncAfter(deadline: .now() + 3) { [self] in
                let results = sent.sorted().map { (deviceID: $0, rttMs: testResults.removeValue(forKey: $0)) }
                tests = tests.filter { Date().timeIntervalSince($0.value) < 3 }
                for result in results {
                    record("link_test", result.rttMs == nil ? "timeout" : "ok", peer: result.deviceID,
                           durationMs: result.rttMs.map(Int64.init))
                }
                if results.isEmpty { record("link_test", "no_link") }
                DispatchQueue.main.async { completion(results) }
            }
        }
    }

    // MARK: - Lifecycle

    private func systemWillSleep() {
        guard running else { return }
        acquisition.systemWillSleep()
        dropEverything(reason: "system_sleep")
    }

    private func systemDidWake() {
        guard running else { return }
        if sleepToggles > 0 {
            record("bluetooth_during_sleep", data: ["changes": sleepToggles, "on": central?.state == .poweredOn])
            sleepToggles = 0
        }
        acquisition.systemDidWake()
    }

    /// Stop / sleep: scan stopped, every link and the attempt ended, every connection cancelled
    /// (those that cannot be cancelled now stay in the book for the next cleanup).
    private func dropEverything(reason: String) {
        guard let central else { return }
        central.stopScan()
        let lost = Array(links.values)
        links.removeAll()
        for link in lost { recordLinkLost(link, reason: reason) }
        attempt = nil
        if central.state == .poweredOn {
            book.takeAll().forEach { central.cancelPeripheralConnection($0) }
        } else {
            book.abandonAll()
        }
        publishStatus()
    }

    private func startHeartbeat() {
        guard heartbeat == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Self.pingInterval, repeating: Self.pingInterval)
        timer.setEventHandler { [weak self] in self?.checkLinks() }
        timer.resume()
        heartbeat = timer
    }

    private func checkLinks() {
        for link in Array(links.values) {
            let silence = Date().timeIntervalSince(link.lastReceived)
            if silence > Self.silenceLimit {
                record("link_silent", peer: link.deviceID, session: link.session, data: writeDiagnostics(link).merging(["silenceMs": Int(silence * 1000)]) { a, _ in a })
                close(link, reason: "silence")
            } else {
                sendPing(link)
                if link.writeStats.shouldReportBlocked(at: Date()) {
                    record("write_blocked", peer: link.deviceID, session: link.session, data: writeDiagnostics(link))
                }
                link.statsTicks += 1
                if link.statsTicks >= Self.statsEveryTicks { recordStats(link) }
            }
        }
    }

    /// Health of a link (input for a later Health Engine): pings sent, pongs back and their round
    /// trips over the last minute. One event per link per minute.
    static let statsEveryTicks = 12

    private func recordStats(_ link: Link) {
        let rtts = link.statsRtts.sorted()
        func pct(_ p: Double) -> Int? { rtts.isEmpty ? nil : rtts[min(rtts.count - 1, Int(Double(rtts.count) * p))] }
        let w = link.writeStats
        record("link_stats", peer: link.deviceID, session: link.session,
               data: ["pings": link.statsSent, "pongs": rtts.count, "rttP50Ms": pct(0.5), "rttP95Ms": pct(0.95), "rttMaxMs": rtts.last,
                      "appQueue": w.appQueueDepth, "maxAppQueue": w.maxAppQueueDepth, "handed": w.chunksHandedToCoreBluetooth,
                      "blockedEpisodes": w.blockedEpisodes, "readyCallbacks": w.readyCallbacks])
        link.statsSent = 0
        link.statsRtts = []
        link.statsTicks = 0
    }

    /// Snapshot of the write path + a diagnostic label (never used for any decision).
    private func writeDiagnostics(_ link: Link) -> [String: Any?] {
        let now = Date()
        let connected = link.peripheral.state == .connected
        let canSend = link.peripheral.canSendWriteWithoutResponse
        var data = link.writeStats.snapshot(at: now)
        data["peripheralConnected"] = connected
        data["canSendNow"] = canSend
        data["pingsOutstanding"] = link.pings.count
        data["diagnosis"] = BleWriteDiagnosis.classify(link.writeStats, peripheralConnected: connected, canSendNow: canSend,
                                                       maxAppQueue: Self.maxQueuedChunks, window: Self.silenceLimit, at: now).rawValue
        return data
    }

    // MARK: - Attempts (one at a time)

    private func startAttempt(_ generation: Int) {
        attempt = nil
        book.beginAttempt(generation: generation)
        cleanupThenScan(generation)
    }

    /// Before scanning: cancel every peripheral of earlier attempts and any system-level connection
    /// with our service that is neither this attempt's nor an established link. Powered on only -
    /// otherwise it runs when the radio comes back.
    private func cleanupThenScan(_ generation: Int) {
        guard let central, central.state == .poweredOn, acquisition.state == .attempting(generation: generation) else { return }
        let connected = central.retrieveConnectedPeripherals(withServices: [CBUUID(string: BleWire.serviceUUID)])
        let stale = book.takeStale() + book.systemConnected(connected.map { (id: $0.identifier, handle: $0) })
        stale.forEach { central.cancelPeripheralConnection($0) }
        if stale.isEmpty {
            scan(generation)
        } else {
            // Let the cancellations land before a new connect to the same phone (no concurrent links).
            record("attempt_cleanup", data: ["cancelled": stale.count])
            queue.asyncAfter(deadline: .now() + 1) { [weak self] in self?.scan(generation) }
        }
    }

    private func scan(_ generation: Int) {
        guard let central, central.state == .poweredOn, attempt == nil,
              acquisition.state == .attempting(generation: generation) else { return }
        central.scanForPeripherals(withServices: [CBUUID(string: BleWire.serviceUUID)], options: nil)
    }

    private func abortAttempt(_ generation: Int) {
        guard let central else { return }
        central.stopScan()
        let pending = book.endAttempt()
        if central.state == .poweredOn { pending.forEach { central.cancelPeripheralConnection($0) } }
        if let attempt, attempt.generation == generation {
            record("connection_closed", "attempt_timeout", session: attempt.session,
                   durationMs: Int64(Date().timeIntervalSince(attempt.openedAt) * 1000))
        }
        attempt = nil
    }

    /// The attempt failed: its peripheral is cancelled and the acquisition backs off.
    private func failAttempt(_ link: Link, reason: String, refuse: Bool = false) {
        guard attempt === link else { return }
        if refuse { remember(refused: link.peripheral.identifier, for: Self.untrustedPeripheralPause) }
        if reason == "not_trusted" || reason == "identity_mismatch" {
            record("peer_rejected", reason, session: link.session)
        } else {
            record("auth_failed", reason, session: link.session)
        }
        attempt = nil
        _ = book.forget(id: link.peripheral.identifier)
        central?.cancelPeripheralConnection(link.peripheral)
        acquisition.attemptFailed(generation: link.generation, reason: reason)
    }

    private func remember(refused id: UUID, for pause: TimeInterval) {
        let now = Date()
        refused = refused.filter { $0.value > now }
        if refused.count >= 32, let oldest = refused.min(by: { $0.value < $1.value })?.key { refused[oldest] = nil }
        refused[id] = now.addingTimeInterval(pause)
    }

    // MARK: - CBCentralManagerDelegate

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central === self.central else { return }
        let on = central.state == .poweredOn
        if acquisition.state == .suspended {
            sleepToggles += 1
        } else {
            record("bluetooth", on ? "on" : "unavailable", data: ["state": central.state.rawValue, "authorization": CBManager.authorization.rawValue])
        }
        if !on {
            // Radio gone: every link of the old radio session is invalid. The peripherals stay in the
            // book (they cannot be cancelled while powered off) and are cancelled before the next attempt.
            let lost = Array(links.values)
            links.removeAll()
            for link in lost { recordLinkLost(link, reason: "bluetooth_off") }
            attempt = nil
            book.abandonAll()
        }
        var attemptWaitingForRadio = false
        if case .attempting = acquisition.state { attemptWaitingForRadio = true }
        acquisition.bluetoothAvailable(on)
        // An attempt that started while the radio was not ready runs its cleanup now.
        if on, attemptWaitingForRadio, case let .attempting(generation) = acquisition.state { cleanupThenScan(generation) }
        publishStatus()
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard central === self.central, attempt == nil, case let .attempting(generation) = acquisition.state else { return }
        let id = peripheral.identifier
        if let until = refused[id], until > Date() { return }
        guard !book.isEstablished(id), book.adopt(id: id, handle: peripheral, generation: generation) else { return }
        central.stopScan()
        let link = Link(peripheral: peripheral, generation: generation)
        attempt = link
        peripheral.delegate = self
        record("connecting", data: ["rssi": RSSI.intValue])
        central.connect(peripheral, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard central === self.central else { central.cancelPeripheralConnection(peripheral); return }
        guard book.connectDecision(id: peripheral.identifier) == .proceed, attempt?.peripheral === peripheral else {
            // A connection completed for an older attempt (e.g. a connect issued before sleep): never
            // used and never left open - an open stale link blocks every new connect to the phone.
            record("stale_connection_cancelled")
            central.cancelPeripheralConnection(peripheral)
            return
        }
        peripheral.discoverServices([CBUUID(string: BleWire.serviceUUID)])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard central === self.central, book.forget(id: peripheral.identifier) == .attempt,
              let link = attempt, link.peripheral === peripheral else { return }
        attempt = nil
        record("connection_closed", "connect_failed", data: ["error": (error as NSError?)?.code ?? 0])
        acquisition.attemptFailed(generation: link.generation, reason: "connect_failed")
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard central === self.central else { return }
        switch book.forget(id: peripheral.identifier) {
        case .attempt:
            guard let link = attempt, link.peripheral === peripheral else { return }
            attempt = nil
            // Closed by the phone during the handshake: most likely it does not trust this Mac.
            let refusedByPeer = link.handshake != nil && link.cipher == nil
            if refusedByPeer { remember(refused: peripheral.identifier, for: Self.closedDuringAuthPause) }
            record("connection_closed", refusedByPeer ? "closed_during_auth" : "disconnected", session: link.session,
                   durationMs: Int64(Date().timeIntervalSince(link.openedAt) * 1000),
                   data: ["error": (error as NSError?)?.code ?? 0])
            acquisition.attemptFailed(generation: link.generation, reason: refusedByPeer ? "closed_during_auth" : "disconnected")
        case .established:
            guard let link = links.values.first(where: { $0.peripheral === peripheral }) else { return }
            links[link.deviceID ?? ""] = nil
            refused.removeAll() // the lost phone may come back under an identifier set aside as "already linked"
            recordLinkLost(link, reason: "disconnected", error: (error as NSError?)?.code)
            publishStatus()
            acquisition.linkLost()
        case .unknown:
            return // an older peripheral we already cancelled: never touches a current link
        }
    }

    // MARK: - CBPeripheralDelegate

    private func link(for peripheral: CBPeripheral) -> Link? {
        if let attempt, attempt.peripheral === peripheral { return attempt }
        return links.values.first { $0.peripheral === peripheral }
    }

    /// The phone's GATT database changed ("Service Changed"). If Telun's service is among the
    /// invalidated ones, its characteristics are dead: end the link now instead of waiting for the
    /// silence limit (see `BleServiceChange`). Unrelated services changing leave the link alone.
    func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        guard let link = link(for: peripheral) else { return }
        let decision = BleServiceChange.decide(invalidatedServiceUUIDs: invalidatedServices.map(\.uuid.uuidString),
                                               isAttempt: attempt === link)
        record("services_changed", decision == .ignore ? "unrelated" : "telun_service", peer: link.deviceID,
               session: link.session, data: ["invalidated": invalidatedServices.count])
        switch decision {
        case .ignore: return
        case .closeLink: close(link, reason: BleServiceChange.reason)
        case .failAttempt: failAttempt(link, reason: BleServiceChange.reason)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let link = attempt, link.peripheral === peripheral else { return }
        guard let service = peripheral.services?.first(where: { $0.uuid == CBUUID(string: BleWire.serviceUUID) }) else {
            return failAttempt(link, reason: "service_missing")
        }
        peripheral.discoverCharacteristics([CBUUID(string: BleWire.rxUUID), CBUUID(string: BleWire.txUUID)], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard let link = attempt, link.peripheral === peripheral else { return }
        link.rx = service.characteristics?.first { $0.uuid == CBUUID(string: BleWire.rxUUID) }
        guard link.rx != nil, let tx = service.characteristics?.first(where: { $0.uuid == CBUUID(string: BleWire.txUUID) }) else {
            return failAttempt(link, reason: "service_missing")
        }
        peripheral.setNotifyValue(true, for: tx)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard let link = attempt, link.peripheral === peripheral, link.handshake == nil else { return }
        guard characteristic.isNotifying else { return failAttempt(link, reason: "notify_failed") }
        let handshake = BleInitiatorHandshake(local: context.identity, trustedKey: context.trustedKey)
        link.handshake = handshake
        link.linkID = handshake.linkID
        record("auth_started", session: link.session)
        guard let frame = BleWire.handshake(handshake.offer()), enqueue(link, frame) else {
            return failAttempt(link, reason: "queue_full")
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let value = characteristic.value, let link = link(for: peripheral) else { return }
        link.lastReceived = Date()
        link.writeStats.received(at: link.lastReceived)
        let frames: [Data]
        do {
            frames = try link.decoder.push(value)
        } catch {
            record("transport_error", "bad_frame_length", peer: link.deviceID, session: link.session)
            return protocolError(link)
        }
        for frame in frames {
            guard self.link(for: peripheral) === link else { return } // closed by an earlier frame
            onFrame(link, frame)
        }
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        guard let link = link(for: peripheral) else { return }
        link.writeStats.ready(at: Date())
        pump(link)
    }

    // MARK: - Frames

    private func onFrame(_ link: Link, _ frame: Data) {
        guard let cipher = link.cipher else {
            guard let handshake = link.handshake, frame.first == BleWire.typeHandshake,
                  let answer = try? JSONSerialization.jsonObject(with: frame.dropFirst()) as? [String: Any] else {
                return failAttempt(link, reason: "unexpected_frame")
            }
            do {
                let result = try handshake.onAnswer(answer)
                // Looking for another phone found one that already has a link (e.g. under a rotated
                // Bluetooth address): leave the working link alone.
                // Its identifier is set aside (until a link is lost) so the search does not keep
                // re-authenticating the same phone.
                if links[result.peerID] != nil { return failAttempt(link, reason: "already_linked", refuse: true) }
                guard let confirm = BleWire.handshake(result.confirm), enqueue(link, confirm) else {
                    return failAttempt(link, reason: "queue_full")
                }
                link.cipher = result.cipher
                link.deviceID = result.peerID
                link.decoder.maxFrame = BleWire.maxFrame
            } catch let error as BleHandshakeError {
                failAttempt(link, reason: error.reason, refuse: error.reason == "not_trusted" || error.reason == "identity_mismatch")
            } catch {
                failAttempt(link, reason: "bad_answer")
            }
            return
        }
        guard let message = cipher.open(frame) else {
            // Tampered, replayed, reordered or dropped: the stream cannot be trusted any more.
            record("transport_error", "bad_frame", peer: link.deviceID, session: link.session)
            return protocolError(link)
        }
        switch message["t"] as? String {
        case "ready" where link.readyAt == nil:
            ready(link)
        case "msg" where link.readyAt != nil:
            guard let deviceID = link.deviceID, let session = link.session,
                  let (kind, plaintext) = BleWire.parseAppMessage(message, accepted: context.acceptedMessageKinds) else {
                record("message_ignored", "not_accepted", peer: link.deviceID, session: link.session)
                return
            }
            context.onMessage(deviceID, kind, plaintext, session)
        case "pong" where link.readyAt != nil:
            guard let n = (message["n"] as? NSNumber)?.uint64Value, let sentAt = link.pings.removeValue(forKey: n) else { return }
            if link.statsRtts.count < 64 { link.statsRtts.append(Int(Date().timeIntervalSince(sentAt) * 1000)) }
            if let deviceID = link.deviceID, tests.removeValue(forKey: "\(deviceID)#\(n)") != nil {
                testResults[deviceID] = Int(Date().timeIntervalSince(sentAt) * 1000)
            }
            link.writeStats.pong(at: Date())
            publishStatus() // lastReceivedAt of the link
        default:
            if link.readyAt == nil { return failAttempt(link, reason: "unexpected_message") }
            if !link.unknownReported {
                // Forward compatible: an unknown message is ignored, reported once per link.
                link.unknownReported = true
                record("message_ignored", "unknown_type", peer: link.deviceID, session: link.session)
            }
        }
    }

    /// Key confirmation arrived: the link is usable and becomes the device's link.
    private func ready(_ link: Link) {
        guard attempt === link, let deviceID = link.deviceID else { return }
        link.readyAt = Date()
        attempt = nil
        book.promote(id: link.peripheral.identifier)
        if let old = links[deviceID], old !== link {
            record("link_replaced", peer: deviceID, session: old.session)
            _ = book.forget(id: old.peripheral.identifier)
            central?.cancelPeripheralConnection(old.peripheral)
        }
        let replaced = links[deviceID].flatMap { $0 !== link ? $0 : nil }
        links[deviceID] = link
        // The old link's "down" comes with the new link already published: it is a replacement.
        if let replaced { recordLinkLost(replaced, reason: "replaced") }
        publishStatus()
        context.onLinkChanged(deviceID, true)
        record("authenticated", peer: deviceID, session: link.session,
               durationMs: Int64(link.readyAt!.timeIntervalSince(link.openedAt) * 1000),
               data: ["links": links.count, "maxWrite": link.peripheral.maximumWriteValueLength(for: .withoutResponse)])
        acquisition.attemptSucceeded(generation: link.generation)
    }

    private func protocolError(_ link: Link) {
        if attempt === link { return failAttempt(link, reason: "protocol_error") }
        close(link, reason: "protocol_error")
    }

    /// Ends an established link and looks for it again.
    private func close(_ link: Link, reason: String) {
        guard let deviceID = link.deviceID, links[deviceID] === link else { return }
        links[deviceID] = nil
        refused.removeAll() // the lost phone may come back under an identifier set aside as "already linked"
        _ = book.forget(id: link.peripheral.identifier)
        central?.cancelPeripheralConnection(link.peripheral)
        recordLinkLost(link, reason: reason)
        acquisition.linkLost()
    }

    private func recordLinkLost(_ link: Link, reason: String, error: Int? = nil) {
        record("link_lost", reason, peer: link.deviceID, session: link.session,
               durationMs: link.readyAt.map { Int64(Date().timeIntervalSince($0) * 1000) },
               data: writeDiagnostics(link).merging(["error": error]) { a, _ in a })
        // Callers remove the link from `links` first; the status is published here, BEFORE the callback
        // (which hops to main and reads the published status), so "down" is never seen as still ready.
        publishStatus()
        if let deviceID = link.deviceID, link.readyAt != nil { context.onLinkChanged(deviceID, false) }
    }

    // MARK: - Outgoing (bounded, write without response)

    @discardableResult
    private func sendPing(_ link: Link) -> Bool {
        guard link.readyAt != nil, let cipher = link.cipher else { return false }
        let n = link.nextPing
        guard let frame = cipher.seal(["t": "ping", "n": NSNumber(value: n)]) else { return false }
        // The frame used up a sequence number: if it cannot be queued the stream would have a gap.
        guard enqueue(link, frame) else {
            close(link, reason: "queue_full")
            return false
        }
        link.nextPing += 1
        link.statsSent += 1
        if link.pings.count >= 8, let oldest = link.pings.keys.min() { link.pings[oldest] = nil }
        link.pings[n] = Date()
        return true
    }

    /// Queues a whole frame or nothing (a partial frame would corrupt the stream).
    private func enqueue(_ link: Link, _ frame: Data) -> Bool {
        let size = BleWire.chunkSize(maximumWrite: link.peripheral.maximumWriteValueLength(for: .withoutResponse))
        let needed = (frame.count + size - 1) / size
        guard link.writes.count + needed <= Self.maxQueuedChunks else {
            link.writeStats.refused()
            if !link.queueFullReported {
                link.queueFullReported = true // once per full episode, reset when the queue drains
                record("queue_full", peer: link.deviceID, session: link.session, data: ["maxChunks": Self.maxQueuedChunks])
            }
            return false
        }
        var offset = frame.startIndex
        while offset < frame.endIndex {
            let end = min(frame.endIndex, offset + size)
            link.writes.append(frame.subdata(in: offset..<end))
            offset = end
        }
        link.writeStats.queued(depth: link.writes.count)
        pump(link)
        return true
    }

    private func pump(_ link: Link) {
        guard let rx = link.rx else { return }
        while !link.writes.isEmpty && link.peripheral.canSendWriteWithoutResponse {
            link.peripheral.writeValue(link.writes.removeFirst(), for: rx, type: .withoutResponse)
            link.writeStats.handed(depth: link.writes.count, at: Date())
        }
        link.writeStats.pumpStopped(depth: link.writes.count, coreBluetoothRefused: !link.peripheral.canSendWriteWithoutResponse, at: Date())
        if link.writes.isEmpty { link.queueFullReported = false }
    }
}
