import Foundation

// BLE WRITE-PATH OBSERVABILITY (diagnostics only). Counters of one link's outgoing path, so a
// silent link can be told apart: is the APP queue filling, does the app stop writing, does
// CoreBluetooth stop accepting writes, or do writes flow while nothing comes back?
//
// What CoreBluetooth gives for write-without-response: no callback per write; only
// `canSendWriteWithoutResponse` (a Bool) and `peripheralIsReady(toSendWriteWithoutResponse:)` (room
// again). The number of writes waiting INSIDE CoreBluetooth is not available - it is never reported
// here as if it were known. Nothing here changes what is sent, when, or any timeout.

struct BleWriteStats: Equatable {
    /// Chunks waiting in the app's own queue (`Link.writes`), now and the most seen.
    private(set) var appQueueDepth = 0
    private(set) var maxAppQueueDepth = 0
    /// Chunks handed to CoreBluetooth (`writeValue`), and the last time one was.
    private(set) var chunksHandedToCoreBluetooth = 0
    private(set) var lastHandedAt: Date?
    /// Times the pump stopped with chunks left because CoreBluetooth refused more
    /// (`canSendWriteWithoutResponse == false`), and since when it is blocked now.
    private(set) var blockedEpisodes = 0
    private(set) var blockedSince: Date?
    /// `peripheralIsReady(toSendWriteWithoutResponse:)` callbacks, and the last one.
    private(set) var readyCallbacks = 0
    private(set) var lastReadyAt: Date?
    /// Frames refused whole because the app queue was full.
    private(set) var framesRefused = 0
    /// Last frame received from the phone, and pongs (time of the last one).
    private(set) var lastReceivedAt: Date?
    private(set) var lastPongAt: Date?
    /// One `write_blocked` event per blocked episode.
    private(set) var blockedReported = false

    mutating func queued(depth: Int) {
        appQueueDepth = depth
        maxAppQueueDepth = max(maxAppQueueDepth, depth)
    }

    mutating func refused() { framesRefused += 1 }

    mutating func handed(depth: Int, at now: Date) {
        chunksHandedToCoreBluetooth += 1
        lastHandedAt = now
        appQueueDepth = depth
    }

    /// The pump stopped: chunks left and CoreBluetooth refuses more, or the queue is empty.
    mutating func pumpStopped(depth: Int, coreBluetoothRefused: Bool, at now: Date) {
        appQueueDepth = depth
        if depth > 0 && coreBluetoothRefused {
            if blockedSince == nil {
                blockedSince = now
                blockedEpisodes += 1
                blockedReported = false
            }
        } else {
            blockedSince = nil
        }
    }

    mutating func ready(at now: Date) {
        readyCallbacks += 1
        lastReadyAt = now
    }

    mutating func received(at now: Date) { lastReceivedAt = now }

    mutating func pong(at now: Date) { lastPongAt = now }

    /// True once per blocked episode that has lasted `threshold`: record `write_blocked` now.
    mutating func shouldReportBlocked(at now: Date, threshold: TimeInterval = 2) -> Bool {
        guard let since = blockedSince, !blockedReported, now.timeIntervalSince(since) >= threshold else { return false }
        blockedReported = true
        return true
    }

    func snapshot(at now: Date) -> [String: Any?] {
        func ago(_ date: Date?) -> Int? { date.map { Int(now.timeIntervalSince($0) * 1000) } }
        return [
            "appQueue": appQueueDepth, "maxAppQueue": maxAppQueueDepth, "handed": chunksHandedToCoreBluetooth,
            "sinceHandedMs": ago(lastHandedAt), "blockedEpisodes": blockedEpisodes, "blockedForMs": ago(blockedSince),
            "readyCallbacks": readyCallbacks, "sinceReadyMs": ago(lastReadyAt), "refused": framesRefused,
            "sinceReceivedMs": ago(lastReceivedAt), "sincePongMs": ago(lastPongAt),
        ]
    }
}

/// Which of the observable situations a silent link is in. A label for diagnostics only.
enum BleWriteDiagnosis: String, Equatable {
    /// The peripheral is no longer connected at the CoreBluetooth level.
    case linkGone = "link_gone"
    /// Chunks wait and CoreBluetooth has refused more for a while (no "ready" since).
    case coreBluetoothNotAccepting = "corebluetooth_not_accepting"
    /// The app queue keeps growing faster than it drains.
    case appQueueFilling = "app_queue_filling"
    /// The app hands nothing to CoreBluetooth any more (nothing queued, nothing written recently).
    case appNotWriting = "app_not_writing"
    /// Writes reach CoreBluetooth, but nothing comes back from the phone.
    case writesFlowNoReply = "writes_flow_no_reply"
    /// The counters do not single out one of the above.
    case undetermined

    /// `window`: how far back "recently" reaches (the silence limit of the link).
    static func classify(_ stats: BleWriteStats, peripheralConnected: Bool, canSendNow: Bool,
                         maxAppQueue: Int, window: TimeInterval, at now: Date) -> BleWriteDiagnosis {
        func recent(_ date: Date?) -> Bool { date.map { now.timeIntervalSince($0) < window } ?? false }
        if !peripheralConnected { return .linkGone }
        if let since = stats.blockedSince, now.timeIntervalSince(since) >= 2, !canSendNow,
           stats.lastReadyAt.map({ $0 < since }) ?? true {
            return .coreBluetoothNotAccepting
        }
        if stats.appQueueDepth >= maxAppQueue / 2 || (stats.framesRefused > 0 && stats.appQueueDepth > 0) { return .appQueueFilling }
        if stats.appQueueDepth == 0 && !recent(stats.lastHandedAt) { return .appNotWriting }
        if recent(stats.lastHandedAt) && !recent(stats.lastReceivedAt) { return .writesFlowNoReply }
        return .undetermined
    }
}
