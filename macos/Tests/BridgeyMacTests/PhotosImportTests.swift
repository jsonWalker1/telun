import XCTest
@testable import BridgeyMac

/// Security review 2026-11-23: only photos and videos go into Photos.
final class PhotosImportTests: XCTestCase {
    func testPhotosAndVideosAreAllowedByExtension() {
        XCTAssertEqual(PhotosImport.isVideo(URL(fileURLWithPath: "/t/IMG_1.HEIC")), false)
        XCTAssertEqual(PhotosImport.isVideo(URL(fileURLWithPath: "/t/a.jpeg")), false)
        XCTAssertEqual(PhotosImport.isVideo(URL(fileURLWithPath: "/t/clip.MP4")), true)
        XCTAssertEqual(PhotosImport.isVideo(URL(fileURLWithPath: "/t/clip.mov")), true)
    }

    func testOtherImageAndMovieTypesStayFiles() {
        for name in ["logo.svg", "design.psd", "scan.tiff", "raw.cr3", "film.avi", "notes.pdf", "noext"] {
            XCTAssertNil(PhotosImport.isVideo(URL(fileURLWithPath: "/t/\(name)")), name)
        }
    }
}
