import Foundation

/// Flow control of a file being sent (files.v1): at most `size` chunks are on the way before the receiver's cumulative
/// files.chunk.ack must catch up. The sending thread waits here, the main thread feeds acks and cancels.
final class ChunkWindow: @unchecked Sendable {
    static let size: Int64 = 64

    private let condition = NSCondition()
    private var acknowledged: Int64 = -1
    /// The last chunk handed to the connection; an ack beyond it is ignored (MD-6).
    private var highestSent: Int64 = -1
    private var cancelled = false
    private let timeout: TimeInterval

    init(timeout: TimeInterval = 10) {
        self.timeout = timeout
    }

    var isCancelled: Bool { condition.withLock { cancelled } }

    /// Recorded before the chunk is sent: the receiver's ack can be handled on the main queue before the send returns,
    /// and must not be discarded as "ahead of the data".
    func willSend(_ sequence: Int64) {
        condition.withLock { highestSent = sequence }
    }

    func acknowledge(_ sequence: Int64) {
        condition.withLock {
            acknowledged = FileChunkAcknowledgement.advance(current: acknowledged, acknowledged: sequence, highestSent: highestSent)
            condition.broadcast()
        }
    }

    func cancel() {
        condition.withLock {
            cancelled = true
            condition.broadcast()
        }
    }

    /// After chunk `sequence` went out: blocks while the window is full. Throws when cancelled or when the receiver
    /// stays silent for `timeout`.
    func waitForRoom(after sequence: Int64) throws {
        guard sequence >= Self.size - 1 else { return }
        try wait(until: sequence - (Self.size - 1))
    }

    /// After the last chunk: blocks until every chunk is acknowledged.
    func waitForAll(upTo lastSequence: Int64) throws {
        try wait(until: lastSequence)
    }

    private func wait(until sequence: Int64) throws {
        condition.lock()
        defer { condition.unlock() }
        let deadline = Date().addingTimeInterval(timeout)
        while acknowledged < sequence && !cancelled {
            if !condition.wait(until: deadline) { throw PairingError.invalidMessage }
        }
        if cancelled { throw PairingError.cancelled }
    }
}

private extension NSCondition {
    func withLock<T>(_ body: () -> T) -> T {
        lock()
        defer { unlock() }
        return body()
    }
}
