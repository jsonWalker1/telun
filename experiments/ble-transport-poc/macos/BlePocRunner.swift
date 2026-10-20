#if DEBUG
import AppKit
import CoreBluetooth
import Foundation
import Network

// BLE TRANSPORT POC (DEBUG builds only) - the Mac side: BLE central + POC TCP client (port 42459)
// and the test runner. It never touches the production session, pairing, discovery or reconnect;
// it gets read-only access to this Mac's identity signer, the trusted-key lookup and the phone's
// discovered addresses through BlePocContext. Results: ~/Library/Application Support/Bridgey/BlePoc/
// results-*.json; events: ~/Library/Application Support/Bridgey/DiagnosticsPoc (DiagnosticLog).
//
// Scenarios (explicit transport per message, no automatic routing except the documented C policy):
//   A  BLE only: connect + authenticate, ping latency, notification events, media actions with a
//      duplicate, throughput both ways.
//   B  BLE + TCP at once: latency per transport, the same notification operation over both
//      (deduplication), versions sent over different transports (stale / out-of-order handling),
//      the same media operation over both.
//   C:<seconds>  failover soak: one media action per second, TCP preferred while its link is alive,
//      BLE otherwise; a TCP timeout retries the SAME operation over BLE; TCP reconnects every 3 s.
//   K / S  keep a BLE link with auto-reconnect (BleReconnectController) / stop it.
//   L:<seconds>  lifecycle soak: a BLE ping every 5 s, timeline of when the link was usable.
//
// Mac sleep / wake (NSWorkspace will_sleep / did_wake): the reconnect controller is suspended and
// every scan / connection of the runner is cancelled; on wake it resumes with one attempt.

struct BlePocContext {
    let localID: String
    let sign: (Data) -> String?
    let trustedKey: (String) -> String?
    /// Trusted Android deviceIDs (from the trust store, independent of the LAN).
    let trustedAndroidIDs: () -> Set<String>
    /// Trusted Android peers currently discovered on the LAN: deviceID and advertised hosts (for TCP only).
    let androidPeers: () -> [(id: String, hosts: [String])]
}

private final class PocLink {
    let transport: String
    let decoder = PocFrameDecoder()
    var initiator: PocInitiator?
    var channel: PocChannel?
    var ready = false
    /// Phase A1: the reconnect attempt this BLE link belongs to (0 for TCP).
    var generation = 0
    var alive = true
    var lastReceived = Date()
    var connectedAt = Date()
    var sendRaw: (Data) -> Void = { _ in }
    var close: () -> Void = {}
    init(transport: String) { self.transport = transport }
}

