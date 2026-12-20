import CryptoKit
import Foundation

/// What a peer offered (files.offer), as the receiver needs it. The coordinator has already checked the ranges.
struct IncomingFileOffer {
    let name: String
    let size: Int64
    /// Base64 SHA-256 of the whole file.
    let sha256: String
}

/// A chunk or the completion did not match the offer. The transfer is over; the session is not (docs/protocol.md,
/// "A message that fails its checks").
enum IncomingFileError: Error {
    case outOfSequence, chunkTooLarge, exceedsOffer, verificationFailed
}

/// One file being received (files.v1): chunks in strict sequence into `<name>.bridgey-part`, hashed on the way, renamed
/// to the final name only when the size and the SHA-256 match the offer. The partial file is quarantined before its
/// first byte (M1), so what a received app or script does is Gatekeeper's call from the start.
final class IncomingFileTransfer {
    static let maxChunkBytes = 24 * 1024

    let displayName: String
    let expectedSize: Int64
    private let expectedHash: String
    private let partialURL: URL
    private let finalURL: URL
    private let handle: FileHandle
    /// Held so a security-scoped receive folder stays open for as long as the transfer lives.
    private let directoryAccess: ReceiveDirectoryAccess
    private var hasher = SHA256()
    private(set) var receivedSize: Int64 = 0
    private var nextSequence: Int64 = 0
    private var progress: TransferProgress
    private var isClosed = false

    /// `origin` is the sender's display name, written into the file's Where from (M1).
    init(offer: IncomingFileOffer, directoryAccess: ReceiveDirectoryAccess, origin: String) throws {
        expectedSize = offer.size
        expectedHash = offer.sha256
        self.directoryAccess = directoryAccess
        progress = TransferProgress(totalBytes: offer.size)
        displayName = PeerText.fileName(offer.name)
        let directory = directoryAccess.url
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        (finalURL, partialURL) = Self.freeNames(for: displayName, in: directory)
        guard FileManager.default.createFile(atPath: partialURL.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        do {
            try ReceivedFileMetadata.mark(partialURL, from: origin)
            handle = try FileHandle(forWritingTo: partialURL)
        } catch {
            try? FileManager.default.removeItem(at: partialURL)
            throw error
        }
    }

    /// The next chunk: exactly the next sequence number, within the chunk limit and the offered size.
    func append(_ data: Data, sequence: Int64) throws {
        guard sequence == nextSequence else { throw IncomingFileError.outOfSequence }
        guard data.count <= Self.maxChunkBytes else { throw IncomingFileError.chunkTooLarge }
        guard receivedSize + Int64(data.count) <= expectedSize else { throw IncomingFileError.exceedsOffer }
        try handle.write(contentsOf: data)
        hasher.update(data: data)
        receivedSize += Int64(data.count)
        nextSequence += 1
    }

    /// Closes the file and checks it against the offer and the sender's `completionHash`; the final URL on success.
    /// On a mismatch the partial file is removed.
    func finish(expectedHash completionHash: String) throws -> URL {
        close()
        let actual = Data(hasher.finalize()).base64EncodedString()
        guard receivedSize == expectedSize, completionHash == expectedHash, actual == expectedHash else {
            try? FileManager.default.removeItem(at: partialURL)
            throw IncomingFileError.verificationFailed
        }
        try FileManager.default.moveItem(at: partialURL, to: finalURL)
        return finalURL
    }

    func progressStatus(force: Bool = false) -> String? {
        progress.status(transferred: receivedSize, force: force)
    }

    /// Drops the transfer: the partial file goes. Safe to call more than once.
    func cancel() {
        close()
        try? FileManager.default.removeItem(at: partialURL)
    }

    private func close() {
        guard !isClosed else { return }
        isClosed = true
        try? handle.close()
    }

    /// The first name in `directory` that is free as a file and as a partial file: "a.txt", "a 2.txt", "a 3.txt", …
    private static func freeNames(for name: String, in directory: URL) -> (final: URL, partial: URL) {
        func names(_ url: URL) -> (URL, URL) { (url, url.appendingPathExtension("bridgey-part")) }
        func isFree(_ pair: (URL, URL)) -> Bool {
            !FileManager.default.fileExists(atPath: pair.0.path) && !FileManager.default.fileExists(atPath: pair.1.path)
        }
        let requested = names(directory.appendingPathComponent(name))
        if isFree(requested) { return requested }
        let extensionPart = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        for number in 2...10_000 {
            let candidate = names(directory.appendingPathComponent(extensionPart.isEmpty ? "\(stem) \(number)" : "\(stem) \(number).\(extensionPart)"))
            if isFree(candidate) { return candidate }
        }
        return names(directory.appendingPathComponent(UUID().uuidString))
    }
}
