import XCTest
@testable import TelunMac

final class NearbyGhostsTests: XCTestCase {
    private func peer(_ service: String, id: String?, host: String? = "phone.local.", port: Int? = 42_458) -> DiscoveredPeer {
        DiscoveredPeer(serviceName: service, deviceIDHint: id, deviceNameHint: "Phone", platformHint: "android", deviceTypeHint: nil,
                       protocolVersionHint: 1, host: host, port: port)
    }

    func testOldRegistrationsOfAPairedPhoneAreNotNewDevices() {
        let list = [peer("Telun-old1", id: "old1"), peer("Telun-live", id: "live"), peer("Telun-old2", id: "old2")]
        XCTAssertTrue(nearbyWithoutGhosts(list, shown: ["live"]).isEmpty)
    }

    func testSeveralUnpairedAdvertsOfOneEndpointShowTheLastOnce() {
        let list = [peer("Telun-old", id: "old"), peer("Telun-new", id: "new")]
        XCTAssertEqual(nearbyWithoutGhosts(list, shown: []).map(\.serviceName), ["Telun-new"])
    }

    func testDifferentDevicesStayAndUnresolvedAdvertsAreKept() {
        let list = [peer("Telun-a", id: "a", host: "a.local."), peer("Telun-b", id: "b", host: "b.local."),
                    peer("Telun-c", id: "c", host: nil, port: nil)]
        XCTAssertEqual(nearbyWithoutGhosts(list, shown: []).map(\.serviceName), ["Telun-a", "Telun-b", "Telun-c"])
    }
}
