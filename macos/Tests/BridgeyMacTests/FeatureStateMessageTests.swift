import XCTest
@testable import BridgeyMac

/// The same classification as Android's receiveFeatureState: a broken negotiation ends the session, a newer one is ignored.
final class FeatureStateMessageTests: XCTestCase {
    private func parse(_ json: String) -> FeatureStateMessage { FeatureStateMessage.parse(Data(json.utf8)) }

    private func allFeatures(except missing: Set<String> = [], value: String = "true") -> String {
        BridgeyFeature.allCases.filter { !missing.contains($0.rawValue) }.map { "\"\($0.rawValue)\":\(value)" }.joined(separator: ",")
    }

    func testAFullVersionOneMessageIsValidAndCarriesEveryFeature() {
        guard case .valid(let capabilities) = parse("{\"version\":1,\"features\":{\(allFeatures(value: "false"))}}") else { return XCTFail("valid") }
        XCTAssertEqual(Set(capabilities.keys), Set(BridgeyFeature.allCases.map(\.rawValue)))
        XCTAssertTrue(capabilities.values.allSatisfy { !$0 })
    }

    func testAFeatureAnOlderPeerDoesNotKnowCountsAsOffButOnesALegacyPeerAlwaysSendsAreRequired() throws {
        let optional = try XCTUnwrap(BridgeyFeature.allCases.first { !featureEnabledByLegacyPeer($0) })
        guard case .valid(let capabilities) = parse("{\"version\":1,\"features\":{\(allFeatures(except: [optional.rawValue]))}}") else { return XCTFail("valid") }
        XCTAssertEqual(capabilities[optional.rawValue], false)
        let required = try XCTUnwrap(BridgeyFeature.allCases.first { featureEnabledByLegacyPeer($0) })
        XCTAssertEqual(parse("{\"version\":1,\"features\":{\(allFeatures(except: [required.rawValue]))}}"), .broken)
    }

    func testANewerVersionIsIgnoredNotFatal() {
        XCTAssertEqual(parse("{\"version\":2,\"features\":{\(allFeatures())}}"), .unknownVersion)
        XCTAssertEqual(parse("{\"features\":{\(allFeatures())}}"), .unknownVersion, "no version at all is not a version 1")
        XCTAssertEqual(parse("{\"version\":true,\"features\":{\(allFeatures())}}"), .unknownVersion, "a boolean is not the number 1")
    }

    func testAnythingThatIsNotAFeatureObjectIsBroken() {
        XCTAssertEqual(parse("not json"), .broken)
        XCTAssertEqual(parse("[1]"), .broken)
        XCTAssertEqual(parse("{\"version\":1}"), .broken)
        XCTAssertEqual(parse("{\"version\":1,\"features\":[]}"), .broken)
    }

    func testAFeatureThatIsNotABooleanIsBrokenEvenAsTheNumberOneOrAString() throws {
        let feature = try XCTUnwrap(BridgeyFeature.allCases.first)
        let rest = BridgeyFeature.allCases.dropFirst().map { "\"\($0.rawValue)\":true" }.joined(separator: ",")
        for bad in ["1", "0", "\"true\"", "null"] {
            XCTAssertEqual(parse("{\"version\":1,\"features\":{\"\(feature.rawValue)\":\(bad),\(rest)}}"), .broken, bad)
        }
    }

    func testAnUnknownExtraKeyIsIgnored() {
        guard case .valid = parse("{\"version\":1,\"features\":{\(allFeatures()),\"future.thing\":\"x\"}}") else { return XCTFail("valid") }
    }
}
