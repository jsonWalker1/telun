import Foundation

/// The JSON inside files.offer and files.complete (files.v1).
struct FileOfferPayload: Codable {
    let transferId: String
    let name: String
    let mimeType: String
    let size: Int64
    let sha256: String
    var assetKey: String? = nil
    /// A file from a sent folder: its folder path ("Holiday/Day 1") and the folder's batch id, so
    /// the phone rebuilds the folder and shows it as one batch. Older phones ignore both.
    var folder: String? = nil
    var folderBatch: String? = nil
}

struct FileCompletePayload: Codable {
    let transferId: String
    let sha256: String
}
