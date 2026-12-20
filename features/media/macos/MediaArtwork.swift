import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The cover art of the current track, shrunk to what fits in a `media.state` message.
enum MediaArtwork {
    /// What `osascript` may print for the raw artwork (a full-size cover is large).
    static let maxDescriptorBytes = 2_100_000
    static let maxThumbnailBytes = 16_384

    /// osascript prints raw Apple-event data as «data TYPE<hex>»: the bytes inside, or nil for anything else.
    /// The player's files are never read directly.
    static func bytes(fromDescriptor descriptor: String) -> Data? {
        guard descriptor.utf8.count <= maxDescriptorBytes, descriptor.hasPrefix("«data "), descriptor.hasSuffix("»") else { return nil }
        let hex = descriptor.dropFirst(10).dropLast()
        guard !hex.isEmpty, hex.count.isMultiple(of: 2) else { return nil }
        var bytes = Data(capacity: hex.count / 2)
        var position = hex.startIndex
        while position < hex.endIndex {
            let next = hex.index(position, offsetBy: 2)
            guard let byte = UInt8(hex[position..<next], radix: 16) else { return nil }
            bytes.append(byte)
            position = next
        }
        return bytes
    }

    /// A 128-pixel JPEG as base64, or nil when the descriptor is no image or the result is still too big.
    static func thumbnail(fromDescriptor descriptor: String) -> String? {
        guard let data = bytes(fromDescriptor: descriptor),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: 128,
                  kCGImageSourceCreateThumbnailWithTransform: true,
              ] as CFDictionary) else { return nil }
        let jpeg = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(jpeg, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
        guard CGImageDestinationFinalize(destination), jpeg.length <= maxThumbnailBytes else { return nil }
        return (jpeg as Data).base64EncodedString()
    }
}

/// Kept as a free function for callers that predate `MediaArtwork`.
func mediaArtworkData(_ descriptor: String) -> Data? {
    MediaArtwork.bytes(fromDescriptor: descriptor)
}
