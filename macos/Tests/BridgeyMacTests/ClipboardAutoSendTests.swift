import XCTest
@testable import BridgeyMac

/// A copy on this Mac goes to the phone by itself (ClipboardAutoSend.swift), a clipboard from the phone does not bounce back.
final class ClipboardAutoSendTests: XCTestCase {
    private func decide(_ gate: inout ClipboardAutoSendGate, _ count: Int, enabled: Bool = true, refuse: Bool = true,
                        concealed: Bool = false, text: String? = "hello") -> Bool {
        gate.shouldSend(changeCount: count, enabled: enabled, refuseConcealed: refuse, concealed: { concealed }, text: { text })
    }

    func testACopyAfterStartIsSentOnce() {
        var gate = ClipboardAutoSendGate(changeCount: 10)
        XCTAssertFalse(decide(&gate, 10), "what was on the pasteboard at start is not a copy")
        XCTAssertTrue(decide(&gate, 11))
        XCTAssertFalse(decide(&gate, 11), "the same change is not sent again")
        XCTAssertTrue(decide(&gate, 12), "the next copy is")
    }

    func testAClipboardThatCameFromThePhoneDoesNotBounceBack() {
        var gate = ClipboardAutoSendGate(changeCount: 10)
        gate.noteOwnWrite(changeCount: 11)
        XCTAssertFalse(decide(&gate, 11))
        XCTAssertTrue(decide(&gate, 12), "a copy by the user right after it still goes")
    }

    func testTheSettingOffSendsNothingAndDoesNotQueueTheOldCopy() {
        var gate = ClipboardAutoSendGate(changeCount: 10)
        XCTAssertFalse(decide(&gate, 11, enabled: false))
        XCTAssertFalse(decide(&gate, 11, enabled: true), "turning it on later does not send what was copied meanwhile")
    }

    func testAPasswordIsNeverSentUnlessTheUserAllowsIt() {
        var gate = ClipboardAutoSendGate(changeCount: 0)
        XCTAssertFalse(decide(&gate, 1, concealed: true))
        XCTAssertTrue(decide(&gate, 2, refuse: false, concealed: true))
    }

    func testEmptyMissingOrTooLargeTextIsNotSent() {
        var gate = ClipboardAutoSendGate(changeCount: 0)
        XCTAssertFalse(decide(&gate, 1, text: nil), "an image or a file has no text")
        XCTAssertFalse(decide(&gate, 2, text: ""))
        XCTAssertFalse(decide(&gate, 3, text: String(repeating: "a", count: 40_000)))
        XCTAssertTrue(decide(&gate, 4, text: "ok"))
    }

    func testAClipboardDeliveredByUniversalClipboardIsNotACopyHere() {
        var gate = ClipboardAutoSendGate(changeCount: 0)
        XCTAssertFalse(gate.shouldSend(changeCount: 1, enabled: true, refuseConcealed: true, remote: { true }, concealed: { false }, text: { "from the other Mac" }))
        XCTAssertTrue(gate.shouldSend(changeCount: 2, enabled: true, refuseConcealed: true, remote: { false }, concealed: { false }, text: { "typed here" }))
        XCTAssertTrue(ClipboardAutoSendGate.isRemote([.string, NSPasteboard.PasteboardType("com.apple.is-remote-clipboard")]))
        XCTAssertFalse(ClipboardAutoSendGate.isRemote([.string]))
    }

    func testThePasteboardIsNotReadWhileNothingChanged() {
        var gate = ClipboardAutoSendGate(changeCount: 5)
        var reads = 0
        _ = gate.shouldSend(changeCount: 5, enabled: true, refuseConcealed: true, concealed: { reads += 1; return false }, text: { reads += 1; return "x" })
        XCTAssertEqual(reads, 0)
    }
}
