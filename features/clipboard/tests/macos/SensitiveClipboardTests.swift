import AppKit
import XCTest
@testable import TelunMac

/// A 2FA code or password from the phone (`clipboard.rich` version 2): parsed, written concealed for this Mac only,
/// cleared after a minute unless the user copied something else. Security review 2026-12-28 C1/C2.
@MainActor
final class SensitiveClipboardTests: XCTestCase {
    private var pasteboard: NSPasteboard!

    override func setUp() async throws {
        pasteboard = NSPasteboard(name: NSPasteboard.Name("dev.telun.tests.\(UUID().uuidString)"))
    }

    override func tearDown() async throws {
        pasteboard.releaseGlobally()
    }

    private func body(_ json: String) -> Data { Data(json.utf8) }

    func testVersionTwoIsASensitiveClipboard() {
        let code = IncomingClipboard(kind: "clipboard.rich", body: body(#"{"version":2,"text":"123456","sensitive":"code"}"#))
        XCTAssertEqual(code?.text, "123456")
        XCTAssertNil(code?.html)
        XCTAssertEqual(code?.sensitive, .code)
        let password = IncomingClipboard(kind: "clipboard.rich", body: body(#"{"version":2,"text":"hunter2","sensitive":"password"}"#))
        XCTAssertEqual(password?.sensitive, .password)
    }

    func testABrokenVersionTwoIsRefused() {
        XCTAssertNil(IncomingClipboard(kind: "clipboard.rich", body: body(#"{"version":2,"text":"123456"}"#)))
        XCTAssertNil(IncomingClipboard(kind: "clipboard.rich", body: body(#"{"version":2,"text":"123456","sensitive":"pin"}"#)))
        XCTAssertNil(IncomingClipboard(kind: "clipboard.rich", body: body(#"{"version":2,"text":"","sensitive":"code"}"#)))
        XCTAssertNil(IncomingClipboard(kind: "clipboard.rich", body: body(#"{"version":3,"text":"123456","sensitive":"code"}"#)))
        let big = String(repeating: "1", count: maximumClipboardContentBytes + 1)
        XCTAssertNil(IncomingClipboard(kind: "clipboard.rich", body: body(#"{"version":2,"text":"\#(big)","sensitive":"password"}"#)))
    }

    func testOrdinaryClipboardsStayOrdinary() {
        XCTAssertNil(IncomingClipboard(kind: "clipboard.update", body: body("123456"))?.sensitive)
        XCTAssertNil(IncomingClipboard(kind: "clipboard.rich", body: body(#"{"version":1,"text":"a","html":"<i>a</i>"}"#))?.sensitive)
    }

    func testASensitiveClipboardIsConcealedAndTransient() throws {
        let incoming = try XCTUnwrap(IncomingClipboard(kind: "clipboard.rich", body: body(#"{"version":2,"text":"123456","sensitive":"code"}"#)))
        ClipboardPasteboard.write(incoming, to: pasteboard)
        XCTAssertEqual(pasteboard.string(forType: .string), "123456")
        let types = pasteboard.types ?? []
        XCTAssertTrue(types.contains(ClipboardPasteboard.concealedType))
        XCTAssertTrue(types.contains(ClipboardAutoSendGate.transientType))
        XCTAssertTrue(ClipboardSensitivity.isConcealed(types)) // the Mac's own sends refuse it like any password
    }

    func testAnOrdinaryClipboardIsNotConcealed() throws {
        let incoming = try XCTUnwrap(IncomingClipboard(kind: "clipboard.update", body: body("hello")))
        ClipboardPasteboard.write(incoming, to: pasteboard)
        XCTAssertEqual(pasteboard.string(forType: .string), "hello")
        XCTAssertFalse((pasteboard.types ?? []).contains(ClipboardPasteboard.concealedType))
    }

    func testTheExpiryClearsOnlyWhatItWrote() throws {
        let incoming = try XCTUnwrap(IncomingClipboard(kind: "clipboard.rich", body: body(#"{"version":2,"text":"123456","sensitive":"code"}"#)))
        let expiry = SensitiveClipboardExpiry(pasteboard: pasteboard, defaults: nil)
        let written = ClipboardPasteboard.write(incoming, to: pasteboard)
        // The user copied something else meanwhile: it stays.
        pasteboard.clearContents()
        pasteboard.setString("mine", forType: .string)
        XCTAssertFalse(expiry.clearIfUnchanged(written))
        XCTAssertEqual(pasteboard.string(forType: .string), "mine")
        // Untouched: cleared.
        let again = ClipboardPasteboard.write(incoming, to: pasteboard)
        XCTAssertTrue(expiry.clearIfUnchanged(again))
        XCTAssertNil(pasteboard.string(forType: .string))
    }

    func testTheScheduledClearRunsAfterTheLifetime() throws {
        let incoming = try XCTUnwrap(IncomingClipboard(kind: "clipboard.rich", body: body(#"{"version":2,"text":"123456","sensitive":"code"}"#)))
        let expiry = SensitiveClipboardExpiry(pasteboard: pasteboard, lifetime: 0.05, defaults: nil)
        let cleared = expectation(description: "cleared")
        expiry.schedule(changeCount: ClipboardPasteboard.write(incoming, to: pasteboard)) { if $0 { cleared.fulfill() } }
        wait(for: [cleared], timeout: 2)
        XCTAssertNil(pasteboard.string(forType: .string))
    }

    /// Sleep and quit end it at once (reviews 2026-12-28); the user's own copy since is kept, and the countdown ends too.
    func testSleepAndQuitClearAtOnce() throws {
        let incoming = try XCTUnwrap(IncomingClipboard(kind: "clipboard.rich", body: body(#"{"version":2,"text":"123456","sensitive":"code"}"#)))
        let expiry = SensitiveClipboardExpiry(pasteboard: pasteboard, defaults: nil)
        var ended: [Bool] = []
        expiry.schedule(changeCount: ClipboardPasteboard.write(incoming, to: pasteboard)) { ended.append($0) }
        XCTAssertTrue(expiry.clearPending())
        XCTAssertNil(pasteboard.string(forType: .string))
        XCTAssertFalse(expiry.clearPending(), "nothing pending any more")

        expiry.schedule(changeCount: ClipboardPasteboard.write(incoming, to: pasteboard)) { ended.append($0) }
        pasteboard.clearContents()
        pasteboard.setString("mine", forType: .string)
        XCTAssertFalse(expiry.clearPending())
        XCTAssertEqual(pasteboard.string(forType: .string), "mine")
        XCTAssertEqual(ended, [true, false])
    }

    /// A crash leaves the change count behind; the next launch clears the code if the pasteboard still holds it.
    func testALaunchClearsWhatACrashLeft() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "dev.telun.tests.\(UUID().uuidString)"))
        let incoming = try XCTUnwrap(IncomingClipboard(kind: "clipboard.rich", body: body(#"{"version":2,"text":"123456","sensitive":"code"}"#)))
        SensitiveClipboardExpiry(pasteboard: pasteboard, defaults: defaults).schedule(changeCount: ClipboardPasteboard.write(incoming, to: pasteboard))
        let relaunched = SensitiveClipboardExpiry(pasteboard: pasteboard, defaults: defaults)
        XCTAssertTrue(relaunched.clearLeftover())
        XCTAssertNil(pasteboard.string(forType: .string))
        XCTAssertFalse(relaunched.clearLeftover(), "once")

        // The user's own copy after the crash stays.
        SensitiveClipboardExpiry(pasteboard: pasteboard, defaults: defaults).schedule(changeCount: ClipboardPasteboard.write(incoming, to: pasteboard))
        pasteboard.clearContents()
        pasteboard.setString("mine", forType: .string)
        XCTAssertFalse(SensitiveClipboardExpiry(pasteboard: pasteboard, defaults: defaults).clearLeftover())
        XCTAssertEqual(pasteboard.string(forType: .string), "mine")
    }

    func testTheLifetimeIsOneMinute() {
        XCTAssertEqual(SensitiveClipboardExpiry.lifetime, 60) // the phone and the notch promise "1 minute"
    }

    func testTheOverviewShowsACodeOnlyWhileItIsOnTheClipboard() {
        let now = Date()
        let arrival = ClipboardArrival(count: 1, deviceName: "S23", sensitive: .code, at: now, changeCount: 7)
        XCTAssertEqual(arrival.sensitiveRemaining(now: now.addingTimeInterval(18), pasteboardChangeCount: 7), 42)
        XCTAssertNil(arrival.sensitiveRemaining(now: now.addingTimeInterval(18), pasteboardChangeCount: 8), "copied something else")
        XCTAssertNil(arrival.sensitiveRemaining(now: now.addingTimeInterval(61), pasteboardChangeCount: 7), "cleared after a minute")
        XCTAssertNil(ClipboardArrival(count: 1, deviceName: "S23").sensitiveRemaining(pasteboardChangeCount: 0), "ordinary text")
    }

    func testEveryPeerHearsThatThisMacProtectsCodes() {
        let payload = PeerFeatureState.payload(for: "phone") { _, _ in false }
        XCTAssertEqual(payload[clipboardSensitiveCapability], true)
    }
}
