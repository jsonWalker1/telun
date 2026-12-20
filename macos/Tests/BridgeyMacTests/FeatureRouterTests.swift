import XCTest
@testable import BridgeyMac

/// UP-3 on the Mac: the checks every feature message repeated, in one place. Mirrors Android's FeatureRouterTest.
final class FeatureRouterTests: XCTestCase {
    private final class StubSession {
        let id = "session-1"
        var sender: String? = "phone-a"
        var seen: Set<String> = []
    }

    private let session = StubSession()

    private func makeRouter() -> FeatureRouter<StubSession> {
        FeatureRouter(sessionID: { $0.id }, connectedSender: { $0.sender },
                      acceptMessageID: { $0.seen.insert($1).inserted })
    }

    private func message(_ kind: String, sessionId: String = "session-1", id: String? = "m1",
                         payload: Data? = Data("{}".utf8)) -> PairingMessage {
        PairingMessage(kind: kind, sessionId: sessionId, messageId: id, payload: payload?.base64EncodedString())
    }

    func testAKindNobodyRegisteredIsLeftToTheSwitch() throws {
        XCTAssertEqual(try makeRouter().dispatch(message("clipboard.update"), in: session), .notMine)
    }

    func testAPayloadKindGetsTheSenderTheMessageAndTheDecodedBody() throws {
        let router = makeRouter()
        var received: FeatureRouter<StubSession>.Inbound?
        router.register("ping.request") { received = $0 }
        XCTAssertEqual(try router.dispatch(message("ping.request", payload: Data("{\"version\":1}".utf8)), in: session), .handled)
        XCTAssertEqual(received?.sender, "phone-a")
        XCTAssertEqual(received?.message.messageId, "m1")
        XCTAssertEqual(received?.payload, Data("{\"version\":1}".utf8))
    }

    func testAPayloadFromAnotherSessionOrAnUnconnectedSenderIsIgnoredNotCounted() throws {
        let router = makeRouter()
        router.register("find.start") { _ in XCTFail("not for this session") }
        XCTAssertEqual(try router.dispatch(message("find.start", sessionId: "old"), in: session), .dropped)
        session.sender = nil
        XCTAssertEqual(try router.dispatch(message("find.start"), in: session), .dropped)
    }

    func testASignalFromAnotherSessionOrAnUnconnectedSenderIsIgnored() throws {
        let router = makeRouter()
        router.register("telemetry.subscribe", delivery: .signal) { _ in XCTFail("not for this session") }
        XCTAssertEqual(try router.dispatch(message("telemetry.subscribe", sessionId: "old"), in: session), .dropped)
        session.sender = nil
        XCTAssertEqual(try router.dispatch(message("telemetry.subscribe"), in: session), .dropped)
    }

    func testASignalNeedsNeitherAMessageIdNorAPayload() throws {
        let router = makeRouter()
        var handled = false
        router.register("telemetry.unsubscribe", delivery: .signal) { _ in handled = true }
        XCTAssertEqual(try router.dispatch(message("telemetry.unsubscribe", id: nil, payload: nil), in: session), .handled)
        XCTAssertTrue(handled)
    }

    func testAMissingIdAndAReplayAreIgnoredAndABadPayloadIsInvalid() throws {
        let router = makeRouter()
        router.register("battery.update") { _ in }
        XCTAssertEqual(try router.dispatch(message("battery.update", id: nil), in: session), .dropped)
        XCTAssertEqual(try router.dispatch(message("battery.update"), in: session), .handled)
        XCTAssertEqual(try router.dispatch(message("battery.update"), in: session), .dropped, "a retransmission is not an offence")
        var notBase64 = message("battery.update", id: "m2")
        notBase64.payload = "!!!"
        XCTAssertEqual(try router.dispatch(notBase64, in: session), .invalid("bad payload"))
        XCTAssertEqual(try router.dispatch(message("battery.update", id: "m3", payload: nil), in: session), .invalid("bad payload"))
    }

    func testAGateThatSaysNoDropsTheMessageBeforeAnythingIsConsumed() throws {
        let router = makeRouter()
        var open = false
        var gateCalls = 0
        router.register("ping.request", gate: { _ in gateCalls += 1; return open }) { _ in }
        XCTAssertEqual(try router.dispatch(message("ping.request"), in: session), .dropped)
        XCTAssertTrue(session.seen.isEmpty, "a gated message must not use up its id")
        open = true
        XCTAssertEqual(try router.dispatch(message("ping.request"), in: session), .handled)
        XCTAssertEqual(gateCalls, 2)
    }

    func testAGateRunsEvenForASessionThatIsNotConnected() throws {
        // As the ping case did: it answered with our feature state before it looked at the sender.
        let router = makeRouter()
        var gated = false
        router.register("ping.request", gate: { _ in gated = true; return false }) { _ in }
        session.sender = nil
        XCTAssertEqual(try router.dispatch(message("ping.request"), in: session), .dropped)
        XCTAssertTrue(gated)
    }

    func testAHandlerThatRejectsItsPayloadIsAnInvalidMessageNotAnError() throws {
        let router = makeRouter()
        router.register("battery.update") { _ in throw PairingError.invalidMessage }
        XCTAssertEqual(try router.dispatch(message("battery.update"), in: session),
                       .invalid("handler rejected the payload: invalidMessage"))
    }

    func testAnyOtherErrorAHandlerThrowsReachesTheCaller() {
        struct Boom: Error {}
        let router = makeRouter()
        router.register("find.stop") { _ in throw Boom() }
        XCTAssertThrowsError(try router.dispatch(message("find.stop"), in: session)) { XCTAssertTrue($0 is Boom) }
    }

    func testTheRouterKnowsExactlyTheKindsRegistered() {
        XCTAssertEqual(makeRouter().kinds, [])
        let router = makeRouter()
        router.register("find.stop") { _ in }
        XCTAssertEqual(router.kinds, ["find.stop"])
    }
}
