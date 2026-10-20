import Foundation
import Network

let maximumProtocolFrameBytes = 65_536
let maximumTransferHistory = 20

func reconnectDelay(attempt: Int) -> TimeInterval {
    let boundedAttempt = min(max(attempt, 0), 30)
    return min(pow(2.0, Double(boundedAttempt)), 30.0)
}

func heartbeatExpired(
    supported: Bool,
    lastReceivedAt: Date,
    now: Date = Date(),
    timeout: TimeInterval = 30
) -> Bool {
    supported && now.timeIntervalSince(lastReceivedAt) >= timeout
}

/// PEER_DIALS FALLBACK. Only the lower deviceId dials from discovery (`ReconnectPlanner`). When that
/// peer cannot see us (observed: an Android phone missed a restarted Mac's advert for 7m43s) both
/// sides wait forever. A trusted peer we discover and that does not connect within this grace gets
/// ONE dial from us; a failure then continues through the existing per-device backoff. The grace is
/// the longest delay the normal dialer's own backoff can take (`reconnectDelay` cap, 30 s) plus 5 s
/// for its discovery resolve, so in ordinary conditions the lower-id peer always dials first.
let peerDialsFallbackGrace: TimeInterval = reconnectDelay(attempt: .max) + 5

/// Arms at most one grace timer per peer; repeated discovery passes never re-arm a pending one.
final class PeerDialsFallback {
    private var pending: Set<String> = []
    private let grace: TimeInterval
    private let schedule: (TimeInterval, @escaping () -> Void) -> Void

    init(grace: TimeInterval = peerDialsFallbackGrace,
         schedule: @escaping (TimeInterval, @escaping () -> Void) -> Void = { delay, work in
             DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
         }) {
        self.grace = grace
        self.schedule = schedule
    }

    /// Arms a timer for each peer that is not already waiting; returns the newly armed peers.
    /// `fire` runs once per armed timer and must re-check the peer (it may have connected meanwhile).
    @discardableResult
    func arm(_ peers: Set<String>, fire: @escaping (String) -> Void) -> [String] {
        let fresh = peers.subtracting(pending).sorted()
        for peer in fresh {
            pending.insert(peer)
            schedule(grace) { [weak self] in
                self?.pending.remove(peer)
                fire(peer)
            }
        }
        return fresh
    }

    func isPending(_ peer: String) -> Bool { pending.contains(peer) }
}

/// ENDPOINT REFRESH: a dial of ours that ended before TCP connected, and will be retried, asks
/// discovery to resolve the peer's service again (its advertised host may have changed).
func shouldRefreshEndpoint(scheduleReconnect: Bool, initiatedLocally: Bool, transportReady: Bool) -> Bool {
    scheduleReconnect && initiatedLocally && !transportReady
}

/// A short token for an NWConnection state (diagnostics; never the error text).
func transportStateToken(_ state: NWConnection.State) -> String {
    switch state {
    case .setup: return "setup"
    case .preparing: return "preparing"
    case .waiting: return "waiting"
    case .ready: return "ready"
    case .failed: return "failed"
    case .cancelled: return "cancelled"
    @unknown default: return "unknown"
    }
}

func localNetworkPermissionDenied(_ error: NWError) -> Bool {
    switch error {
    case .posix(.EACCES), .dns(-65570): true
    default: false
    }
}

func decodeProtocolMessage(_ data: Data) throws -> PairingMessage {
    guard !data.isEmpty, data.count <= maximumProtocolFrameBytes else {
        throw PairingError.invalidMessage
    }
    let message = try JSONDecoder().decode(PairingMessage.self, from: data)
    guard !message.kind.isEmpty, message.kind.utf8.count <= 64,
          !message.sessionId.isEmpty, message.sessionId.utf8.count <= 128 else {
        throw PairingError.invalidMessage
    }
    return message
}

func recoverInterruptedTransfers(_ transfers: [String: FileTransferRow]) -> [String: FileTransferRow] {
    Dictionary(uniqueKeysWithValues: transfers.values
        .map { transfer in
            guard transfer.active else { return transfer }
            return FileTransferRow(
                id: transfer.id,
                name: transfer.name,
                status: "Transfer interrupted — reconnect to retry",
                active: false,
                startedAt: transfer.startedAt,
                retryable: transfer.retryable,
                deviceID: transfer.deviceID,
                peerName: transfer.peerName,
                outgoing: transfer.outgoing
            )
        }
        .sorted { $0.startedAt > $1.startedAt }
        .prefix(maximumTransferHistory)
        .map { ($0.id, $0) })
}
