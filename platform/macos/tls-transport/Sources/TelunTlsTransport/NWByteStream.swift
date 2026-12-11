import Foundation
import Network
import TelunTlsAuth

/// A `ByteStream` over an established NWConnection. Receiving starts when the first `onBytes` is set, so the core can attach before any byte is read, and the
/// callbacks are read at delivery time, so a `SecureChannel` may replace them from inside a delivery without losing a byte. Local `close()` is not reported back.
@available(macOS 15.0, *)
public final class NWByteStream: ByteStream {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var receiver: ((Data) -> Void)?
    private var closedHandler: (() -> Void)?
    private var started = false, reported = false, closedLocally = false

    public init(connection: NWConnection, queue: DispatchQueue) { self.connection = connection; self.queue = queue }

    public var onBytes: ((Data) -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return receiver }
        set {
            lock.lock(); receiver = newValue
            let shouldStart = newValue != nil && !started; if shouldStart { started = true }
            lock.unlock()
            if shouldStart { queue.async { self.receiveLoop() } }
        }
    }
    public var onClosed: (() -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return closedHandler }
        set { lock.lock(); closedHandler = newValue; lock.unlock() }
    }

    public func write(_ bytes: Data) { connection.send(content: bytes, completion: .contentProcessed { _ in }) }

    public func close() {
        lock.lock(); closedLocally = true; lock.unlock()
        connection.cancel()
    }

    private func receiveLoop() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty, let deliver = self.onBytes { deliver(data) }
            if error != nil || isComplete { self.reportClosed(); return }
            self.receiveLoop()
        }
    }

    private func reportClosed() {
        lock.lock(); let first = !reported && !closedLocally; if first { reported = true }; let handler = closedHandler; lock.unlock()
        if first { handler?() }
    }
}
