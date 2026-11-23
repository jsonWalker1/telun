import Foundation
import Photos

/// Adds a synced photo/video into the user's Photos library (add-only access — Bridgey never
/// reads or browses the library) so it shows up in Photos.app and syncs via iCloud Photos like
/// any other import, in addition to the plain-folder copy the sync folder already keeps.
enum PhotosImport {
    /// Asks for add-only access when it is not decided yet; true when Telun may add.
    static func requestAccess(completion: @escaping (Bool) -> Void) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            DispatchQueue.main.async { completion(status == .authorized || status == .limited) }
        }
    }

    /// User 2026-11-23 (security review): only photos and videos go into Photos, by extension.
    /// Anything else an image or movie type covers (SVG, PSD, TIFF, raw formats) stays a file.
    static let photoExtensions: Set<String> = ["heic", "heif", "jpg", "jpeg", "png", "gif", "webp", "dng"]
    static let videoExtensions: Set<String> = ["mov", "mp4", "m4v"]

    /// Whether `url` is a video (true) or a photo (false); nil when it may not go into Photos.
    static func isVideo(_ url: URL) -> Bool? {
        let ext = url.pathExtension.lowercased()
        if photoExtensions.contains(ext) { return false }
        if videoExtensions.contains(ext) { return true }
        return nil
    }

    static func importAsset(at url: URL, isVideo: Bool, completion: @escaping (Bool) -> Void) {
        guard Self.isVideo(url) == isVideo else {
            NSLog("PLUGIN photo sync: not a photo or video, not added to Photos")
            DispatchQueue.main.async { completion(false) }
            return
        }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                NSLog("PLUGIN photo sync: Photos library access not granted (status=%ld)", status.rawValue)
                DispatchQueue.main.async { completion(false) }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: isVideo ? .video : .photo, fileURL: url, options: nil)
            }, completionHandler: { success, error in
                if let error {
                    NSLog("PLUGIN photo sync: could not add to Photos library: %@", error.localizedDescription)
                }
                DispatchQueue.main.async { completion(success) }
            })
        }
    }
}