final class BlePocRunner: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private let context: BlePocContext
    private let queue = DispatchQueue(label: "dev.bridgey.blepoc")
    private let diagnostics: BridgeyDiagnostics
    private let state = PocPeerState()
    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var rx: CBCharacteristic?
    private var writeQueue: [Data] = []
    private var ble: PocLink?
    private var tcp: PocLink?
    private var tcpConnection: NWConnection?
    private var peerID: String?
    private var inbox: [String: (at: Date, message: [String: Any], transport: String)] = [:]
    private var arrivals: [(op: String, transport: String, result: String, at: Date)] = []
    private var bulkBytes: [String: Int] = [:]
    private var bleTimes: [String: Date] = [:]
    /// Phase A1: keeps one BLE link (retries with the existing reconnectDelay backoff). All on `queue`.
    private lazy var reconnect: BleReconnectController = {
        let controller = BleReconnectController(schedule: { [queue] delay, work in
            let item = DispatchWorkItem(block: work)
            queue.asyncAfter(deadline: .now() + delay, execute: item)
            return { item.cancel() }
        })
        controller.onAttempt = { [weak self] generation in self?.startAttempt(generation) }
        controller.onAbort = { [weak self] generation in self?.abortAttempt(generation) }
        controller.onEvent = { [weak self] event, data in self?.record(event, "ble", data: data) }
        return controller
    }()
    private var bleGeneration = 0
    /// Every peripheral we asked to connect, until cancelled (see BlePocConnections.swift).
    private let book = BleConnectionBook<CBPeripheral>()
    private var resetPolicy = BleCentralResetPolicy()
    private var attemptDiscovered = false
    /// Test 7 (scenario U): connect and subscribe but never authenticate, to see the phone cut us off.
    private var unauthenticatedProbe = false
    private var probeSubscribedAt: Date?
    private var probeDisconnectedAt: Date?
    private var heartbeatTimer: DispatchSourceTimer?
    private(set) var running = false
    /// Keys are unique per run: state kept from an earlier run must not turn new values into "stale".
    private var runTag = ""
    private var sleepObservers: [NSObjectProtocol] = []

    init(context: BlePocContext) {
        self.context = context
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        diagnostics = BridgeyDiagnostics(limit: 50, log: DiagnosticLog(directory: support.appendingPathComponent("Bridgey/DiagnosticsPoc")))
        super.init()
        let center = NSWorkspace.shared.notificationCenter
        sleepObservers = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) { [weak self] _ in
                self?.queue.async { self?.systemWillSleep() }
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { [weak self] _ in
                self?.queue.async { self?.systemDidWake() }
            },
        ]
    }

    deinit { sleepObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver) }

    // MARK: - Entry point

    /// Runs the scenarios on a background thread; never blocks the caller.
    func run(_ spec: String) {
        guard !running else { return }
        running = true
        runTag = String(Int(Date().timeIntervalSince1970))
        Thread { [self] in
            var results: [String: Any] = ["spec": spec, "startedAt": ISO8601DateFormatter().string(from: Date())]
            queue.sync {
                record("run_started", spec)
                central = central ?? CBCentralManager(delegate: self, queue: queue)
                startHeartbeat()
            }
            for part in spec.split(separator: ",") {
                let item = part.split(separator: ":")
                switch item.first {
                case "A": results["A"] = scenarioA()
                case "B": results["B"] = scenarioB()
                case "C": results["C"] = scenarioC(seconds: item.count > 1 ? Int(item[1]) ?? 120 : 120)
                case "K": queue.sync { reconnect.start() } // keep a BLE link (auto-reconnect) until "S"
                case "S": queue.sync { stopBle() }
                case "L": results["L"] = scenarioL(seconds: item.count > 1 ? Int(item[1]) ?? 600 : 600)
                case "U": results["U"] = scenarioU()
                default: break
                }
            }
            results["finishedAt"] = ISO8601DateFormatter().string(from: Date())
            queue.sync {
                results["rejectedFrames"] = ["ble": ble?.channel?.rejected ?? 0, "tcp": tcp?.channel?.rejected ?? 0]
                record("run_finished", spec)
            }
            write(results)
            running = false
        }.start()
    }

    // MARK: - Scenarios

    private func scenarioA() -> [String: Any] {
        var out: [String: Any] = [:]
        let connectStart = Date()
        guard let link = connectBle(timeout: 40) else { return ["error": "ble_connect_failed", "phases": phaseTimes(since: connectStart)] }
        out["phases"] = phaseTimes(since: connectStart)
        out["maxWriteWithoutResponse"] = queue.sync { peripheral?.maximumWriteValueLength(for: .withoutResponse) ?? 0 }
        out["pingMs"] = pings(link, count: 30)
        out["notifications"] = notifications(via: "ble", key: "A-notif-\(runTag)", count: 20, control: link)
        out["media"] = mediaActions(link, key: "A-media-\(runTag)", count: 10, includeDuplicate: true)
        out["download"] = download(link, bytes: 32_768, chunk: 512)
        out["upload"] = upload(link, bytes: 16_384, chunk: 512)
        return out
    }

    private func scenarioB() -> [String: Any] {
        var out: [String: Any] = [:]
        guard let bleLink = queue.sync(execute: { ble?.ready == true ? ble : nil }) ?? connectBle(timeout: 40) else { return ["error": "ble_connect_failed"] }
        let tcpStart = Date()
        guard let tcpLink = connectTcp(timeout: 10) else { return ["error": "tcp_connect_failed"] }
        out["tcpConnectMs"] = ms(since: tcpStart)
        out["pingMs"] = ["ble": pings(bleLink, count: 20), "tcp": pings(tcpLink, count: 20)]
        // The same operation over both transports: applied once, the second copy is a duplicate.
        out["notificationsBoth"] = notifications(via: "both", key: "B-both-\(runTag)", count: 20, control: tcpLink, expectedArrivals: 40)
        // Versions alternate between transports: an older version arriving later must be stale.
        var stale = 0, applied = 0
        let before = queue.sync { arrivals.count }
        for i in 0..<10 {
            _ = request(tcpLink, ["k": "emit.notif", "via": "ble", "count": 1, "key": "B-order-\(runTag)", "ver": 2 * i + 1], expect: nil)
            _ = request(tcpLink, ["k": "emit.notif", "via": "tcp", "count": 1, "key": "B-order-\(runTag)", "ver": 2 * i + 2], expect: nil)
        }
        _ = waitUntil(10) { self.arrivals.count - before >= 20 }
        queue.sync {
            for item in arrivals[before...] { if item.result == "stale" { stale += 1 } else if item.result == "applied" { applied += 1 } }
        }
        out["outOfOrder"] = ["sent": 20, "applied": applied, "stale": stale, "finalVersion": state.version("B-order-\(runTag)") ?? -1]
        // The same media operation over both transports.
        let op = UUID().uuidString
        let viaTcp = request(tcpLink, ["k": "media.action", "op": op, "key": "B-media-\(runTag)", "ver": 1_000], expect: "media.result")
        let viaBle = request(bleLink, ["k": "media.action", "op": op, "key": "B-media-\(runTag)", "ver": 1_000], expect: "media.result")
        out["mediaSameOpBoth"] = ["tcp": viaTcp?["result"] ?? "timeout", "ble": viaBle?["result"] ?? "timeout"]
        return out
    }

    private func scenarioC(seconds: Int) -> [String: Any] {
        guard let bleLink = queue.sync(execute: { ble?.ready == true ? ble : nil }) ?? connectBle(timeout: 40) else { return ["error": "ble_connect_failed"] }
        _ = connectTcp(timeout: 10)
        var ops: [[String: Any]] = []
        var lastTcpAttempt = Date()
        let start = Date()
        var version: Int64 = 10_000
        while Date().timeIntervalSince(start) < Double(seconds) {
            let tick = Date()
            if queue.sync(execute: { tcp?.ready != true }), Date().timeIntervalSince(lastTcpAttempt) >= 3 {
                lastTcpAttempt = Date()
                DispatchQueue.global().async { _ = self.connectTcp(timeout: 3) }
            }
            version += 1
            let op = UUID().uuidString
            let tcpLink = queue.sync { tcp?.ready == true && tcp?.alive == true ? tcp : nil }
            var entry: [String: Any] = ["t": round(Date().timeIntervalSince(start) * 10) / 10, "ver": version]
            var response: [String: Any]?
            var carriedBy = "none"
            if let tcpLink {
                let sent = Date()
                response = request(tcpLink, ["k": "media.action", "op": op, "key": "C-media-\(runTag)", "ver": version], expect: "media.result", timeout: 2.5)
                if response != nil { carriedBy = "tcp"; entry["latencyMs"] = ms(since: sent) }
                else { entry["tcpTimeout"] = true }
            }
            if response == nil, bleLink.alive {
                let sent = Date()
                response = request(bleLink, ["k": "media.action", "op": op, "key": "C-media-\(runTag)", "ver": version], expect: "media.result", timeout: 2.5)
                if response != nil { carriedBy = "ble"; entry["latencyMs"] = ms(since: sent) }
                if tcpLink != nil { entry["retriedOnBle"] = true }
            }
            entry["transport"] = carriedBy
            entry["result"] = response?["result"] ?? "failed"
            entry["phoneVersion"] = response?["ver"] ?? -1
            ops.append(entry)
            let elapsed = Date().timeIntervalSince(tick)
            if elapsed < 1 { Thread.sleep(forTimeInterval: 1 - elapsed) }
        }
        let carried = Dictionary(grouping: ops, by: { $0["transport"] as? String ?? "none" }).mapValues(\.count)
        let results = Dictionary(grouping: ops, by: { $0["result"] as? String ?? "failed" }).mapValues(\.count)
        return ["seconds": seconds, "operations": ops.count, "carriedBy": carried, "results": results, "ops": ops]
    }

    // MARK: - Measurements

    private func pings(_ link: PocLink, count: Int) -> [String: Any] {
        var samples: [Int] = []
        for _ in 0..<count {
            let start = Date()
            if request(link, ["k": "ping", "ts": now()], expect: "pong", timeout: 3) != nil { samples.append(ms(since: start)) }
        }
        let sorted = samples.sorted()
        func pct(_ p: Double) -> Int { sorted.isEmpty ? -1 : sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))] }
        return ["sent": count, "ok": samples.count, "p50": pct(0.5), "p95": pct(0.95), "max": sorted.last ?? -1, "min": sorted.first ?? -1]
    }

    private func notifications(via: String, key: String, count: Int, control: PocLink, expectedArrivals: Int? = nil) -> [String: Any] {
        let before = queue.sync { arrivals.count }
        let start = Date()
        _ = request(control, ["k": "emit.notif", "via": via, "count": count, "key": key, "ver": 1], expect: nil)
        let expected = expectedArrivals ?? count
        let complete = waitUntil(20) { self.arrivals.count - before >= expected }
        return queue.sync {
            let items = arrivals[before...]
            let grouped = Dictionary(grouping: items, by: \.result).mapValues(\.count)
            let firstByTransport = Dictionary(grouping: Dictionary(grouping: items, by: \.op).values.compactMap { $0.min(by: { $0.at < $1.at })?.transport }, by: { $0 }).mapValues(\.count)
            return ["requested": count, "via": via, "arrivals": items.count, "complete": complete, "results": grouped,
                    "firstArrivalByTransport": firstByTransport, "allArrivedMs": ms(since: start), "finalVersion": state.version(key) ?? -1]
        }
    }

    private func mediaActions(_ link: PocLink, key: String, count: Int, includeDuplicate: Bool) -> [String: Any] {
        var results: [String: Int] = [:]
        var latencies: [Int] = []
        var lastOp = ""
        var lastVersion: Any = -1
        for i in 1...count {
            lastOp = UUID().uuidString
            let start = Date()
            let r = request(link, ["k": "media.action", "op": lastOp, "key": key, "ver": 100 + i], expect: "media.result")
            if r != nil { latencies.append(ms(since: start)) }
            results[r?["result"] as? String ?? "timeout", default: 0] += 1
            lastVersion = r?["ver"] ?? -1
        }
        var out: [String: Any] = ["results": results, "latencyMs": latencies, "phoneVersion": lastVersion]
        if includeDuplicate {
            out["resentSameOp"] = request(link, ["k": "media.action", "op": lastOp, "key": key, "ver": 100 + count], expect: "media.result")?["result"] ?? "timeout"
        }
        return out
    }

    private func download(_ link: PocLink, bytes: Int, chunk: Int) -> [String: Any] {
        let op = UUID().uuidString
        let start = Date()
        queue.sync { bulkBytes[op] = 0 }
        guard let done = request(link, ["k": "bulk.request", "op": op, "bytes": bytes, "chunk": chunk], expect: "bulk.done", timeout: 120) else {
            return ["error": "timeout", "received": queue.sync { bulkBytes[op] ?? 0 }]
        }
        let elapsed = max(1, ms(since: start))
        let received = queue.sync { bulkBytes[op] ?? 0 }
        return ["bytes": received, "phoneSent": done["bytes"] ?? -1, "ms": elapsed, "payloadBytesPerSecond": received * 1000 / elapsed]
    }

    private func upload(_ link: PocLink, bytes: Int, chunk: Int) -> [String: Any] {
        let op = UUID().uuidString
        let data = Data((0..<chunk).map { UInt8($0 % 251) }).base64EncodedString()
        let start = Date()
        var sent = 0
        while sent < bytes {
            send(link, ["k": "bulk.data", "op": op, "d": data])
            sent += chunk
        }
        guard let result = request(link, ["k": "bulk.end", "op": op], expect: "bulk.result", timeout: 120) else { return ["error": "timeout"] }
        let elapsed = max(1, ms(since: start))
        let received = result["bytes"] as? Int ?? 0
        return ["bytes": received, "ms": elapsed, "payloadBytesPerSecond": received * 1000 / elapsed]
    }

    // MARK: - Request / response

    private func send(_ link: PocLink, _ message: [String: Any]) {
        queue.async {
            guard let channel = link.channel, link.alive,
                  let json = try? JSONSerialization.data(withJSONObject: message), let frame = channel.seal(json) else { return }
            link.sendRaw(frame)
        }
    }

    /// Sends and waits for the reply with the same op (nil: timeout). `expect == nil` only sends.
    private func request(_ link: PocLink, _ message: [String: Any], expect: String?, timeout: TimeInterval = 5) -> [String: Any]? {
        var message = message
        let op = message["op"] as? String ?? UUID().uuidString
        message["op"] = op
        queue.sync { inbox[op] = nil }
        send(link, message)
        guard let expect else { return [:] }
        guard waitUntil(timeout, { self.inbox[op]?.message["k"] as? String == expect }) else { return nil }
        return queue.sync { inbox.removeValue(forKey: op)?.message }
    }

    /// Polls `condition` on the runner queue (the caller is never the queue itself).
    private func waitUntil(_ timeout: TimeInterval, _ condition: @escaping () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if queue.sync(execute: condition) { return true }
            Thread.sleep(forTimeInterval: 0.005)
        }
        return queue.sync(execute: condition)
    }

    // MARK: - Incoming

    private func onBytes(_ link: PocLink, _ data: Data) {
        link.lastReceived = Date()
        guard let frames = try? link.decoder.push(data) else {
            record("frame_rejected", link.transport, data: ["reason": "oversized"])
            close(link, reason: "oversized")
            return
        }
        frames.forEach { onFrame(link, $0) }
    }

    private func onFrame(_ link: PocLink, _ frame: Data) {
        guard let type = frame.first else { return }
        if type == PocWire.typeHandshake {
            guard let initiator = link.initiator,
                  let json = try? JSONSerialization.jsonObject(with: frame.dropFirst()) as? [String: Any] else { return }
            do {
                let (auth, channel) = try initiator.onHello(json)
                link.channel = channel
                link.sendRaw(PocWire.handshake(auth))
            } catch let error as PocHandshakeError {
                record("auth_failed", link.transport, data: ["reason": error.reason])
                close(link, reason: error.reason)
            } catch {}
            return
        }
        guard let channel = link.channel else { record("frame_rejected", link.transport, data: ["reason": "not_authenticated"]); return }
        guard let plain = channel.open(frame), let m = try? JSONSerialization.jsonObject(with: plain) as? [String: Any] else {
            record("frame_rejected", link.transport, data: ["reason": "replay_reorder_or_tamper"])
            return
        }
        let op = m["op"] as? String ?? ""
        switch m["k"] as? String {
        case "ready":
            link.ready = true
            if peerID == nil { peerID = channel.peerID }
            if link.transport == "ble", reconnect.connected(generation: link.generation) { _ = resetPolicy.record(.connected) }
            bleTimes["\(link.transport)_ready"] = Date()
            record("authenticated", link.transport, peer: channel.peerID, durationMs: Int64(Date().timeIntervalSince(link.connectedAt) * 1000))
        case "hb": break
        case "notif.event":
            let result = state.apply(op: op, key: m["key"] as? String, version: (m["ver"] as? NSNumber)?.int64Value)
            arrivals.append((op, link.transport, result, Date()))
            record("op", result, peer: channel.peerID, data: ["kind": "notification", "transport": link.transport,
                                                             "latencyMs": now() - ((m["ts"] as? NSNumber)?.int64Value ?? now())])
            if let frame = try? JSONSerialization.data(withJSONObject: ["k": "notif.ack", "op": op, "result": result, "ts": m["ts"] ?? 0]),
               let sealed = channel.seal(frame) { link.sendRaw(sealed) }
        case "bulk.data":
            if let d = m["d"] as? String { bulkBytes[op, default: 0] += Data(base64Encoded: d)?.count ?? 0 }
        default:
            inbox[op] = (Date(), m, link.transport)
        }
    }

    // MARK: - BLE (central)

    /// Starts (or keeps) the auto-reconnecting BLE link and waits until it is authenticated.
    private func connectBle(timeout: TimeInterval) -> PocLink? {
        queue.sync { if reconnect.state == .stopped { reconnect.start() } }
        guard waitUntil(timeout, { self.ble?.ready == true && self.ble?.alive == true }) else {
            queue.sync { record("ble_connect", "timeout", data: ["poweredOn": central.state == .poweredOn]) }
            return nil
        }
        return queue.sync { ble }
    }

    /// One attempt of the reconnect controller: a fresh scan / connect / subscribe / handshake.
    private func startAttempt(_ generation: Int) {
        bleGeneration = generation
        bleTimes = ["start": Date()]
        attemptDiscovered = false
        peripheral = nil
        ble = nil
        rx = nil
        writeQueue.removeAll()
        book.beginAttempt(generation: generation)
        cleanupThenScan()
    }

    /// Cleanup before scanning: every peripheral of earlier attempts (also ones dropped while
    /// Bluetooth was off) and any system-level connection to a peer with our service that is not
    /// ours now. Only while powered on - otherwise it runs when the radio comes back.
    private func cleanupThenScan() {
        guard central.state == .poweredOn, case .connecting(let generation) = reconnect.state else { return }
        let connected = central.retrieveConnectedPeripherals(withServices: [CBUUID(string: PocWire.serviceUUID)])
        if !connected.isEmpty { record("ble_already_connected", data: ["count": connected.count]) }
        let stale = book.takeStale() + book.systemConnected(connected.map { (id: $0.identifier, handle: $0) })
        stale.forEach { central.cancelPeripheralConnection($0) }
        if !stale.isEmpty {
            // Let the cancellations land before a new connect to the same phone (no concurrent links).
            record("attempt_cleanup", data: ["cancelled": stale.count])
            queue.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, self.bleGeneration == generation else { return }
                self.startScanIfPossible()
            }
        } else {
            startScanIfPossible()
        }
    }

    private func abortAttempt(_ generation: Int) {
        guard generation == bleGeneration else { return }
        central.stopScan()
        // The attempt's peripheral becomes stale; cancelled now if possible, else before the next attempt.
        book.beginAttempt(generation: -1)
        let stale = central.state == .poweredOn ? book.takeStale() : []
        stale.forEach { central.cancelPeripheralConnection($0) }
        record("attempt_cancelled", data: ["discovered": attemptDiscovered, "cancelled": stale.count])
        peripheral = nil
        ble = nil
        if resetPolicy.record(attemptDiscovered ? .stalledAfterDiscovery : .notDiscovered) { resetCentral() }
    }

    private func stopBle() {
        reconnect.stop()
        central.stopScan()
        book.beginAttempt(generation: -1)
        if central.state == .poweredOn { book.takeStale().forEach { central.cancelPeripheralConnection($0) } }
        peripheral = nil
        ble = nil
    }

    /// Mac sleep: the controller is suspended (its generation is stale now), then the scan stops and
    /// every connection is cancelled - not counted by the reset policy (an absent radio, not a stall).
    /// Peripherals that cannot be cancelled now (radio off) stay in the book for the next cleanup.
    private func systemWillSleep() {
        record("system_will_sleep", data: ["state": String(describing: reconnect.state)])
        guard reconnect.systemWillSleep(), let central else { return }
        central.stopScan()
        book.beginAttempt(generation: -1)
        let cancelled = central.state == .poweredOn ? book.takeStale() : []
        cancelled.forEach { central.cancelPeripheralConnection($0) }
        ble?.alive = false
        ble?.ready = false
        peripheral = nil
        ble = nil
        writeQueue.removeAll()
        record("sleep_cleanup", data: ["cancelled": cancelled.count, "retained": book.retainedCount])
    }

    private func systemDidWake() {
        record("system_did_wake", data: ["state": String(describing: reconnect.state)])
        reconnect.systemDidWake()
    }

    /// Last resort (BleCentralResetPolicy): a new CBCentralManager. The old one is cleaned up and
    /// detached first, so none of its late callbacks can reach the new one (delegate nil + identity
    /// checks). The reconnect controller keeps its backoff; the next attempt uses the new manager.
    private func resetCentral() {
        let old = central!
        old.stopScan()
        if old.state == .poweredOn {
            (book.endAttempt() + old.retrieveConnectedPeripherals(withServices: [CBUUID(string: PocWire.serviceUUID)]))
                .forEach { old.cancelPeripheralConnection($0) }
        }
        old.delegate = nil
        peripheral = nil
        ble = nil
        central = CBCentralManager(delegate: self, queue: queue)
        record("central_reset", data: ["resets": resetPolicy.resets, "threshold": resetPolicy.threshold])
    }

    /// Test 7: an unauthenticated client. Connects and subscribes, never sends the handshake, and
    /// measures when the phone disconnects it (expected: its 10 s authentication timeout).
    private func scenarioU() -> [String: Any] {
        queue.sync {
            stopBle()
            unauthenticatedProbe = true
            probeSubscribedAt = nil
            probeDisconnectedAt = nil
            reconnect.start()
        }
        defer { queue.sync { stopBle(); unauthenticatedProbe = false } }
        guard waitUntil(30, { self.probeSubscribedAt != nil }) else { return ["error": "not_subscribed"] }
        let cutOff = waitUntil(25, { self.probeDisconnectedAt != nil })
        return queue.sync {
            guard cutOff, let subscribed = probeSubscribedAt, let disconnected = probeDisconnectedAt else {
                return ["result": "still_connected_after_25s"]
            }
            return ["result": "disconnected_by_phone", "msAfterSubscribe": Int(disconnected.timeIntervalSince(subscribed) * 1000)]
        }
    }

    /// Lifecycle soak: a BLE ping every 5 s for `seconds`, with the link kept by the reconnect controller.
    /// For lock screen / Doze / sleep / out-of-range tests: shows when the link was usable.
    private func scenarioL(seconds: Int) -> [String: Any] {
        queue.sync { if reconnect.state == .stopped { reconnect.start() } }
        let start = Date()
        var samples: [[String: Any]] = []
        while Date().timeIntervalSince(start) < Double(seconds) {
            let tick = Date()
            var sample: [String: Any] = ["t": Int(tick.timeIntervalSince(start))]
            if let link = queue.sync(execute: { ble?.ready == true && ble?.alive == true ? ble : nil }) {
                let sent = Date()
                if request(link, ["k": "ping", "ts": now()], expect: "pong", timeout: 3) != nil {
                    sample["ok"] = true
                    sample["ms"] = ms(since: sent)
                } else {
                    sample["ok"] = false
                }
            } else {
                sample["ok"] = false
                sample["state"] = queue.sync { String(describing: reconnect.state) }
            }
            samples.append(sample)
            let elapsed = Date().timeIntervalSince(tick)
            if elapsed < 5 { Thread.sleep(forTimeInterval: 5 - elapsed) }
        }
        let ok = samples.filter { $0["ok"] as? Bool == true }.count
        return ["seconds": seconds, "samples": samples.count, "ok": ok, "timeline": samples]
    }

    private func phaseTimes(since start: Date) -> [String: Int] {
        queue.sync { bleTimes.compactMapValues { $0 >= start ? Int($0.timeIntervalSince(start) * 1000) : nil } }
    }

    private func startScanIfPossible() {
        guard central.state == .poweredOn, peripheral == nil, case .connecting = reconnect.state else { return }
        central.scanForPeripherals(withServices: [CBUUID(string: PocWire.serviceUUID)], options: nil)
        record("ble_scan")
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central === self.central else { return } // a replaced manager
        record("ble_state", String(describing: central.state.rawValue), data: ["authorization": CBManager.authorization.rawValue])
        if central.state != .poweredOn {
            // Radio gone: every link and pending write of the old radio session is invalid. The
            // peripherals stay in the book (they cannot be cancelled while powered off) and are
            // cancelled before the next attempt - dropping them here was the sleep/wake bug.
            ble?.alive = false
            ble?.ready = false
            peripheral = nil
            writeQueue.removeAll()
        }
        var attemptWaitingForRadio = false
        if case .connecting = reconnect.state { attemptWaitingForRadio = true }
        // Back on from waitingForBluetooth: the controller starts an attempt (cleanup + scan inside).
        reconnect.bluetoothAvailable(central.state == .poweredOn)
        // An attempt that started while the radio was not ready (e.g. a new manager) runs its cleanup now.
        if central.state == .poweredOn, attemptWaitingForRadio { cleanupThenScan() }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard central === self.central, self.peripheral == nil, case .connecting = reconnect.state,
              book.adopt(id: peripheral.identifier, handle: peripheral, generation: bleGeneration) else { return }
        attemptDiscovered = true
        bleTimes["discovered"] = Date()
        central.stopScan()
        self.peripheral = peripheral
        peripheral.delegate = self
        record("ble_discovered", data: ["rssi": RSSI.intValue])
        central.connect(peripheral, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard central === self.central else { central.cancelPeripheralConnection(peripheral); return }
        guard book.connectDecision(id: peripheral.identifier) == .proceed, peripheral === self.peripheral else {
            // A connection completed for an older attempt (e.g. a connect issued before sleep): never
            // used and never left open - an open stale link blocks every new connect to the phone.
            record("stale_did_connect")
            central.cancelPeripheralConnection(peripheral)
            return
        }
        bleTimes["connected"] = Date()
        peripheral.discoverServices([CBUUID(string: PocWire.serviceUUID)])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard central === self.central else { return }
        let wasCurrent = book.forget(id: peripheral.identifier)
        guard wasCurrent, peripheral === self.peripheral else { return }
        record("ble_connect", "failed", data: ["error": (error as NSError?)?.code ?? 0])
        self.peripheral = nil
        reconnect.failed(generation: bleGeneration, reason: "connect_failed")
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard central === self.central else { return }
        let wasCurrent = book.forget(id: peripheral.identifier)
        guard wasCurrent, peripheral === self.peripheral else { return } // an older peripheral: never touches the current link
        if unauthenticatedProbe, probeSubscribedAt != nil, probeDisconnectedAt == nil {
            probeDisconnectedAt = Date()
            record("probe_disconnected", "ble")
        }
        record("transport_disconnected", "ble", data: ["error": (error as NSError?)?.code ?? 0])
        ble?.alive = false
        ble?.ready = false
        self.peripheral = nil
        writeQueue.removeAll()
        reconnect.disconnected(generation: bleGeneration, reason: "disconnected")
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral === self.peripheral, let service = peripheral.services?.first(where: { $0.uuid == CBUUID(string: PocWire.serviceUUID) }) else { return }
        peripheral.discoverCharacteristics([CBUUID(string: PocWire.rxUUID), CBUUID(string: PocWire.txUUID)], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard peripheral === self.peripheral else { return }
        rx = service.characteristics?.first { $0.uuid == CBUUID(string: PocWire.rxUUID) }
        if let tx = service.characteristics?.first(where: { $0.uuid == CBUUID(string: PocWire.txUUID) }) {
            peripheral.setNotifyValue(true, for: tx)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === self.peripheral else { return }
        // After the first authentication only that same logical peer is accepted on reconnect.
        let candidates = peerID.map { [$0] } ?? context.trustedAndroidIDs()
        guard characteristic.isNotifying, !candidates.isEmpty else {
            record("ble_connect", "failed", data: ["reason": candidates.isEmpty ? "no_trusted_android_peer" : "notify_failed"])
            return
        }
        bleTimes["subscribed"] = Date()
        if unauthenticatedProbe {
            probeSubscribedAt = Date()
            record("probe_subscribed", "ble")
            return // never authenticate
        }
        let link = PocLink(transport: "ble")
        link.generation = bleGeneration
        link.connectedAt = Date()
        link.sendRaw = { [weak self] data in self?.enqueueWrite(data) }
        link.close = { [weak self] in if let p = self?.peripheral { self?.central.cancelPeripheralConnection(p) } }
        let initiator = PocInitiator(localID: context.localID, expectedPeerIDs: candidates, sign: context.sign,
                                     trustedKey: context.trustedKey, transport: "ble")
        link.initiator = initiator
        ble = link
        link.sendRaw(PocWire.handshake(initiator.hello()))
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === self.peripheral, let value = characteristic.value, let link = ble else { return }
        onBytes(link, value)
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) { pumpWrites() }

    private func enqueueWrite(_ frame: Data) {
        guard let peripheral else { return }
        let size = max(20, peripheral.maximumWriteValueLength(for: .withoutResponse))
        var offset = 0
        while offset < frame.count {
            writeQueue.append(frame.subdata(in: offset..<min(frame.count, offset + size)))
            offset += size
        }
        pumpWrites()
    }

    private func pumpWrites() {
        guard let peripheral, let rx else { return }
        while !writeQueue.isEmpty && peripheral.canSendWriteWithoutResponse {
            peripheral.writeValue(writeQueue.removeFirst(), for: rx, type: .withoutResponse)
        }
    }

    // MARK: - TCP (POC port 42459)

    private func connectTcp(timeout: TimeInterval) -> PocLink? {
        guard let target = queue.sync(execute: { () -> (String, String)? in
            let peers = context.androidPeers()
            guard let peer = peers.first(where: { $0.id == peerID }) ?? peers.first,
                  let host = peer.hosts.first(where: { !$0.contains(":") }) ?? peer.hosts.first else { return nil }
            return (peer.id, host)
        }) else {
            queue.sync { record("tcp_connect", "failed", data: ["reason": "no_address"]) }
            return nil
        }
        let link = PocLink(transport: "tcp")
        queue.sync {
            if peerID == nil { peerID = target.0 }
            tcp?.close()
            let connection = NWConnection(host: NWEndpoint.Host(target.1), port: NWEndpoint.Port(rawValue: PocWire.tcpPort)!, using: .tcp)
            tcpConnection = connection
            let initiator = PocInitiator(localID: context.localID, expectedPeerIDs: [target.0], sign: context.sign,
                                         trustedKey: context.trustedKey, transport: "tcp")
            link.initiator = initiator
            link.sendRaw = { data in connection.send(content: data, completion: .contentProcessed { _ in }) }
            link.close = { connection.cancel() }
            connection.stateUpdateHandler = { [weak self, weak link] state in
                guard let self, let link else { return }
                switch state {
                case .ready:
                    link.connectedAt = Date()
                    link.lastReceived = Date()
                    link.sendRaw(PocWire.handshake(initiator.hello()))
                    self.receive(connection, link)
                case .failed, .cancelled:
                    if link.alive { self.record("transport_disconnected", "tcp") }
                    link.alive = false
                    link.ready = false
                default: break
                }
            }
            tcp = link
            connection.start(queue: queue)
        }
        guard waitUntil(timeout, { link.ready }) else {
            queue.sync {
                record("tcp_connect", "timeout")
                link.alive = false
                link.close()
            }
            return nil
        }
        return link
    }

    private func receive(_ connection: NWConnection, _ link: PocLink) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, complete, error in
            guard let self else { return }
            if let data, !data.isEmpty { self.onBytes(link, data) }
            if complete || error != nil {
                link.alive = false
                link.ready = false
                connection.cancel()
                return
            }
            self.receive(connection, link)
        }
    }

    // MARK: - Liveness (POC only): heartbeat every 2 s, a link silent for 6 s is dead

    private func startHeartbeat() {
        guard heartbeatTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 2, repeating: 2)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            for link in [self.ble, self.tcp].compactMap({ $0 }) where link.ready && link.alive {
                if Date().timeIntervalSince(link.lastReceived) > 6 {
                    self.record("link_dead", link.transport, data: ["silenceMs": Int64(Date().timeIntervalSince(link.lastReceived) * 1000)])
                    self.close(link, reason: "silence")
                } else if let frame = try? JSONSerialization.data(withJSONObject: ["k": "hb", "ts": self.now()]),
                          let sealed = link.channel?.seal(frame) {
                    link.sendRaw(sealed)
                }
            }
        }
        timer.resume()
        heartbeatTimer = timer
    }

    private func close(_ link: PocLink, reason: String) {
        link.alive = false
        link.ready = false
        link.close()
    }

    // MARK: - Output

    private func record(_ event: String, _ outcome: String = "ok", peer: String? = nil, durationMs: Int64? = nil, data: [String: Any?] = [:]) {
        diagnostics.record(category: "poc", event: event, outcome: outcome, peer: peer, durationMs: durationMs, data: data)
    }

    private func write(_ results: [String: Any]) {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Bridgey/BlePoc", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = "results-\(Int(Date().timeIntervalSince1970)).json"
        if let data = try? JSONSerialization.data(withJSONObject: results, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: directory.appendingPathComponent(name))
        }
        NSLog("BLEPOC results written %@", name)
    }

    private func now() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
    private func ms(since date: Date) -> Int { Int(Date().timeIntervalSince(date) * 1000) }
}
#endif
