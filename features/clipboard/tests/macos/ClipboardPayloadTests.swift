import XCTest
@testable import BridgeyMac

final class ClipboardPayloadTests: XCTestCase {
    func testRichContentNeedsBothParts() {
        XCTAssertNil(RichClipboardContent(text: "text", html: nil))
        XCTAssertNil(RichClipboardContent(text: "", html: "<b>text</b>"))
        XCTAssertNil(RichClipboardContent(text: "text", html: ""))
        XCTAssertEqual(RichClipboardContent(text: "text", html: "<b>text</b>")?.html, "<b>text</b>")
    }

    func testPlainTextIsBoundedAndNeverEmpty() {
        XCTAssertTrue(clipboardTextFits(String(repeating: "x", count: maximumClipboardContentBytes)))
        XCTAssertFalse(clipboardTextFits(String(repeating: "x", count: maximumClipboardContentBytes + 1)))
        XCTAssertFalse(clipboardTextFits(""))
    }

    func testTheLimitIsInBytesNotCharacters() {
        XCTAssertFalse(clipboardTextFits(String(repeating: "ě", count: maximumClipboardContentBytes / 2 + 1)))
        XCTAssertTrue(clipboardTextFits(String(repeating: "ě", count: maximumClipboardContentBytes / 2)))
    }

    func testRichContentCountsTextAndHtmlTogether() {
        let half = String(repeating: "x", count: maximumClipboardContentBytes / 2)
        XCTAssertNotNil(RichClipboardContent(text: half, html: half))
        XCTAssertNil(RichClipboardContent(text: half, html: half + "x"))
    }

    func testAnotherVersionDoesNotValidate() throws {
        let json = #"{"version":2,"text":"a","html":"<i>a</i>"}"#.data(using: .utf8)!
        XCTAssertNil(try JSONDecoder().decode(RichClipboardContent.self, from: json).validated())
        let ok = #"{"version":1,"text":"a","html":"<i>a</i>"}"#.data(using: .utf8)!
        XCTAssertNotNil(try JSONDecoder().decode(RichClipboardContent.self, from: ok).validated())
    }

    func testADecodedOversizeValueDoesNotValidate() throws {
        let big = String(repeating: "x", count: maximumClipboardContentBytes)
        let raw = #"{"version":1,"text":"\#(big)","html":"<b>x</b>"}"#.data(using: .utf8)!
        XCTAssertNil(try JSONDecoder().decode(RichClipboardContent.self, from: raw).validated())
    }
}

final class IncomingClipboardTests: XCTestCase {
    func testPlainTextIsTakenAsIs() {
        XCTAssertEqual(IncomingClipboard(kind: "clipboard.update", body: Data("hello".utf8)), IncomingClipboard(kind: "clipboard.update", body: Data("hello".utf8)))
        XCTAssertEqual(IncomingClipboard(kind: "clipboard.update", body: Data("hello".utf8))?.text, "hello")
        XCTAssertNil(IncomingClipboard(kind: "clipboard.update", body: Data("hello".utf8))?.html)
    }

    func testPlainTextThatIsEmptyNotUTF8OrTooLongIsRefused() {
        XCTAssertNil(IncomingClipboard(kind: "clipboard.update", body: Data()))
        XCTAssertNil(IncomingClipboard(kind: "clipboard.update", body: Data([0xff, 0xfe, 0xfd])))
        XCTAssertNil(IncomingClipboard(kind: "clipboard.update", body: Data(repeating: 0x61, count: maximumClipboardContentBytes + 1)))
        XCTAssertNotNil(IncomingClipboard(kind: "clipboard.update", body: Data(repeating: 0x61, count: maximumClipboardContentBytes)))
    }

    func testRichContentCarriesTextAndHTML() throws {
        let body = try JSONEncoder().encode(RichClipboardContent(text: "hi", html: "<b>hi</b>")!)
        let incoming = IncomingClipboard(kind: "clipboard.rich", body: body)
        XCTAssertEqual(incoming?.text, "hi")
        XCTAssertEqual(incoming?.html, "<b>hi</b>")
    }

    func testRichContentOfAnotherVersionOrNotJSONIsRefused() {
        XCTAssertNil(IncomingClipboard(kind: "clipboard.rich", body: Data(#"{"version":2,"text":"a","html":"b"}"#.utf8)))
        XCTAssertNil(IncomingClipboard(kind: "clipboard.rich", body: Data("plain".utf8)))
    }
}
