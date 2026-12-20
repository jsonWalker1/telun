import CryptoKit
import Foundation

/// Lets the user abandon a file that is still being hashed for the offer.
final class FileCancellationToken: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isCancelled: Bool { lock.withLock { value } }
    func cancel() { lock.withLock { value = true } }
}

/// One file being sent (files.v1): hashed once for the offer, then streamed as chunks inside the receiver's ack window.
/// The file handle is only read by the one streaming thread; the rest is behind locks. It knows nothing of sessions: the caller hands in a `transmit` that puts one message on the connection.
final class OutgoingFileTransfer: @unchecked Sendable {
    static let chunkSize = 24 * 1024
    static let maxFileBytes: Int64 = 10 * 1024 * 1024 * 1024

    /// Puts one message on the connection; false when it was refused or the connection is gone.
    typealias Transmit = (PairingMessage) -> Bool

    let transferID = UUID().uuidString.lowercased()
    let displayName: String
    let offer: FileOfferPayload
    /// Opened once, without following a symlink (security review SE-3): the bytes hashed for the offer and the
    /// bytes sent come from this same file, even if the path is swapped meanwhile.
    private let handle: FileHandle
    private let window: ChunkWindow
    private let lock = NSLock()
    private var started = false

    var isCancelled: Bool { window.isCancelled }

    /// Hashes the file for the offer; blocking, so off the main thread. Throws when it cannot be sent at all.
    init(url: URL, cancellation: FileCancellationToken, folder: String? = nil, folderBatch: String? = nil,
         window: ChunkWindow = ChunkWindow()) throws {
        displayName = url.lastPathComponent
        self.window = window
        let handle = try OpenedFile.regular(url)
        self.handle = handle
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0 else { throw PairingError.invalidMessage }
        let size = Int64(info.st_size)
        guard size >= 0, size <= Self.maxFileBytes else { throw PairingError.invalidMessage }
        var digest = SHA256()
        while let data = try handle.read(upToCount: 256 * 1024), !data.isEmpty {
            guard !cancellation.isCancelled else { throw PairingError.cancelled }
            digest.update(data: data)
        }
        let contentType = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType
        offer = FileOfferPayload(
            transferId: transferID,
            name: displayName,
            mimeType: contentType?.preferredMIMEType ?? "application/octet-stream",
            size: size,
            sha256: Data(digest.finalize()).base64EncodedString(),
            folder: folder,
            folderBatch: folderBatch
        )
    }

    /// True exactly once: a duplicate files.accept must not start a second send loop.
    func beginSending() -> Bool {
        lock.withLock {
            guard !started else { return false }
            started = true
            return true
        }
    }

    func acknowledge(sequence: Int64) { window.acknowledge(sequence) }

    func cancel() { window.cancel() }

    /// Streams the chunks and returns the files.complete message to send once the receiver has acknowledged them all.
    /// Blocking: runs off the main thread. `progress` gets a status line when one is due.
    func stream(sessionID: String, transmit: Transmit, progress report: (String) -> Void) throws -> PairingMessage {
        try handle.seek(toOffset: 0)
        var sequence: Int64 = 0
        var sent: Int64 = 0
        var progress = TransferProgress(totalBytes: offer.size)
        while let chunk = try handle.read(upToCount: Self.chunkSize), !chunk.isEmpty {
            guard !isCancelled else { throw PairingError.cancelled }
            window.willSend(sequence)
            let message = plainFeatureMessage("files.chunk", payload: chunk, sessionID: sessionID,
                                              transferID: transferID, sequence: sequence)
            guard transmit(message) else { throw PairingError.invalidMessage }
            try window.waitForRoom(after: sequence)
            sequence += 1
            sent += Int64(chunk.count)
            if let line = progress.status(transferred: sent) { report(line) }
        }
        if sequence > 0 { try window.waitForAll(upTo: sequence - 1) }
        guard !isCancelled else { throw PairingError.cancelled }
        let completion = try JSONEncoder().encode(FileCompletePayload(transferId: transferID, sha256: offer.sha256))
        return plainFeatureMessage("files.complete", payload: completion, sessionID: sessionID)
    }
}
