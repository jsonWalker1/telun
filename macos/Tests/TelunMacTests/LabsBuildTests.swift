import XCTest
@testable import TelunMac

/// REL-29: a release build (labs = false) never offers Remote Start and ignores the input (KVM) channel.
final class LabsBuildTests: XCTestCase {
    func testReleaseDoesNotOfferRemoteStart() {
        XCTAssertFalse(LabsBuild.offers(.remoteScreenShare, labs: false))
    }

    func testReleaseOffersEveryOtherFeature() {
        for feature in TelunFeature.allCases where feature != .remoteScreenShare {
            XCTAssertTrue(LabsBuild.offers(feature, labs: false), "\(feature)")
        }
    }

    func testLabsBuildOffersEverything() {
        for feature in TelunFeature.allCases { XCTAssertTrue(LabsBuild.offers(feature, labs: true), "\(feature)") }
    }

    func testOnlyTheInputKindsAreLabs() {
        for kind in ["input.offer", "input.accept", "input.reject", "input.stop"] { XCTAssertTrue(LabsBuild.isInputKind(kind), kind) }
        for kind in ["video.offer", "video.accept", "video.reject", "video.stop", "webcam.request"] { XCTAssertFalse(LabsBuild.isInputKind(kind), kind) }
    }

    func testOnlyADebugBuildIsALabsBuild() {
        #if DEBUG
        XCTAssertTrue(LabsBuild.enabled)
        #else
        XCTAssertFalse(LabsBuild.enabled)
        #endif
    }
}
